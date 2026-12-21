// ============================================================================
// less_screen_flash for RetroArch (libretro slang) - shared include
// Included by every less_screen_flash_*.slang pass.
// The including file must begin with "#version 450" (slang requirement).
//
// Contains:
//   - the push-constant block (built-in sizes/time + user parameters)
//   - the #pragma parameter declarations (identical in every pass, as required)
//   - the UBO with the model-view-projection matrix
//   - colour-science and timing helpers shared by the passes
//
// Parameter order = menu order. Groups: global flash protection (most effective
// first), local flashing mode (only active when LocalGuard = 1), global
// detection tuning, and the debug meter last.
// ============================================================================

// Fast-access constants (124 bytes without / 128 bytes with FrameTimeDelta,
// padded to the 128-byte push-constant minimum; fits the 128-byte minimum).
layout(push_constant) uniform Push
{
    vec4 SourceSize;        // size of this pass's input            (built-in)
    vec4 OriginalSize;      // size of the core's framebuffer       (built-in)
    vec4 OutputSize;        // size of this pass's render target    (built-in)
#ifdef _HAS_FRAMETIME_UNIFORMS
    uint FrameTimeDelta;    // microseconds since the previous frame (built-in)
#endif
    // --- global flash protection (most effective first) ------------------------
    float MaxBlend;         // temporal blend weight at full global protection (0 = off, 1 = freeze)
    float DimStrength;      // whole-frame dim while the global guard is active (0 = off)
    float GuardDesat;       // desaturation while the global guard is active (0 = off)
    float GammaLift;        // shadow-lifting gamma curve while global dim is active (0 = off)
    float ReleaseMS;        // ms for the global protection envelope to fall from 1 to 0
    // --- local flashing mode (only active when LocalGuard = 1) -----------------
    float LocalGuard;       // 1 = also blend locally flashing tiles, 0 = off
    float LocalBlend;       // base blend weight for tiles with active local envelope (0 = off)
    float LocalHold;        // extra blend boost on recently changed tiles during a global flash
    float LocalReleaseMS;   // ms for the local envelope to fall from 1 to 0
    float LocalTrigger;     // local opposing-toggle rate (/s) that engages the local envelope
    float LocalStep;        // tile-average change (max channel, sRGB) that counts as a local toggle
    // --- global detection tuning -----------------------------------------------
    float RiseTrigger;      // 1 = a single large rising transition triggers immediately
    float MinFlashRate;     // leaky event rate (events/s) that declares repeated flashing
    float AreaThreshold;    // fraction of tiles that must change for a tile flash event
    float LumaThreshold;    // relative-luminance transition threshold (WCAG general flash = 0.10)
    float RedThreshold;     // red transition threshold in (R-G-B)*320 units (WCAG red flash = 20)
    float DiffuseArea;      // dark-scene whole-screen flash: probes changing in the flash direction
    float ChromaThreshold;  // optional colour-only flash threshold in linear opponent-chroma units (0 = off)
    // --- debug meter (last: less commonly used) --------------------------------
    float DebugView;        // 0 = off, 1 = draw the debug meter (final pass only)
} params;

// Parameter lines are collected from every pass; duplicates must match exactly.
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

layout(std140, set = 0, binding = 0) uniform UBO
{
    mat4 MVP;
} global;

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

// Seconds since the previous frame. Uses the built-in FrameTimeDelta when the
// frontend provides it; otherwise assumes 60 Hz. First frame / unknown delta ->
// nominal 60 Hz step. Long pauses (menu, loading) are clamped to 0.1 s so
// envelopes do not snap to zero while RetroArch's menu is open.
float frame_delta_seconds()
{
#ifdef _HAS_FRAMETIME_UNIFORMS
    float dt = float(params.FrameTimeDelta) * 1e-6;
#else
    float dt = 1.0 / 60.0;
#endif
    if (!(dt > 0.0))
        dt = 1.0 / 60.0;
    return clamp(dt, 1.0 / 240.0, 0.1);
}
