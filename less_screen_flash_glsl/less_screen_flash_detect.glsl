// ============================================================================
// less_screen_flash for RetroArch (libretro GLSL)
// Pass 0/5 - Tile Flash Detector (16x16 grid)
//
// Port of the libretro slang version. Compares the current core frame with
// the previous core frame inside each of 16x16 tiles (4x4 bilinear taps per
// tile) and writes four transition flags per tile:
//
//   R = general luminance / chroma transition (WCAG 2.3.1 style, either direction;
//       chroma included only when ChromaThreshold > 0)
//   G = saturated-red flash transition       (WCAG 2.3.1 style, either direction)
//   B = rising luminance / chroma transition (onset of a brighter frame, or a
//       colour-only transition when ChromaThreshold > 0)
//   A = rising saturated-red transition      (onset of a red frame)
//
// The 16x16 grid is hard-wired in this pass AND in the 16x16 reduction loop of
// less_screen_flash_state.glsl. Keep scale_x0 / scale_y0 at 16 in the preset.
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
COMPAT_ATTRIBUTE vec4 PrevTexCoord;
COMPAT_VARYING vec4 TEX0;
COMPAT_VARYING vec4 OTEX;
COMPAT_VARYING vec4 PTEX;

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
    OTEX    = OrigTexCoord;
    PTEX    = PrevTexCoord;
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
COMPAT_VARYING vec4 PTEX;

uniform sampler2D Texture;
uniform sampler2D PrevTexture;
uniform vec2 OrigInputSize;
uniform vec2 OrigTextureSize;
uniform vec2 PrevInputSize;
uniform vec2 PrevTextureSize;

#ifdef PARAMETER_UNIFORM
uniform COMPAT_PRECISION float LumaThreshold;
uniform COMPAT_PRECISION float RedThreshold;
uniform COMPAT_PRECISION float ChromaThreshold;
#else
#define LumaThreshold 0.12
#define RedThreshold 20.0
#define ChromaThreshold 0.0
#endif

// Exact sRGB -> linear transfer function (WCAG relative luminance definition).
vec3 srgb_to_linear(vec3 c)
{
    c = clamp(c, 0.0, 1.0);
    vec3 lo = c / 12.92;
    vec3 hi = pow((c + 0.055) / 1.055, vec3(2.4));
    return mix(lo, hi, step(vec3(0.04045), c));
}

// WCAG relative luminance of a linearized RGB colour.
float relative_luminance(vec3 lin)
{
    return dot(lin, vec3(0.2126, 0.7152, 0.0722));
}

void main()
{
    // 4x4 taps at -0.375, -0.125, +0.125, +0.375 of a 1/16 screen tile.
    // OrigTexCoord/PrevTexCoord are RetroArch's texture coordinates for the
    // raw input frames; offsets are converted from video UV to texture UV.
    vec2 origRatio = OrigInputSize / max(OrigTextureSize, vec2(1.0));
    vec2 prevRatio = PrevInputSize / max(PrevTextureSize, vec2(1.0));
    const float TILE = 1.0 / 16.0;
    vec3 cur = vec3(0.0);
    vec3 prv = vec3(0.0);
    int x, y;
    for (y = 0; y < 4; y++)
    {
        for (x = 0; x < 4; x++)
        {
            vec2 off = (vec2(float(x), float(y)) - 1.5) * 0.25 * TILE;
            cur += COMPAT_TEXTURE(Texture,     OTEX.xy + off * origRatio).rgb;
            prv += COMPAT_TEXTURE(PrevTexture, PTEX.xy + off * prevRatio).rgb;
        }
    }
    cur *= 0.0625;
    prv *= 0.0625;

    vec3 linCur = srgb_to_linear(cur);
    vec3 linPrv = srgb_to_linear(prv);

    float lumCur = relative_luminance(linCur);
    float lumPrv = relative_luminance(linPrv);

    // --- General flash transition ------------------------------------------
    float dLum      = abs(lumCur - lumPrv);
    float dark      = min(lumCur, lumPrv);
    float lumaFlash = (dLum >= LumaThreshold && dark < 0.8) ? 1.0 : 0.0;

    // --- Red flash transition (WCAG saturated red) -------------------------
    float sumCur = linCur.r + linCur.g + linCur.b;
    float sumPrv = linPrv.r + linPrv.g + linPrv.b;
    bool  satCur = (sumCur > 1e-4) && (linCur.r >= 0.8 * sumCur);
    bool  satPrv = (sumPrv > 1e-4) && (linPrv.r >= 0.8 * sumPrv);
    float redCur = max(0.0, linCur.r - linCur.g - linCur.b);
    float redPrv = max(0.0, linPrv.r - linPrv.g - linPrv.b);
    float redFlash = ((satCur || satPrv) && abs(redCur - redPrv) * 320.0 >= RedThreshold) ? 1.0 : 0.0;

    // --- Optional general colour-only flash transition -----------------------
    // Off by default (ChromaThreshold = 0) so the existing luma/red paths are
    // unchanged. Linear opponent-colour difference: R-G and (R+G)/2-B. Neutral
    // luminance changes have zero chroma difference; saturated blue/purple,
    // iso-luminant colour swaps, white<->yellow etc. have a large one. When
    // enabled, chroma transitions are ORed into both the general transition
    // and the onset flag, reusing the existing area/onset/rate controls.
    float chromaFlash = 0.0;
    if (ChromaThreshold > 0.0)
    {
        float rgCur = linCur.r - linCur.g;
        float rgPrv = linPrv.r - linPrv.g;
        float ybCur = 0.5 * (linCur.r + linCur.g) - linCur.b;
        float ybPrv = 0.5 * (linPrv.r + linPrv.g) - linPrv.b;
        float chromaDelta = max(abs(rgCur - rgPrv), abs(ybCur - ybPrv));
        if (chromaDelta >= ChromaThreshold)
            chromaFlash = 1.0;
    }

    // --- Rising transitions (flash onsets) ---------------------------------
    float riseFlash = ((lumCur - lumPrv) >= LumaThreshold
                       && lumPrv < 0.8) ? 1.0 : 0.0;
    float redRise   = (satCur && ((redCur - redPrv) * 320.0 >= RedThreshold)) ? 1.0 : 0.0;

    lumaFlash = max(lumaFlash, chromaFlash);
    riseFlash = max(riseFlash, chromaFlash);

    FragColor = vec4(lumaFlash, redFlash, riseFlash, redRise);
}

#endif
