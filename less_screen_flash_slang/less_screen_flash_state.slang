#version 450
// ============================================================================
// less_screen_flash for RetroArch (libretro slang)
// Pass 1/5 - Global Flash State (1x1, R16G16B16A16_SFLOAT, self-feedback)
//
// Reduces the 16x16 tile flags of pass 0 to screen-area fractions and runs the
// frame-rate-independent state machine. It reads its own output from the
// previous frame (PassFeedback1), i.e. the ping-pong state texture.
//
// Detection:
//   tile event = one frame in which at least AreaThreshold of the screen
//                changed in the same direction (luminance and/or saturated red).
//                A black->white->black flash produces two events. Scrolling and
//                ordinary motion change too few tiles per frame to count.
//   diffuseFlash = dark-scene palette/lighting flash (DKC night-level
//                lightning): stays below the per-tile 0.10 linear threshold
//                yet shifts most of the picture at once. Allowed ONLY in dark
//                scenes (max mean luminance of the two frames <= 0.03), where
//                the absolute WCAG thresholds are too coarse; bright-scene
//                flashes change enough absolute luminance to be caught by the
//                per-tile detector, and bright-scene movement (which changes
//                many probes every frame) must never trigger this path.
//                Needs:
//                  dominant channel c* = channel with largest |mean change|
//                  dirArea = fraction of probes whose change in c* has the
//                            mean's sign and |change| >= 0.05  >= DiffuseArea
//                  dirArea >= OPP_RATIO * oppArea, where oppArea is the
//                            fraction moving >= 0.05 in the opposite direction
//                A palette swap shifts almost every changed pixel the same
//                way (dirArea large, oppArea tiny), whereas scrolling, camera
//                pans and moving objects change probes in both directions.
//   event      = tile event OR diffuseFlash.
//   rate       = leaky event counter, +1 per event, time constant 0.5 s.
//                One isolated event peaks at 1.0; rapid flashes keep it high.
//   repeated   = rate >= MinFlashRate            (rapid / repeated flashing)
//   instantRise = RiseTrigger on and either the changed tile area is mostly
//                 *rising* luminance / rising saturated red >= AreaThreshold or
//                 a rising diffuseFlash occurs. This catches the very first
//                 frame of a flash (bright cut, lightning palette flash,
//                 full-screen colour onset) in the same frame.
//
// Protection envelope:
//   1.0 on every trigger frame, then linear release to 0.0 over ReleaseMS.
//   Re-armed to 1.0 on each trigger while flashing continues, so sustained
//   strobing pins it at 1.0; when flashing stops it reaches exactly 0.0 and
//   the output returns to untouched passthrough. No permanent freeze state is
//   possible (adopted from Flash Guard 1.6.5's anti-freeze lesson).
//
// State channels:
//   R = envelope (0..1)        -> used by less_screen_flash_blend.slang
//   G = leaky flash rate (/s)  -> debug meter
//   B = changed area (0..1)    -> debug meter
//   A = valid marker (1.0)     -> 0.0 on the first frame after loading
// ============================================================================

#include "less_screen_flash_common.inc"

#pragma format R16G16B16A16_SFLOAT

#pragma stage vertex
layout(location = 0) in vec4 Position;
layout(location = 1) in vec2 TexCoord;
layout(location = 0) out vec2 vTexCoord;

void main()
{
    gl_Position = global.MVP * Position;
    vTexCoord   = TexCoord;
}

#pragma stage fragment
layout(location = 0) in vec2 vTexCoord;
layout(location = 0) out vec4 FragColor;
layout(set = 0, binding = 1) uniform sampler2D PassOutput0;      // TileDetect (16x16, pass 0, this frame)
layout(set = 0, binding = 2) uniform sampler2D PassFeedback1;    // this pass, previous frame (ping-pong state)
layout(set = 0, binding = 3) uniform sampler2D Original;         // current core frame (whole-frame probe)
layout(set = 0, binding = 4) uniform sampler2D OriginalHistory1; // previous core frame (whole-frame probe)

// Whole-screen flash probe settings.
// DIFFUSE_STEP: a probe counts as changed if a channel moved by >= 0.05 sRGB.
// GLOBAL_DARK_MAX: whole-screen probing is limited to dark scenes (mean linear
//   luminance of the brighter frame <= 0.03); bright scenes rely on the
//   absolute WCAG per-tile detector.
// OPP_RATIO: directional change must dominate opposing change at least this
//   much (palette flash ~4-8x, motion/scroll ~1x).
const float DIFFUSE_STEP    = 0.05;
const float GLOBAL_DARK_MAX = 0.03;
const float OPP_RATIO       = 2.5;

// Time constant of the leaky repeated-flash window, in seconds.
const float FLASH_RATE_WINDOW_SEC = 0.5;

