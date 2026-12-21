// ============================================================================
// less_screen_flash for RetroArch (libretro GLSL)
// Pass 3/5 - Temporal Blend + Desat + Dim (viewport resolution, feedback pass)
//
// Port of the libretro slang version. This pass is the preset's single GLSL
// feedback pass (feedback_pass = 3):
//   RGB = previous displayed frame (used for temporal blending next frame)
//   A   = temporal state slots at the top-left of the frame (see below); the
//         state passes read them through FeedbackTexture next frame.
//
// Feedback alpha strip layout (pixel coordinates in the feedback texture):
//   (tx, ty)      local env   for tile (tx,ty)   tx,ty = 0..15
//   (tx, 16+ty)   local hold  for tile (tx,ty)
//   (tx, 32+ty)   local rate  for tile (tx,ty)
//   (0, 48)       global env
//   (1, 48)       global rate
//   (2, 48)       global valid marker (1.0)
// Every other pixel writes alpha 1.0. The alpha strip is never displayed:
// less_screen_flash_display.glsl only reads the RGB channels.
//
//   wG  = MaxBlend * global_envelope            (whole-screen guard, pass 1)
//   wL  = local tile guard weight                (local toggling tiles, pass 2)
//         global idle:  LocalBlend * local_envelope
//         global active: max(LocalBlend * local_envelope * gate,
//                            LocalHold * hold * gate)
//   w   = 1 - (1 - wG) * (1 - wL)
//   out = mix(current, previous_displayed, w)
//   out = mix(out, luma(out), GuardDesat * global_envelope)
//   out *= 1 - dim                               (dim = DimStrength * global_envelope)
//   if dim > 0:  out = pow(out, 1 - GammaLift * dim)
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
COMPAT_ATTRIBUTE vec4 OrigTexCoord;
COMPAT_ATTRIBUTE vec4 FeedbackTexCoord;
COMPAT_VARYING vec4 TEX0;
COMPAT_VARYING vec4 OTEX;
COMPAT_VARYING vec4 FTEX0;

uniform mat4 MVPMatrix;
uniform COMPAT_PRECISION int FrameDirection;
uniform COMPAT_PRECISION int FrameCount;
uniform COMPAT_PRECISION vec2 OutputSize;
uniform COMPAT_PRECISION vec2 TextureSize;
uniform COMPAT_PRECISION vec2 InputSize;

