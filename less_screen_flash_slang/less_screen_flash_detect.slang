#version 450
// ============================================================================
// less_screen_flash for RetroArch (libretro slang)
// Pass 0/5 - Tile Flash Detector (16x16 grid, R16G16B16A16_SFLOAT)
//
// Compares the current core frame (Original) with the previous core frame
// (OriginalHistory1) inside each of 16x16 tiles (4x4 bilinear taps per tile)
// and writes four transition flags per tile:
//
//   R = general luminance / chroma transition (WCAG 2.3.1 style, either direction;
//       chroma included only when ChromaThreshold > 0)
//   G = saturated-red flash transition       (WCAG 2.3.1 style, either direction)
//   B = rising luminance / chroma transition (onset of a brighter frame, or a
//       colour-only transition when ChromaThreshold > 0)
//   A = rising saturated-red transition      (onset of a red frame)
//
// The 16x16 grid is hard-wired in this pass AND in the 16x16 reduction loop of
// less_screen_flash_state.slang. Keep scale_x0 / scale_y0 at 16 in the preset.
//
// Based on the Flash Guard (ReShade FX) tile-statistics idea by A.NAKADA
// (stable 1.5.0 core), rewritten from scratch for libretro slang.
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
layout(set = 0, binding = 1) uniform sampler2D Original;
layout(set = 0, binding = 2) uniform sampler2D OriginalHistory1;

void main()
{
    // Tile size in UV units = OutputSize.zw = 1/16 on a 16x16 target.
    // 4x4 taps at -0.375, -0.125, +0.125, +0.375 of the tile, each bilinear
    // (2x2 source texels), give a stable tile average without mipmaps.
    vec2 tile = params.OutputSize.zw;
    vec3 cur = vec3(0.0);
    vec3 prv = vec3(0.0);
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

    vec3 linCur = srgb_to_linear(cur);
    vec3 linPrv = srgb_to_linear(prv);

    float lumCur = relative_luminance(linCur);
    float lumPrv = relative_luminance(linPrv);

    // --- General flash transition ------------------------------------------
    // Opposing luminance changes of at least LumaThreshold (WCAG: 0.10) where
    // the darker of the two states is below 0.80. Each transition (current vs
    // previous input frame) is tested on its own; a pair of opposing
    // transitions is counted as repeated flashing by the state pass.
    float dLum      = abs(lumCur - lumPrv);
    float dark      = min(lumCur, lumPrv);
    float lumaFlash = (dLum >= params.LumaThreshold && dark < 0.8) ? 1.0 : 0.0;

    // --- Red flash transition (WCAG "saturated red") ------------------------
    // Saturated red in at least one of the two states: R/(R+G+B) >= 0.8.
    // Change in max(0, R-G-B)*320 of at least RedThreshold (WCAG: 20).
    float sumCur = linCur.r + linCur.g + linCur.b;
    float sumPrv = linPrv.r + linPrv.g + linPrv.b;
    bool  satCur = (sumCur > 1e-4) && (linCur.r >= 0.8 * sumCur);
    bool  satPrv = (sumPrv > 1e-4) && (linPrv.r >= 0.8 * sumPrv);
    float redCur = max(0.0, linCur.r - linCur.g - linCur.b);
    float redPrv = max(0.0, linPrv.r - linPrv.g - linPrv.b);
    float redFlash = ((satCur || satPrv) && abs(redCur - redPrv) * 320.0 >= params.RedThreshold) ? 1.0 : 0.0;

    // --- Optional general colour-only flash transition -----------------------
    // Off by default (ChromaThreshold = 0) so the existing luma/red paths are
    // unchanged. Linear opponent-colour difference: R-G and (R+G)/2-B. Neutral
    // luminance changes (black<->white/grey) have zero chroma difference, while
    // saturated blue/purple flashes, iso-luminant colour swaps, white<->yellow
    // etc. have a large one. When enabled, chroma transitions are ORed into
    // both the general transition and the onset flag, so they use the existing
    // AreaThreshold / RiseTrigger / MinFlashRate controls and response.
    float chromaFlash = 0.0;
    if (params.ChromaThreshold > 0.0)
    {
        float rgCur = linCur.r - linCur.g;
        float rgPrv = linPrv.r - linPrv.g;
        float ybCur = 0.5 * (linCur.r + linCur.g) - linCur.b;
        float ybPrv = 0.5 * (linPrv.r + linPrv.g) - linPrv.b;
        float chromaDelta = max(abs(rgCur - rgPrv), abs(ybCur - ybPrv));
        if (chromaDelta >= params.ChromaThreshold)
            chromaFlash = 1.0;
    }

    // --- Rising transitions (flash onsets) ----------------------------------
    // Let the state pass react on the very first frame of a flash instead of
    // waiting for the opposing (second) transition. The state pass runs before
    // the blend pass in the same frame, so the onset frame is already guarded.
    // No absolute brightness gate: palette-based lightning flashes, for example,
    // only reach ~0.3-0.4 linear luminance but cover most of the screen.
    float riseFlash = ((lumCur - lumPrv) >= params.LumaThreshold
                       && lumPrv < 0.8) ? 1.0 : 0.0;
    float redRise   = (satCur && ((redCur - redPrv) * 320.0 >= params.RedThreshold)) ? 1.0 : 0.0;

    lumaFlash = max(lumaFlash, chromaFlash);
    riseFlash = max(riseFlash, chromaFlash);

    FragColor = vec4(lumaFlash, redFlash, riseFlash, redRise);
}
