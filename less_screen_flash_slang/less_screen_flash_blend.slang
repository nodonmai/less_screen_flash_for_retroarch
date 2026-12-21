#version 450
// ============================================================================
// less_screen_flash for RetroArch (libretro slang)
// Pass 3/5 - Temporal Blend + Optional Dim (viewport resolution, FP16, self-feedback)
//
//   wG  = MaxBlend * global_envelope            (whole-screen guard, pass 1)
//   wL  = local tile guard weight                (local toggling tiles, pass 2)
//         global idle:  LocalBlend * local_envelope
//         global active: max(LocalBlend * local_envelope * gate,
//                            LocalHold * hold * gate)
//   w   = 1 - (1 - wG) * (1 - wL)                (both guards raise the retained weight)
//   out = mix(current, previous_displayed, w)    (IIR temporal blend)
//   out = mix(out, luma(out), GuardDesat * global_envelope)
//   out *= 1 - dim                               (dim = DimStrength * global_envelope)
//   if dim > 0:  out = pow(out, 1 - GammaLift * dim)   (optional shadow lift, dim only)
//
// Global guard (pass 1, 1x1): whole-screen flashes - envelope 0..1.
// Local guard (pass 2, 16x16, sampled bilinearly = smooth mask): tiles that
// toggle (boss/sprite flashing, blinking platform edges/plants, flashing UI).
//   * Only active while LocalGuard = 1. Its blend weights are separate from
//     the global feel controls (LocalBlend / LocalHold / LocalReleaseMS /
//     LocalTrigger / LocalStep) so local mode can be tuned on its own.
//   * With the global guard idle, only repeated local toggling is blended
//     (weight up to LocalBlend in the affected tiles, no dimming/desaturation).
//   * While the global guard is active, tiles that are changing right now get
//     an extra temporary blend boost of up to LocalHold so localized flashes
//     inside a flash storm are suppressed much more strongly - but only while
//     the tile-flag area of the current frame is localized (gArea <
//     AreaThreshold). A full-screen tile-flagged flash keeps its original
//     strength exactly. LocalHold = 0 turns the extra boost off (no trailing
//     blur on moving objects during storms).
//
// PassFeedback3 is this pass's own output of the previous frame, i.e. the frame
// that was actually shown. One ping-pong texture therefore mixes in all earlier
// frames with exponentially decaying weight (the flashing frames are blended
// together). When both envelopes are 0, w = 0, desat = 0 and dim = 0, so the
// output is the exact current input frame again (texelFetch: no spatial filter).
//
// This pass must stay OFFSCREEN: a pass rendering to the backbuffer cannot be
// read back as feedback. less_screen_flash_display.slang presents its output.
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
layout(set = 0, binding = 1) uniform sampler2D Original;       // current raw core frame
layout(set = 0, binding = 2) uniform sampler2D PassOutput1;    // global flash state (1x1, this frame)
layout(set = 0, binding = 3) uniform sampler2D PassOutput2;    // local tile guard state (16x16, this frame; bilinear)
layout(set = 0, binding = 4) uniform sampler2D PassFeedback3;  // this pass, previous frame