void main()
{
    // --- 1. Reduce the 16x16 tile flags to screen-area fractions -------------
    // (16x16 = 256 tiles; must match scale_x0 / scale_y0 = 16 of pass 0.)
    //   tile.r = luminance transition, tile.g = red transition,
    //   tile.b = rising luminance,     tile.a = rising saturated red
    float sumLum     = 0.0;
    float sumRed     = 0.0;
    float sumRise    = 0.0;
    float sumRedRise = 0.0;
    for (int y = 0; y < 16; y++)
    {
        for (int x = 0; x < 16; x++)
        {
            vec4 tile = texelFetch(PassOutput0, ivec2(x, y), 0);
            sumLum     += tile.r;
            sumRed     += tile.g;
            sumRise    += tile.b;
            sumRedRise += tile.a;
        }
    }
    const float INV_TILES = 1.0 / 256.0;
    float areaLum     = sumLum     * INV_TILES;
    float areaRed     = sumRed     * INV_TILES;
    float areaRise    = sumRise    * INV_TILES;
    float areaRedRise = sumRedRise * INV_TILES;
    float areaOnset   = max(areaRise, areaRedRise);

    // --- 1b. Whole-screen probe: dark-scene palette / lighting flashes -------
    // Probe the current and previous input frames at the 256 grid points and
    // count, per channel, how many probes moved up / down by >= DIFFUSE_STEP.
    float sumYCur = 0.0;
    float sumYPrv = 0.0;
    float posR = 0.0, negR = 0.0;
    float posG = 0.0, negG = 0.0;
    float posB = 0.0, negB = 0.0;
    vec3  sumShift = vec3(0.0);
    for (int py = 0; py < 16; py++)
    {
        for (int px = 0; px < 16; px++)
        {
            vec2 puv = (vec2(float(px), float(py)) + 0.5) * 0.0625; // (p + 0.5) / 16
            vec3 cCur = texture(Original, puv).rgb;
            vec3 cPrv = texture(OriginalHistory1, puv).rgb;
            sumYCur += relative_luminance(srgb_to_linear(cCur));
            sumYPrv += relative_luminance(srgb_to_linear(cPrv));
            vec3 dC = cCur - cPrv;
            if      (dC.r >=  DIFFUSE_STEP) posR += 1.0;
            else if (dC.r <= -DIFFUSE_STEP) negR += 1.0;
            if      (dC.g >=  DIFFUSE_STEP) posG += 1.0;
            else if (dC.g <= -DIFFUSE_STEP) negG += 1.0;
            if      (dC.b >=  DIFFUSE_STEP) posB += 1.0;
            else if (dC.b <= -DIFFUSE_STEP) negB += 1.0;
            sumShift += dC;
        }
    }
    float meanYCur = sumYCur * INV_TILES;
    float meanYPrv = sumYPrv * INV_TILES;
    float dMeanY   = meanYCur - meanYPrv;
    float sceneY   = max(meanYCur, meanYPrv);

    // Dominant channel = channel with the largest |mean change|; its mean's
    // sign gives the "flash direction". dirArea / oppArea = fraction of probes
    // moving >= DIFFUSE_STEP in that direction / the opposite direction.
    vec3  meanShift = sumShift * INV_TILES;
    float aR = abs(meanShift.r), aG = abs(meanShift.g), aB = abs(meanShift.b);
    float dirCount, oppCount;
    if (aR >= aG && aR >= aB)
    {
        dirCount = (meanShift.r >= 0.0) ? posR : negR;
        oppCount = (meanShift.r >= 0.0) ? negR : posR;
    }
    else if (aG >= aB)
    {
        dirCount = (meanShift.g >= 0.0) ? posG : negG;
        oppCount = (meanShift.g >= 0.0) ? negG : posG;
    }
    else
    {
        dirCount = (meanShift.b >= 0.0) ? posB : negB;
        oppCount = (meanShift.b >= 0.0) ? negB : posB;
    }
    float dirArea = dirCount * INV_TILES;
    float oppArea = oppCount * INV_TILES;

    bool darkScene    = (sceneY <= GLOBAL_DARK_MAX);
    bool diffuseFlash = darkScene && (dirArea >= params.DiffuseArea)
                     && (dirArea >= OPP_RATIO * max(oppArea, 1e-4));

    // --- 2. Read last frame's state (all zero before the very first frame) ---
    vec4  prev     = texelFetch(PassFeedback1, ivec2(0, 0), 0);
    bool  valid    = prev.a > 0.5;
    float prevEnv  = clamp(prev.r, 0.0, 1.0);
    float prevRate = max(prev.g, 0.0);

    float dt = frame_delta_seconds();

    // --- 3. Flash events -------------------------------------------------------
    float areaMain   = max(areaLum, areaRed);
    float flashEvent = ((areaMain >= params.AreaThreshold) || diffuseFlash) ? 1.0 : 0.0;

    // Leaky counter: +1 per event, decaying with FLASH_RATE_WINDOW_SEC.
    float rate = prevRate * exp(-dt / FLASH_RATE_WINDOW_SEC) + flashEvent;

    bool repeated    = rate >= params.MinFlashRate;
    bool instantRise = (params.RiseTrigger > 0.5)
                    && ((areaOnset >= params.AreaThreshold) || (diffuseFlash && dMeanY > 0.0));

    // --- 4. Protection envelope ------------------------------------------------
    float env = 0.0;
    if (valid)
    {
        float releaseSec = max(params.ReleaseMS, 1.0) * 0.001;
        env = max(prevEnv - dt / releaseSec, 0.0);
        if (repeated || instantRise)
            env = 1.0;
    }
    else
    {
        // First frame after loading: OriginalHistory1 and the feedback buffers
        // are still empty, so never judge a flash from them. Initialise state.
        rate = 0.0;
        env  = 0.0;
    }

    FragColor = vec4(env, rate, areaMain, 1.0);
}
