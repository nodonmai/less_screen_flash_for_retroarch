// ============================================================================
// less_screen_flash for RetroArch (libretro GLSL)
// Pass 1/5 - Global Flash State (1x1)
//
// Port of the libretro slang version. Reduces the 16x16 tile flags of pass 0
// to screen-area fractions and runs the frame-rate-independent state machine.
//
// GLSL has only one feedback texture per chain (the previous frame's output of
// the pass selected by feedback_pass = 3, the blend pass). The blend pass keeps
// the previous displayed image in RGB and stores the temporal state in the
// alpha channel of a small, unused strip of pixels at the top-left of the
// viewport:
//   pixel (tx,ty)        = local env     for tile (tx,ty)   (tx,ty in 0..15)
//   pixel (tx,16+ty)     = local hold    for tile (tx,ty)
//   pixel (tx,32+ty)     = local rate    for tile (tx,ty)
//   pixel (0,48)         = global env
//   pixel (1,48)         = global rate
//   pixel (2,48)         = global valid marker (1.0)
// This pass reads the previous global env/rate/valid from that strip.
//
// State texture channels (read by less_screen_flash_blend.glsl):
//   R = envelope (0..1)
//   G = leaky flash rate (/s)
//   B = changed area (0..1)
//   A = valid marker (1.0)
// ============================================================================

// Parameter lines: collected from every pass; duplicates must match exactly.
// Labels are written for the RetroArch Shader Parameters menu.
// --- global flash protection (most effective controls first) -------------------
#pragma parameter MaxBlend "Blend Strength During Flash (0-1)" 0.80 0.00 1.00 0.05
#pragma parameter DimStrength "Dimming During Flash (0=off)" 0.30 0.00 0.80 0.05
#pragma parameter GuardDesat "Desaturation During Flash (0=off)" 0.50 0.00 1.00 0.05
#pragma parameter GammaLift "Gamma Lift During Dim (0=off)" 0.0 0.00 1.00 0.05
#pragma parameter ReleaseMS "Fade-Back Time After Flash (ms)" 1000.0 0.0 3000.0 10.0
// --- local flashing mode (only active while Also Blend Local Flashing = 1) ----
#pragma parameter LocalGuard "Also Blend Local Flashing (0/1)" 0.0 0.0 1.0 1.0
#pragma parameter LocalBlend "Local Flash Blend Strength (0-1)" 0.15 0.00 1.00 0.05
#pragma parameter LocalHold "Local Changing-Tile Blend Boost (0-1)" 0.25 0.00 1.00 0.05
#pragma parameter LocalReleaseMS "Local Fade-Back Time After Flash (ms)" 300.0 0.0 3000.0 10.0
#pragma parameter LocalTrigger "Local Toggle Trigger Rate (/s)" 1.25 1.00 4.00 0.05
#pragma parameter LocalStep "Local Tile Change Threshold (lower=sensitive)" 0.05 0.01 0.30 0.01
// --- global detection tuning ---------------------------------------------------
#pragma parameter RiseTrigger "Trigger on First Bright Frame (0/1)" 1.0 0.0 1.0 1.0
#pragma parameter MinFlashRate "Repeated Flash Trigger Rate (/s)" 2.00 1.00 8.00 0.10
#pragma parameter AreaThreshold "Min Screen Area for a Flash (0-1)" 0.30 0.02 1.00 0.01
#pragma parameter LumaThreshold "Luminance Flash Threshold (lower=sensitive)" 0.12 0.02 0.50 0.01
#pragma parameter RedThreshold "Red Flash Threshold (lower=sensitive)" 20.0 5.0 100.0 1.0
#pragma parameter DiffuseArea "Dark-Scene Whole-Screen Flash (0-1)" 0.15 0.05 1.10 0.01
#pragma parameter ChromaThreshold "Chroma Flash Threshold (0=off)" 0.0 0.00 1.00 0.01
// --- debug meter (least commonly used; last in the menu) ----------------------
#pragma parameter DebugView "Show Debug Meter (0/1)" 0.0 0.0 1.0 1.0

#if defined(VERTEX)

#if __VERSION__ >= 130
#define COMPAT_VARYING out
#define COMPAT_ATTRIBUTE in
#else
#define COMPAT_VARYING varying
#define COMPAT_ATTRIBUTE attribute
#endif

#ifdef GL_ES
#define COMPAT_PRECISION mediump
#else
#define COMPAT_PRECISION
#endif

COMPAT_ATTRIBUTE vec4 VertexCoord;
COMPAT_ATTRIBUTE vec4 TexCoord;
COMPAT_VARYING vec4 TEX0;

uniform mat4 MVPMatrix;
uniform COMPAT_PRECISION int FrameDirection;
uniform COMPAT_PRECISION int FrameCount;
uniform COMPAT_PRECISION vec2 OutputSize;
uniform COMPAT_PRECISION vec2 TextureSize;
uniform COMPAT_PRECISION vec2 InputSize;

void main()
{
    gl_Position = MVPMatrix * VertexCoord;
    TEX0.xy = TexCoord.xy;
}

#elif defined(FRAGMENT)

#if __VERSION__ >= 130
#define COMPAT_VARYING in
#define COMPAT_TEXTURE texture
out vec4 FragColor;
#else
#define COMPAT_VARYING varying
#define COMPAT_TEXTURE texture2D
#define FragColor gl_FragColor
#endif

#ifdef GL_ES
#ifdef GL_FRAGMENT_PRECISION_HIGH
precision highp float;
#else
precision mediump float;
#endif
#endif