void main()
{
    // Pixel-exact nearest-neighbour fetch of the core frame.
    // RetroArch filters every pass's `Original` sampler with pass 0's filter
    // setting (filter_linear0 = true, needed for the detector's bilinear tile
    // taps), so a plain texture(Original, vTexCoord) here would bilinearly
    // soften the idle picture. texelFetch bypasses sampler filtering and
    // reproduces RetroArch's stock nearest scaling exactly.
    vec2  srcPos   = vTexCoord * params.OriginalSize.xy;
    ivec2 srcSize  = ivec2(params.OriginalSize.xy);
    ivec2 srcTexel = clamp(ivec2(floor(srcPos)), ivec2(0), srcSize - ivec2(1));
    vec3  cur      = texelFetch(Original, srcTexel, 0).rgb;
    vec3  prev     = texture(PassFeedback3, vTexCoord).rgb;

    vec4 gState = texelFetch(PassOutput1, ivec2(0, 0), 0);
    vec4 lState = texture(PassOutput2, vTexCoord); // 16x16 mask, bilinear = smooth

    float gEnv  = clamp(gState.r, 0.0, 1.0); // global protection envelope
    float gArea = clamp(gState.b, 0.0, 1.0); // tile-flag area of this frame
    float lEnv  = clamp(lState.r, 0.0, 1.0); // local toggling envelope (per tile)
    float lHold = abs(clamp(lState.g, -1.0, 1.0)); // recent local tile change (decays)

    float maxB  = clamp(params.MaxBlend, 0.0, 1.0);
    float locOn = (params.LocalGuard > 0.5) ? 1.0 : 0.0;
    float locB  = clamp(params.LocalBlend, 0.0, 1.0);
    float locH  = clamp(params.LocalHold, 0.0, 1.0);

    // Global blend weight.
    float wG = maxB * gEnv;

    // Local blend weight: repeated local toggling works with or without the
    // global guard (no dimming / desaturation is applied for local-only). Uses
    // the separate LocalBlend weight, not MaxBlend.
    float wL = locB * lEnv * locOn;

    if (gEnv > 0.0)
    {
        // While the global guard is active, give tiles that are changing right
        // now (decaying 'hold' memory, signed) a temporary extra blend boost
        // of up to LocalHold - but only when this frame's tile-flag area is
        // localized. For a full-screen tile-flagged flash (gArea >=
        // AreaThreshold) gate = 0, so the local path adds nothing and the
        // global guard behaves as before.
        float halfA = 0.5 * max(params.AreaThreshold, 0.002);
        float gate  = 1.0 - clamp((gArea - halfA) / halfA, 0.0, 1.0);
        wL = max(wL * gate, locH * lHold * locOn * gate);
    }

    // Combine: both guards raise the retained weight towards 1.
    float w = 1.0 - (1.0 - wG) * (1.0 - clamp(wL, 0.0, 1.0));

    // Temporal blend in the signal (gamma) domain, which biases the temporal
    // average slightly darker - the safer direction for flash attenuation.
    vec3 col = mix(cur, prev, w);

    // Optional extra desaturation while the global guard is active: damps
    // colour cycling (e.g. a title-screen palette flash) and lingering hues
    // without touching luminance. Uses signal-space luma weights; fades with
    // the envelope. 0.0 = disabled.
    float desat = clamp(params.GuardDesat, 0.0, 1.0) * gEnv;
    float grey  = dot(col, vec3(0.299, 0.587, 0.114));
    col = mix(col, vec3(grey), desat);

    // Optional extra dim, faded by the same envelope so it disappears together
    // with the guard. 0.0 = disabled.
    float dim = clamp(params.DimStrength, 0.0, 1.0) * gEnv;
    col *= 1.0 - dim;

    // Optional shadow-lifting gamma curve, tied strictly to the dim that was
    // actually applied: it exists only while Dimming During Flash is darkening
    // the picture (dim > 0) and fades out with the envelope, so the idle
    // picture is never modified. Exponent 1 - GammaLift*dim lifts dark and mid
    // tones back up (compensating the dim on dark scenes) while highlights stay
    // dimmer than raw. It is applied AFTER the feedback buffer (output only),
    // so it cannot feed back. When dim is 0 the curve is skipped entirely.
    if (dim > 0.0001)
    {
        float gammaExp = 1.0 - clamp(params.GammaLift, 0.0, 1.0) * dim;
        col = pow(max(col, vec3(0.0)), vec3(gammaExp));
    }

    // The debug meter is NOT drawn here: this pass is fed back, so anything
    // drawn into it would persist and be blended into later frames.
    // See less_screen_flash_display.slang.
    FragColor = vec4(col, 1.0);
}
