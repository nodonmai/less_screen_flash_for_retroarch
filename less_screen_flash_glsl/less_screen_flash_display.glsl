// ============================================================================
// less_screen_flash for RetroArch (libretro GLSL)
// Pass 4/5 - Display + Debug Meter (final pass, backbuffer)
//
// Port of the libretro slang version. Presents the blended frame (the output
// of pass 3, bound as Texture here) to the backbuffer 1:1 and, when DebugView
// is enabled, draws three thin meter rows in the top-left corner:
//
//   row 0 (orange): global protection envelope (0..1)
//   row 1 (green) : tile-flag area in the last frame (0..1), tick = AreaThreshold
//   row 2 (blue)  : repeated-flash rate (0..8 events/s), tick = MinFlashRate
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

uniform sampler2D Texture;       // blended frame from pass 3 (blend output)
uniform sampler2D Pass2Texture;  // global flash state from pass 1 (1x1)

#ifdef PARAMETER_UNIFORM
uniform COMPAT_PRECISION float DebugView;
uniform COMPAT_PRECISION float AreaThreshold;
uniform COMPAT_PRECISION float MinFlashRate;
#else
#define DebugView 0.0
#define AreaThreshold 0.30
#define MinFlashRate 2.00
#endif

void main()
{
    vec3 col = COMPAT_TEXTURE(Texture, TEX0.xy).rgb;

    if (DebugView > 0.5)
    {
        vec4 state = COMPAT_TEXTURE(Pass2Texture, vec2(0.5, 0.5));
        float env  = clamp(state.r, 0.0, 1.0);
        float rate = clamp(state.g, 0.0, 8.0);
        float area = clamp(state.b, 0.0, 1.0);

        // Top-left screen coordinates from the fragment position (0..1),
        // independent of FBO POT padding / texture coordinate scaling.
        vec2 screenUV = vec2(gl_FragCoord.x / max(OutputSize.x, 1.0),
                             1.0 - gl_FragCoord.y / max(OutputSize.y, 1.0));
        const float ROW_H = 0.008;
        const float BAR_W = 0.30;
        if (screenUV.y < ROW_H * 3.0 && screenUV.x < BAR_W)
        {
            float row = floor(screenUV.y / ROW_H);
            float x   = screenUV.x / BAR_W;
            const float TICK = 0.01;
            col = mix(col, vec3(0.0, 0.0, 0.0), 0.75);

            if (row < 0.5)
            {
                if (x <= env)
                    col = vec3(1.0, 0.35, 0.0);
            }
            else if (row < 1.5)
            {
                if (x <= area)
                    col = vec3(0.20, 1.0, 0.30);
                else if (abs(x - AreaThreshold) <= TICK)
                    col = vec3(0.85, 0.85, 0.85);
            }
            else
            {
                if (x <= rate / 8.0)
                    col = vec3(0.20, 0.55, 1.0);
                else if (abs(x - MinFlashRate / 8.0) <= TICK)
                    col = vec3(0.85, 0.85, 0.85);
            }
        }
    }

    FragColor = vec4(col, 1.0);
}

#endif