void main()
{
    gl_Position = MVPMatrix * VertexCoord;
    TEX0.xy  = TexCoord.xy;
    OTEX     = OrigTexCoord;
    FTEX0.xy = FeedbackTexCoord.xy;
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
COMPAT_VARYING vec4 OTEX;
COMPAT_VARYING vec4 FTEX0;

uniform sampler2D OrigTexture;      // current raw core frame
uniform sampler2D Pass2Texture;     // global flash state from pass 1 (1x1)
uniform sampler2D Pass3Texture;     // local tile guard state from pass 2 (16x16)
uniform sampler2D FeedbackTexture;  // this pass's previous output (feedback)
uniform vec2 OrigTextureSize;

#ifdef PARAMETER_UNIFORM
uniform COMPAT_PRECISION float MaxBlend;
uniform COMPAT_PRECISION float DimStrength;
uniform COMPAT_PRECISION float GuardDesat;
uniform COMPAT_PRECISION float GammaLift;
uniform COMPAT_PRECISION float LocalGuard;
uniform COMPAT_PRECISION float LocalBlend;
uniform COMPAT_PRECISION float LocalHold;
uniform COMPAT_PRECISION float AreaThreshold;
#else
#define MaxBlend 0.80
#define DimStrength 0.30
#define GuardDesat 0.50
#define GammaLift 0.0
#define LocalGuard 0.0
#define LocalBlend 0.15
#define LocalHold 0.25
#define AreaThreshold 0.30
#endif

// Manual bilinear upsample of the 16x16 local tile mask (clamp-to-edge).
vec4 localMask(vec2 uv)
{
    vec2 p  = uv * 16.0 - 0.5;
    vec2 i0 = floor(p);
    vec2 f  = p - i0;
    vec2 a = clamp(i0,                     vec2(0.0, 0.0), vec2(15.0, 15.0));
    vec2 b = clamp(i0 + vec2(1.0, 0.0),    vec2(0.0, 0.0), vec2(15.0, 15.0));
    vec2 c = clamp(i0 + vec2(0.0, 1.0),    vec2(0.0, 0.0), vec2(15.0, 15.0));
    vec2 d = clamp(i0 + vec2(1.0, 1.0),    vec2(0.0, 0.0), vec2(15.0, 15.0));
    vec4 s00 = COMPAT_TEXTURE(Pass3Texture, (a + 0.5) / 16.0);
    vec4 s10 = COMPAT_TEXTURE(Pass3Texture, (b + 0.5) / 16.0);
    vec4 s01 = COMPAT_TEXTURE(Pass3Texture, (c + 0.5) / 16.0);
    vec4 s11 = COMPAT_TEXTURE(Pass3Texture, (d + 0.5) / 16.0);
    vec4 sx0 = mix(s00, s10, f.x);
    vec4 sx1 = mix(s01, s11, f.x);
    return mix(sx0, sx1, f.y);
}

void main()
{
    vec4 gState = COMPAT_TEXTURE(Pass2Texture, vec2(0.5, 0.5));
    vec4 lState = localMask(TEX0.xy);

    float gEnv  = clamp(gState.r, 0.0, 1.0); // global protection envelope
    float gArea = clamp(gState.b, 0.0, 1.0); // tile-flag area of this frame
    float lEnv  = clamp(lState.r, 0.0, 1.0); // local toggling envelope (per tile)
    float lHold = abs(clamp(lState.g, -1.0, 1.0)); // recent local tile change

    float maxB  = clamp(MaxBlend, 0.0, 1.0);
    float locOn = (LocalGuard > 0.5) ? 1.0 : 0.0;
    float locB  = clamp(LocalBlend, 0.0, 1.0);
    float locH  = clamp(LocalHold, 0.0, 1.0);

    // Global blend weight.
    float wG = maxB * gEnv;

    // Local blend weight (separate Local* controls, only active with LocalGuard).
    float wL = locB * lEnv * locOn;

    if (gEnv > 0.0)
    {
        float halfA = 0.5 * max(AreaThreshold, 0.002);
        float gate  = 1.0 - clamp((gArea - halfA) / halfA, 0.0, 1.0);
        wL = max(wL * gate, locH * lHold * locOn * gate);
    }

    float w = 1.0 - (1.0 - wG) * (1.0 - clamp(wL, 0.0, 1.0));

    // Pixel-exact nearest fetch of the core frame: snap to the centre of the
    // source texel so bilinear sampler filtering cannot soften the idle image.
    vec2  srcTexSize = max(OrigTextureSize, vec2(1.0, 1.0));
    vec2  srcTex     = floor(OTEX.xy * srcTexSize);
    srcTex           = clamp(srcTex, vec2(0.0, 0.0), srcTexSize - vec2(1.0, 1.0));
    vec2  srcUV      = (srcTex + 0.5) / srcTexSize;
    vec3  cur        = COMPAT_TEXTURE(OrigTexture, srcUV).rgb;
    vec3  prev       = COMPAT_TEXTURE(FeedbackTexture, FTEX0.xy).rgb;

    // Temporal blend in the signal (gamma) domain.
    vec3 col = mix(cur, prev, w);

    float desat = clamp(GuardDesat, 0.0, 1.0) * gEnv;
    float grey  = dot(col, vec3(0.299, 0.587, 0.114));
    col = mix(col, vec3(grey), desat);

    float dim = clamp(DimStrength, 0.0, 1.0) * gEnv;
    col *= 1.0 - dim;

    if (dim > 0.0001)
    {
        float gammaExp = 1.0 - clamp(GammaLift, 0.0, 1.0) * dim;
        col = pow(max(col, vec3(0.0)), vec3(gammaExp));
    }

    // --- Write the current temporal state into the feedback alpha strip -------
    // gl_FragCoord gives the raw FBO texel coordinate (the same convention the
    // state passes use when sampling the feedback texture by raw uv), so the
    // slots line up regardless of POT padding or viewport size.
    float alphaOut = 1.0;
    ivec2 spix = ivec2(floor(gl_FragCoord.xy));
    if (spix.x >= 0 && spix.x < 16 && spix.y >= 0 && spix.y < 48)
    {
        ivec2 t;
        int   ch;
        if (spix.y < 16)
        {
            t = ivec2(spix.x, spix.y);
            ch = 0;
        }
        else if (spix.y < 32)
        {
            t = ivec2(spix.x, spix.y - 16);
            ch = 1;
        }
        else
        {
            t = ivec2(spix.x, spix.y - 32);
            ch = 2;
        }
        vec2 tuv = (vec2(float(t.x), float(t.y)) + 0.5) / 16.0;
        vec4 ls  = COMPAT_TEXTURE(Pass3Texture, tuv);
        if (ch == 0)
            alphaOut = ls.r;
        else if (ch == 1)
            alphaOut = ls.g;
        else
            alphaOut = ls.b;
    }
    else if (spix.y == 48 && spix.x == 0)
        alphaOut = gState.r;
    else if (spix.y == 48 && spix.x == 1)
        alphaOut = gState.g;
    else if (spix.y == 48 && spix.x == 2)
        alphaOut = 1.0;

    FragColor = vec4(col, alphaOut);
}

#endif
