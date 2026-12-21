// ============================================================================
// less_screen_flash for RetroArch (libretro GLSL)
// Pass 2/5 - Local Tile Guard (16x16)
//
// Port of the libretro slang version. Optional local flashing mode
// (Also Blend Local Flashing = 1): detects tiles that *toggle* (a visible
// change of the tile average in one direction followed by an opposing change
// in the same tile while the remembered direction is still fresh), then emits
// a local envelope + decaying hold mask.
//
// The 16x16 state image carries:
//   R = local envelope (1.0 while the tile toggles repeatedly, releases over
//       LocalReleaseMS)
//   G = signed hold (memory of the last visible change, decays toward 0)
//   B = leaky rate of opposing toggles (/s)
//   A = valid marker (1.0)
//
// The previous frame's state comes from the alpha strip of the feedback
// texture (feedback_pass = 3, the blend pass):
//   pixel (tx,ty)     = local env;  (tx,16+ty) = local hold;
//   (tx,32+ty)        = local rate; (2,48)     = valid marker.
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

uniform sampler2D OrigTexture;      // current core frame
uniform sampler2D PrevTexture;      // previous core frame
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
uniform COMPAT_PRECISION float LocalReleaseMS;
uniform COMPAT_PRECISION float LocalTrigger;
uniform COMPAT_PRECISION float LocalStep;
#else
#define LocalReleaseMS 300.0
#define LocalTrigger 1.25
#define LocalStep 0.05
#endif

const float LOCAL_HOLD_SEC        = 0.25;
const float LOCAL_MIN_HOLD        = 0.35;
const float LOCAL_RATE_WINDOW_SEC = 0.5;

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
    // Tile average from 4x4 bilinear taps (1/16 screen tile).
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
            cur += COMPAT_TEXTURE(OrigTexture, OTEX.xy + off * origRatio).rgb;
            prv += COMPAT_TEXTURE(PrevTexture, PTEX.xy + off * prevRatio).rgb;
        }
    }
    cur *= 0.0625;
    prv *= 0.0625;

    vec3  d       = cur - prv;
    float dmax    = max(abs(d.r), max(abs(d.g), abs(d.b)));
    float stepThr = clamp(LocalStep, 0.001, 1.0);
    bool  changed = dmax >= stepThr;

    float dLum = relative_luminance(srgb_to_linear(cur)) - relative_luminance(srgb_to_linear(prv));
    float sgn  = (dLum >= 0.0) ? 1.0 : -1.0;

    ivec2 tileCoord = clamp(ivec2(floor(gl_FragCoord.xy)), ivec2(0, 0), ivec2(15, 15));
    float tx = float(tileCoord.x);
    float ty = float(tileCoord.y);
    vec2  fsize = FeedbackTextureSize;

    float prevEnv  = clamp(COMPAT_TEXTURE(FeedbackTexture,
          (vec2(tx, ty) + 0.5) / fsize).a, 0.0, 1.0);
    float prevHold = clamp(COMPAT_TEXTURE(FeedbackTexture,
          (vec2(tx, ty + 16.0) + 0.5) / fsize).a, -1.0, 1.0);
    float prevRate = max(COMPAT_TEXTURE(FeedbackTexture,
          (vec2(tx, ty + 32.0) + 0.5) / fsize).a, 0.0);
    bool  valid    = COMPAT_TEXTURE(FeedbackTexture,
          vec2(2.5, 48.5) / fsize).a > 0.5;

    float dt = frame_delta_seconds();

    float env  = 0.0;
    float hold = 0.0;
    float rate = 0.0;
    if (valid)
    {
        hold = prevHold * exp(-dt / LOCAL_HOLD_SEC);

        bool opposing = changed && (abs(prevHold) >= LOCAL_MIN_HOLD)
                     && (sgn * prevHold < 0.0);

        rate = prevRate * exp(-dt / LOCAL_RATE_WINDOW_SEC) + (opposing ? 1.0 : 0.0);

        float releaseSec = max(LocalReleaseMS, 1.0) * 0.001;
        env = max(prevEnv - dt / releaseSec, 0.0);
        if (rate >= max(LocalTrigger, 1.0))
            env = 1.0;

        if (changed)
            hold = sgn;
    }

    FragColor = vec4(env, hold, rate, 1.0);
}

#endif
