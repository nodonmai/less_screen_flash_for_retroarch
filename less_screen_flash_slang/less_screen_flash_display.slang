#version 450
// ============================================================================
// less_screen_flash for RetroArch (libretro slang)
// Pass 4/5 - Display + Debug Meter (final pass, backbuffer)
//
// Presents the blended frame (PassOutput3) to the backbuffer 1:1 and, when
// DebugView is enabled, draws three thin meter rows in the top-left corner:
//
//   row 0 (orange): global protection envelope (0..1)
//   row 1 (green) : tile-flag area in the last frame (0..1), tick = AreaThreshold
//   row 2 (blue)  : repeated-flash rate (0..8 events/s), tick = MinFlashRate
//
// Each row spans up to 30% of the screen width. The meter is drawn here and
// never in the blend pass, so it can never leak into the feedback buffer.
// ============================================================================

#include "less_screen_flash_common.inc"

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
layout(set = 0, binding = 1) uniform sampler2D PassOutput3;  // blended frame (pass 3)
layout(set = 0, binding = 2) uniform sampler2D PassOutput1;  // global flash state (pass 1)

void main()
{
    vec3 col = texture(PassOutput3, vTexCoord).rgb;

    if (params.DebugView > 0.5)
    {
        vec4 state = texelFetch(PassOutput1, ivec2(0, 0), 0);
        float env  = clamp(state.r, 0.0, 1.0);
        float rate = clamp(state.g, 0.0, 8.0);
        float area = clamp(state.b, 0.0, 1.0);

        const float ROW_H = 0.008;
        const float BAR_W = 0.30;
        if (vTexCoord.y < ROW_H * 3.0 && vTexCoord.x < BAR_W)
        {
            col = mix(col, vec3(0.0), 0.75);
            float row = floor(vTexCoord.y / ROW_H);
            float x   = vTexCoord.x / BAR_W;
            const float TICK = 0.01;

            if (row < 0.5)
            {
                if (x <= env)
                    col = vec3(1.0, 0.35, 0.0);
            }
            else if (row < 1.5)
            {
                if (x <= area)
                    col = vec3(0.20, 1.0, 0.30);
                else if (abs(x - params.AreaThreshold) <= TICK)
                    col = vec3(0.85, 0.85, 0.85);
            }
            else
            {
                if (x <= rate / 8.0)
                    col = vec3(0.20, 0.55, 1.0);
                else if (abs(x - params.MinFlashRate / 8.0) <= TICK)
                    col = vec3(0.85, 0.85, 0.85);
            }
        }
    }

    FragColor = vec4(col, 1.0);
}
