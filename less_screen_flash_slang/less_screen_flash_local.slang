#version 450
// ============================================================================
// less_screen_flash for RetroArch (libretro slang)
// Pass 2/5 - Local Tile Guard (16x16, R16G16B16A16_SFLOAT, self-feedback)
//
// Detects tiles that *toggle*: a visible colour change of the tile average in
// one direction followed by an opposing change in the same tile within a short
// time. That is the signature of a localized flash (boss or sprite flashing
// white / multiple colours on damage, a blinking platform edge or plant, a
// flashing UI element). An object simply moving across a tile changes the tile
// in one direction and does not toggle within the window, so it is not flagged.
//
// Per tile:
//   cur, prv  = 4x4 bilinear-tap average of Original / OriginalHistory1
//   changed   = strongest channel |cur - prv| >= LocalStep (default 0.05 sRGB)
//   sgn       = direction of the tile luminance change (+1 brighter, -1 darker)
//   hold      = signed memory of the last visible change; its magnitude decays
//               with LOCAL_HOLD_SEC (0.25 s)
//   opposing  = changed this frame with the opposite sign to hold, while the
//               remembered hold is still >= LOCAL_MIN_HOLD (0.35)
//               -> one full on/off toggle of that tile
//   rate      = leaky counter of opposing toggles, +1 per toggle, time constant
//               LOCAL_RATE_WINDOW_SEC (0.5 s). The local envelope only engages
//               at rate >= LocalTrigger (default 1.25), i.e. after at least TWO
//               opposing toggles in the same tile within ~0.7 s. A single
//               fast-moving sprite crossing a tile (one enter/exit toggle)
//               therefore never engages the local guard, even at high blend
//               weights: local-only blending is reserved for genuinely
//               repeating localized flashing (blinking boss/sprite/UI/plant).
//               Raising LocalTrigger (or LocalStep) makes the local guard
//               stricter and avoids engaging on ordinary animation/motion.
//
// State texture channels (read by less_screen_flash_blend.slang, sampled bilinearly
// there so the guard mask is a smooth blob around the flashing tiles):
//   R = local envelope: 1.0 while the tile toggles repeatedly, linear release
//       over LocalReleaseMS
//   G = signed hold (memory of the last visible change, decays toward 0)
//   B = leaky rate of opposing toggles (/s)
//   A = valid marker (1.0); feedback is 0 on the very first frame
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
layout(set = 0, binding = 1) uniform sampler2D Original;         // current core frame
layout(set = 0, binding = 2) uniform sampler2D OriginalHistory1; // previous core frame
layout(set = 0, binding = 3) uniform sampler2D PassFeedback2;    // this pass, previous frame (ping-pong state)

const float LOCAL_HOLD_SEC       = 0.25; // memory of the last change's direction, seconds
const float LOCAL_MIN_HOLD       = 0.35; // minimum remembered hold to count as an opposing change
const float LOCAL_RATE_WINDOW_SEC = 0.5; // leaky window of opposing toggles, seconds
// LocalStep (tile-average change threshold) and LocalTrigger (toggle rate needed
// to engage) are user parameters; their defaults are 0.05 sRGB and 1.25.

void main()
{
    // Tile average from 4x4 bilinear taps (same pattern as the pass 0 detector;
    // OutputSize.zw = 1/16 on a 16x16 target).
    vec2 tile = params.OutputSize.zw;
    vec3 cur  = vec3(0.0);
    vec3 prv  = vec3(0.0);
    for (int y = 0; y < 4; y++)
    {
        for (int x = 0; x < 4; x++)
        {
            vec2 off = (vec2(float(x), float(y)) - 1.5) * 0.25 * tile;
            cur += texture(Original,         vTexCoord + off).rgb;
            prv += texture(OriginalHistory1, vTexCoord + off).rgb;
        }
    }
    cur *= 0.0625; // 1 / 16 taps
    prv *= 0.0625;

    vec3  d       = cur - prv;
    float dmax    = max(abs(d.r), max(abs(d.g), abs(d.b)));
    float stepThr = clamp(params.LocalStep, 0.001, 1.0);
    bool  changed = dmax >= stepThr;

    float dLum = relative_luminance(srgb_to_linear(cur)) - relative_luminance(srgb_to_linear(prv));
    float sgn  = (dLum >= 0.0) ? 1.0 : -1.0;

    ivec2 tileCoord = ivec2(floor(vTexCoord * 16.0));
    vec4  prev      = texelFetch(PassFeedback2, tileCoord, 0);
    bool  valid     = prev.a > 0.5;
    float prevEnv   = clamp(prev.r, 0.0, 1.0);
    float prevHold  = clamp(prev.g, -1.0, 1.0);
    float prevRate  = max(prev.b, 0.0);

    float dt = frame_delta_seconds();

    float env  = 0.0;
    float hold = 0.0;
    float rate = 0.0;
    if (valid)
    {
        // Remembered direction of the last visible change (decays toward 0).
        hold = prevHold * exp(-dt / LOCAL_HOLD_SEC);

        // Opposing visible change while the previous direction is still fresh.
        bool opposing = changed && (abs(prevHold) >= LOCAL_MIN_HOLD)
                     && (sgn * prevHold < 0.0);

        // Leaky counter of opposing toggles: one isolated toggle peaks at 1.0,
        // so a single sprite passing over a tile never reaches the trigger.
        rate = prevRate * exp(-dt / LOCAL_RATE_WINDOW_SEC) + (opposing ? 1.0 : 0.0);

        float releaseSec = max(params.LocalReleaseMS, 1.0) * 0.001;
        env = max(prevEnv - dt / releaseSec, 0.0);
        if (rate >= max(params.LocalTrigger, 1.0))
            env = 1.0;

        if (changed)
            hold = sgn;
    }

    FragColor = vec4(env, hold, rate, 1.0);
}