uniform COMPAT_PRECISION int FrameDirection;
uniform COMPAT_PRECISION int FrameCount;
uniform COMPAT_PRECISION vec2 OutputSize;
uniform COMPAT_PRECISION vec2 TextureSize;
uniform COMPAT_PRECISION vec2 InputSize;

COMPAT_VARYING vec4 TEX0;

uniform sampler2D Texture;          // tile flags from pass 0 (16x16)
uniform sampler2D OrigTexture;      // current core frame (whole-frame probe)
uniform sampler2D PrevTexture;      // previous core frame (whole-frame probe)
uniform sampler2D FeedbackTexture;  // previous frame feedback (state in alpha)
uniform vec2 OrigInputSize;
uniform vec2 OrigTextureSize;
uniform vec2 PrevInputSize;
uniform vec2 PrevTextureSize;
uniform vec2 FeedbackTextureSize;

#ifdef _HAS_FRAMETIME_UNIFORMS
uniform int FrameTimeDelta;
#endif

#ifdef PARAMETER_UNIFORM
uniform COMPAT_PRECISION float RiseTrigger;
uniform COMPAT_PRECISION float MinFlashRate;
uniform COMPAT_PRECISION float AreaThreshold;
uniform COMPAT_PRECISION float ReleaseMS;
uniform COMPAT_PRECISION float DiffuseArea;
#else
#define RiseTrigger 1.0
#define MinFlashRate 2.00
#define AreaThreshold 0.30
#define ReleaseMS 1000.0
#define DiffuseArea 0.15
#endif

// Whole-screen flash probe settings (same constants as the slang version).
const float DIFFUSE_STEP       = 0.05;
const float GLOBAL_DARK_MAX    = 0.03;
const float OPP_RATIO          = 2.5;
const float FLASH_RATE_WINDOW_SEC = 0.5;

vec3 srgb_to_linear(vec3 c)
{
    c = clamp(c, 0.0, 1.0);
    vec3 lo = c / 12.92;
    vec3 hi = pow((c + 0.055) / 1.055, vec3(2.4));
    return mix(lo, hi, step(vec3(0.04045), c));
}

float relative_luminance(vec3 lin)
{
    return dot(lin, vec3(0.2126, 0.7152, 0.0722));
}

float frame_delta_seconds()
{
#ifdef _HAS_FRAMETIME_UNIFORMS
    float dt = float(FrameTimeDelta) * 1e-6;
#else
    float dt = 1.0 / 60.0;
#endif
    if (!(dt > 0.0))
        dt = 1.0 / 60.0;
    return clamp(dt, 1.0 / 240.0, 0.1);
}

void main()
{
    // --- 1. Reduce the 16x16 tile flags to screen-area fractions -------------
    float sumLum     = 0.0;
    float sumRed     = 0.0;
    float sumRise    = 0.0;
    float sumRedRise = 0.0;
    int x, y;
    for (y = 0; y < 16; y++)
    {
        for (x = 0; x < 16; x++)
        {
            vec2 tuv = (vec2(float(x), float(y)) + 0.5) / 16.0;
            vec4 tile = COMPAT_TEXTURE(Texture, tuv);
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
    float sumYCur = 0.0;
    float sumYPrv = 0.0;
    float posR = 0.0, negR = 0.0;
    float posG = 0.0, negG = 0.0;
    float posB = 0.0, negB = 0.0;
    vec3  sumShift = vec3(0.0);
    vec2 origRatio = OrigInputSize / max(OrigTextureSize, vec2(1.0));
    vec2 prevRatio = PrevInputSize / max(PrevTextureSize, vec2(1.0));
    int py, px;
    for (py = 0; py < 16; py++)
    {
        for (px = 0; px < 16; px++)
        {
            vec2 puv = (vec2(float(px), float(py)) + 0.5) * 0.0625;
            vec3 cCur = COMPAT_TEXTURE(OrigTexture, puv * origRatio).rgb;
            vec3 cPrv = COMPAT_TEXTURE(PrevTexture, puv * prevRatio).rgb;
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
    bool diffuseFlash = darkScene && (dirArea >= DiffuseArea)
                     && (dirArea >= OPP_RATIO * max(oppArea, 1e-4));

    // --- 2. Read the previous global state from the feedback alpha strip -----
    vec2 fsize = FeedbackTextureSize;
    float prevEnv = clamp(COMPAT_TEXTURE(FeedbackTexture,
          vec2(0.5, 48.5) / fsize).a, 0.0, 1.0);
    float prevRate = max(COMPAT_TEXTURE(FeedbackTexture,
          vec2(1.5, 48.5) / fsize).a, 0.0);
    bool valid = COMPAT_TEXTURE(FeedbackTexture,
          vec2(2.5, 48.5) / fsize).a > 0.5;

    float dt = frame_delta_seconds();

    // --- 3. Flash events -----------------------------------------------------
    float areaMain   = max(areaLum, areaRed);
    float flashEvent = ((areaMain >= AreaThreshold) || diffuseFlash) ? 1.0 : 0.0;

    float rate = prevRate * exp(-dt / FLASH_RATE_WINDOW_SEC) + flashEvent;

    bool repeated    = rate >= MinFlashRate;
    bool instantRise = (RiseTrigger > 0.5)
                    && ((areaOnset >= AreaThreshold) || (diffuseFlash && dMeanY > 0.0));

    // --- 4. Protection envelope ----------------------------------------------
    float env = 0.0;
    if (valid)
    {
        float releaseSec = max(ReleaseMS, 1.0) * 0.001;
        env = max(prevEnv - dt / releaseSec, 0.0);
        if (repeated || instantRise)
            env = 1.0;
    }
    else
    {
        rate = 0.0;
        env  = 0.0;
    }

    FragColor = vec4(env, rate, areaMain, 1.0);
}

#endif
