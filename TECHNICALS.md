# less_screen_flash — Technical Reference

This document contains the detailed technical notes, full parameter reference, tuning guidance, implementation limitations, and revision history. For the basic overview, quick parameter explanations, installation steps, disclaimers, and credits, see [README.md](README.md).

## Files & pass chain

Repository layout: `less_screen_flash_slang/` holds the slang preset,
`less_screen_flash_*.slang` passes and shared `less_screen_flash_common.inc`;
`less_screen_flash_glsl/` holds the GLSL preset and
`less_screen_flash_*.glsl` passes (common helpers are duplicated in each
`.glsl` pass because RetroArch GLSL has no `#include`). Both folders have the
preset and all pass files directly at their root, so each can be dragged into
the corresponding RetroArch shaders folder as-is. `README.md` and `LICENSE`
are at the repository root.

| Pass | Size | Slang file | GLSL file | Purpose |
|---|---|---|---|---|
| – | – | `less_screen_flash.slangp` | `less_screen_flash.glslp` | Preset: pass sizes, filters, wrap modes, feedback pass |
| shared | – | `less_screen_flash_common.inc` | (duplicated per `.glsl` pass) | Push constants / uniform parameters, `#pragma parameter` lines, UBO, colour/timing helpers |
| 0 | 16×16 | `less_screen_flash_detect.slang` | `less_screen_flash_detect.glsl` | Tile flash-transition detector (luminance, saturated red, optional chroma, rising onsets) |
| 1 | 1×1 | `less_screen_flash_state.slang` | `less_screen_flash_state.glsl` | Global state machine, **self-feedback** (`PassFeedback1`): whole-screen probe, leaky flash rate, protection envelope |
| 2 | 16×16 | `less_screen_flash_local.slang` | `less_screen_flash_local.glsl` | Local tile guard, **self-feedback** (`PassFeedback2`): detects tiles that toggle, per-tile blend mask |
| 3 | viewport | `less_screen_flash_blend.slang` | `less_screen_flash_blend.glsl` | Temporal blend + desaturation + dim, **self-feedback** (`PassFeedback3`) with the previously displayed frame |
| 4 | backbuffer | `less_screen_flash_display.slang` | `less_screen_flash_display.glsl` | Presents the blended frame, optional debug meter |

Slang preset settings: pass 0 = absolute 16×16 `filter_linear0 = true`; pass 1 =
absolute 1×1; pass 2 = absolute 16×16; pass 3 = viewport 1.0 with
`filter_linear3 = true` (smooth bilinear upscale of the 16×16 local mask; the
core frame is read with `texelFetch`, the viewport-sized feedback is sampled
1:1, so neither is affected); pass 4 = final pass, no scale type.

**Feedback passes (slang):** pass 1, 2 and 3 read their own previous frame. A
pass rendered directly to the backbuffer cannot provide feedback, which is why
the blend pass stays offscreen and pass 4 exists.

**GLSL port notes:** libretro GLSL supports only one feedback pass per preset
(`feedback_pass = 3`). The GLSL blend pass keeps the previous displayed frame in
RGB and stores the temporal state of the state/local passes in the **alpha
channel** of a small 16×49-pixel strip at one corner of the feedback texture
(never shown: the display pass reads RGB only). The GLSL state/local/blend
passes use floating-point FBOs (`float_framebuffer1..3 = true`) to keep the same
precision as the slang FP16 targets. Because the state strip lives in a corner
of the viewport, the GLSL version needs a viewport of at least 16×49 pixels.
If RetroArch does not provide `FrameTimeDelta`, the GLSL port falls back to a
fixed 60 Hz step.

---

## What it does

### Tile detector (pass 0)

Compares the current core frame (`Original`) with the previous core frame
(`OriginalHistory1`) on a 16×16 tile grid (4×4 bilinear taps per tile, sRGB →
linear → WCAG relative luminance). Per tile:

* **General flash transition** — `|ΔY| ≥ LumaThreshold` (default 0.12) where
  the darker state is `< 0.80` (WCAG 2.3.1 general-flash rule).
* **Red flash transition** — a saturated red (`R/(R+G+B) ≥ 0.8`) is involved
  and `|Δ max(0, R−G−B)| × 320 ≥ RedThreshold` (WCAG 2.3.1 red-flash rule,
  default 20).
* **Colour-only flash transition (optional, off by default)** — when
  `ChromaThreshold > 0`, compares linear opponent-colour differences `R−G`
  and `(R+G)/2−B`: `max(|Δ(R−G)|, |Δ((R+G)/2−B)|) ≥ ChromaThreshold` flags the
  tile. Neutral luminance changes (black↔white/grey) have zero chroma
  difference; saturated blue/purple, iso-luminant colour swaps and
  white↔yellow changes have a large one. The flag is ORed into both the
  general transition and the onset flag, so it reuses `AreaThreshold`,
  `RiseTrigger`, `MinFlashRate` and the normal blend/desat/dim response. With
  the default `ChromaThreshold = 0` it is disabled and every other parameter
  behaves exactly as before.
* **Onsets** — the same tests in the rising direction: luminance rise, rising
  into saturated red, and (when `ChromaThreshold > 0`) colour-only transitions,
  used for instant triggering.

### Global state machine (pass 1)

Reduces the tile flags to screen-area fractions and probes the current and
previous input frames at 256 grid points (16×16, one bilinear sample each):

* **Tile event** — at least `AreaThreshold` (default 0.30 = 30 % of the screen)
  of the tiles changed in the same direction, or a whole-screen flash occurred.
  A black→white→black flash is two events.
* **Whole-screen (diffuse) flash — dark scenes only** (DKC night-level
  lightning). Allowed only when the brighter of the two frames has probe-mean
  linear luminance ≤ 0.03; bright scenes rely on the absolute WCAG per-tile
  detector (their flashes change enough absolute luminance, and movement in
  bright detailed scenes changes many probes every frame). In a dark scene:
  * the *dominant channel* is the channel with the largest `|mean change|`
    over the 256 probes; its mean sign gives the flash direction;
  * `dirArea` = fraction of probes whose change in that channel has the flash
    sign and `|Δ| ≥ 0.05` sRGB ≥ `DiffuseArea` (default 0.15), and
  * `dirArea ≥ 2.5 × oppArea`, where `oppArea` is the fraction moving ≥ 0.05
    in the *opposite* direction in that channel.
  A palette swap shifts almost every changed pixel the same way (DKC: dirArea
  0.16–0.27, oppArea 0.004–0.04, ratio 4–8×), whereas scrolling, camera pans
  and moving objects change probes in both directions (ratio ≈ 1×; measured
  on bright-scene movement: dirArea ≤ 0.15, oppArea 0.055–0.125) and are
  rejected. This catches DKC lush-area lightning (mean luma +60 %, tile flags
  ~2 %) and platform-area lightning (mean luma only +11 %, tile flags 0 %).
  A bright object appearing on a dark screen changes too few probes in one
  direction; gradual fades change too little per frame.
* **Leaky rate** — `rate = rate_prev · exp(−dt/0.5 s) + event`. One isolated
  event peaks at 1.0; rapid flashes keep it high.
* **Trigger** when `rate ≥ MinFlashRate` (repeated flashing; default 2.00, i.e.
  needs roughly a third event in the leaky 0.5 s window) **or**, with
  `RiseTrigger = 1`, when a single
  *rising* tile onset covers ≥ `AreaThreshold` of the screen **or** a rising
  whole-screen flash occurs (`ΔmeanY > 0`). Pass 1 runs before the blend pass
  in the same frame, so the first frame of a flash is already blended.
* **Protection envelope** — 1.0 on every trigger frame, then linear release to
  0.0 over `ReleaseMS`. Continuous flashing re-arms it every event, so it
  stays pinned during a storm; when flashing stops it reaches exactly 0.0 and
  the output is untouched passthrough again. No permanent freeze state exists.

### Local tile guard (pass 2)

This optional mode is off by default (`Also Blend Local Flashing = 0`). When
enabled (`LocalGuard = 1`), it uses its own set of local parameters
(`LocalBlend`, `LocalHold`, `LocalReleaseMS`, `LocalTrigger`, `LocalStep`),
separate from the global feel controls, so local blending can be tuned without
changing whole-screen protection.

Looks for tiles that **toggle**: a visible change of the tile average (4×4
bilinear-tap average of `Original` vs `OriginalHistory1`, strongest channel
≥ `LocalStep`, default 0.05 sRGB) followed by an *opposing* visible change in
the same tile while the remembered direction is still fresh (memory decays
with τ = 0.25 s; needs ≥ 0.35 remaining, so the fall must happen within
~0.24 s). That is the signature of localized flashing — a boss/sprite
flashing white or multiple colours, a blinking platform edge or plant, a
flashing UI element. An object moving across a tile changes it in one
direction and does not flip back within the window, so ordinary movement is
not flagged.

A leaky counter of opposing toggles (time constant 0.5 s) must reach
`LocalTrigger` (default 1.25): **one isolated toggle peaks at 1.0, so at
least two opposing toggles in the same tile within ~0.7 s are required**
before the local envelope engages. A single fast-moving sprite crossing a tile
(one enter/exit toggle) therefore never triggers local blending, even at a
high blend weight — local-only blending is reserved for genuinely repeating
localized flashing. **Raising `LocalTrigger` (e.g. 2.0–3.0) and/or `LocalStep`
(e.g. 0.08–0.12) makes the local guard stricter**, which is the first thing to
try if ordinary animation or motion engages it and causes trailing blur.

Outputs a 16×16 state texture (bilinearly upsampled in the blend pass):

* `R` — local envelope: 1.0 while the tile toggles repeatedly, linear release
  over `LocalReleaseMS` (default 300 ms).
* `G` — signed "hold": memory of the last visible change's direction, decays
  toward 0 (used as a temporary mask of tiles that are changing right now).
* `B` — leaky rate of opposing toggles (debug / internal).

### Blend, desaturation, dim (pass 3)

```
wG  = MaxBlend · global_envelope                     (whole-screen guard)
wL  = LocalBlend · local_envelope · LocalGuard       (toggling tiles)
if global_envelope > 0 and this frame's tile-flag area is localized:
    wL = max(wL · gate, LocalHold · |hold| · LocalGuard · gate)
w   = 1 − (1 − wG) · (1 − wL)                        (both guards raise the weight)
out = mix(current, previous_displayed_frame, w)      (IIR temporal blend)
out = mix(out, luma(out), GuardDesat · global_envelope)
out *= 1 − DimStrength · global_envelope
if dim > 0: out = pow(out, 1 − GammaLift · dim)
```

* `gate = 1 − clamp((tileArea − 0.5·AreaThreshold) / (0.5·AreaThreshold), 0, 1)`:
  `gate = 1` when this frame's tile-flag area is ≤ half `AreaThreshold`,
  falling to 0 at `AreaThreshold`. **While the global guard is active, a
  full-screen tile-flagged flash (gate = 0) therefore keeps exactly its
  previous strength** (`w = wG = MaxBlend · envelope`); the local boost only
  applies to localized changes inside a diffuse flash / storm.
* With the global guard idle, localized toggling tiles are blended locally
  (weight up to `LocalBlend` in the affected tiles); no dimming or
  desaturation is applied for local-only protection.
* While the global guard is active, `LocalHold` is the extra blend boost on
  tiles whose recent-change "hold" memory is nonzero (only on localized
  frames). It suppresses localized flashes inside storms but also blends
  ordinary motion — lower it (or set 0) if moving objects trail during
  flashes. `LocalHold` is separate from `LocalBlend`, so the sustained local
  envelope and the temporary changing-tile boost can be tuned independently.
* The local mask is a smooth bilinear blob around the flashing tiles, not hard
  tile edges. With the default `LocalTrigger = 1.25` the local guard cannot
  predict the first isolated localized flash: it engages on the third toggle
  at the earliest (two opposing toggles needed), and then covers the
  following flashes while the envelope lasts.

With the **v1.0 defaults** (`MaxBlend 0.80`, `DimStrength 0.30`,
`GuardDesat 0.50`, `GammaLift 0.0`, `ReleaseMS 1000`, `LocalGuard 0` — local
guard off; local defaults when enabled: `LocalBlend 0.15`, `LocalHold 0.25`,
`LocalReleaseMS 300`, `LocalTrigger 1.25`, `LocalStep 0.05`):

* first frame of a full-screen white flash: ~14 % of the step is shown
  (`(1−Dim)·(1−w)` = 0.7·0.2), then desaturated 50 %; the rest is dimmed;
* sustained 10 Hz black/white strobe: with dim inside the feedback loop the
  steady-state gamma gain is `(1−Dim)(1−w) / (1 − (1−Dim)·w)` = 0.14/0.44
  ≈ 0.32, then desaturated 50 %, dimmed 30 %, and the optional gamma lift
  below;
* **gamma lift while dimmed:** `dim = DimStrength·env` (0.30·env by default),
  exponent `1 − GammaLift·dim`; the curve is skipped entirely when
  `GammaLift = 0` (default) or `dim = 0`. When raised, e.g. `GammaLift 0.50`
  at full default dim gives exponent `1 − 0.50·0.30 = 0.85`, lifting dark and
  mid tones after the dim while highlights stay dimmer than raw. Applied after
  the feedback buffer and fades with the envelope;
* localized flashing tiles inside an active global guard: only if
  `Also Blend Local Flashing = 1` (default 0 = off): with `wG = 0.80` the
  default `LocalBlend = 0.15` adds up to `w = 1 − 0.2·0.85 = 0.83` on a
  toggling tile, and a recently changed tile with the full `LocalHold = 0.25`
  boost reaches `w = 1 − 0.2·0.75 = 0.85` (steady-state gain ≈ 0.26);
* localized repeated flashing with the guard idle (only if enabled): affected
  tiles settle at `w ≈ LocalBlend = 0.15`;
* when the global envelope is 0 and no local envelope is active:
  `w = 0`, `desat = 0`, `dim = 0`, gamma curve skipped → the exact current
  frame is output (pixel-exact, nearest, no ghosting/tint/dimming/gamma
  change).

### Debug meter (pass 4, `Show Debug Meter = 1`)

Three thin rows in the top-left corner, each up to 30 % of the screen width:

| Row | Colour | Shows | White tick |
|---|---|---|---|
| 0 (top) | orange | global protection envelope (0…1) | – |
| 1 | green | tile-flag area of the last frame (0…1) | `Min Screen Area for a Flash` |
| 2 | blue | repeated-flash rate (0…8 events/s) | `Repeated Flash Trigger Rate` |

The meter shows the **global** guard only: whole-screen flashes and localized
toggles inside a storm fill the orange row even when the green row stays short,
and localized-only blending (global idle) does not light the meter at all —
that is expected. The meter is drawn in the final pass only and can never leak
into the feedback.

---

## Parameters (in RetroArch menu order)

The menu is grouped: global flash protection (most effective first), the
optional local flashing mode (every `Local*` control only takes effect while
`Also Blend Local Flashing = 1`), global detection tuning, and the debug meter
last.

### Global flash protection

| Menu label (ID) | Default | Range | Step | Meaning |
|---|---|---|---|---|
| `Blend Strength During Flash (0-1)` (`MaxBlend`) | 0.80 | 0.00–1.00 | 0.05 | Max weight of the previous displayed frame (the main global flash suppression control). Higher = stronger attenuation but more ghosting/motion blur; 1.00 = hold/freeze. Does not affect the local guard, which uses `LocalBlend`. |
| `Dimming During Flash (0=off)` (`DimStrength`) | 0.30 | 0.00–0.80 | 0.05 | Whole-screen dim while the global guard is active (gamma multiply; 0.30 ≈ 30 % linear darkening). Fades out with the envelope. **Lower this if the screen gets too dark during storms.** |
| `Desaturation During Flash (0=off)` (`GuardDesat`) | 0.50 | 0.00–1.00 | 0.05 | Desaturates toward luma while the global guard is active; damps colour cycling and lingering hues. **Lower this if colours look too grey; raise it if coloured flashes still bother you.** |
| `Gamma Lift During Dim (0=off)` (`GammaLift`) | 0.0 | 0.00–1.00 | 0.05 | Shadow-lifting gamma curve that exists **only while `Dimming During Flash` is actually darkening the picture**: exponent = `1 − GammaLift · dim` (with default dim 0.30 this is 0.85 when `GammaLift = 0.50`), applied to the output after the feedback buffer and faded with the envelope; skipped entirely when dim = 0, so idle output is untouched. Default 0.0 = off. **Raise it if storms look too dark (0.50–0.70); lower it (or 0) if lifted shadows show more residual flashing.** |
| `Fade-Back Time After Flash (ms)` (`ReleaseMS`) | 1000 | 0–3000 | 10 | Time for the global envelope to fall from 1 to 0 after the last trigger. **Lower it if ghosting/after-effects linger too long**; 0 = only triggering frames are blended. |

### Local flashing mode (only active while `Also Blend Local Flashing = 1`)

| Menu label (ID) | Default | Range | Step | Meaning |
|---|---|---|---|---|
| `Also Blend Local Flashing (0/1)` (`LocalGuard`) | 0 | 0–1 | 1 | 1 = enable local flashing mode: blend tiles that toggle repeatedly (boss/sprite/plant/platform flashes) and allow the extra changing-tile boost while the global guard is active. **0 = off (default)**: it can cause motion blur during normal gameplay, so it is opt-in per game (pass 2 still runs but its output is ignored). |
| `Local Flash Blend Strength (0-1)` (`LocalBlend`) | 0.15 | 0.00–1.00 | 0.05 | Base blend weight for tiles with an active local envelope (replaces `MaxBlend` for the local path; no dimming/desaturation is applied for local-only). Lower (e.g. 0.05–0.15) to reduce trailing blur on local toggles; 0 = effectively off; 1.00 = hold/freeze in affected tiles. |
| `Local Changing-Tile Blend Boost (0-1)` (`LocalHold`) | 0.25 | 0.00–1.00 | 0.05 | Extra blend boost (up to this weight) on recently changed tiles (decaying hold memory) while the global guard is active and the frame's flash area is localized. Suppresses local flashes inside storms but also blends moving objects; **lower it (or 0 = disable the boost) if moving objects trail during flashes**. The sustained `LocalBlend` envelope still protects repeated toggles. |
| `Local Fade-Back Time After Flash (ms)` (`LocalReleaseMS`) | 300 | 0–3000 | 10 | Time for the local envelope to fall from 1 to 0 after the last local toggle (separate from the global `ReleaseMS`). **Lower it if local ghosting/after-effects linger**; 0 = only toggling frames are blended locally. |
| `Local Toggle Trigger Rate (/s)` (`LocalTrigger`) | 1.25 | 1.00–4.00 | 0.05 | Local opposing-toggle rate required to engage the local envelope (leaky 0.5 s window). 1.00 = first opposing toggle; 1.25 = default, needs at least two opposing toggles in the same tile within ~0.7 s; **raise (e.g. 2.00–3.00) to make the local guard stricter and stop it engaging on ordinary animation/motion**. |
| `Local Tile Change Threshold (lower=sensitive)` (`LocalStep`) | 0.05 | 0.01–0.30 | 0.01 | Per-tile average change (max channel, sRGB) that counts as a visible local tile change (4×4 bilinear taps). **Raise (e.g. 0.08–0.12) to ignore subtler motion/animation**; lower to catch fainter local flashes. |

### Global detection tuning

| Menu label (ID) | Default | Range | Step | Meaning |
|---|---|---|---|---|
| `Trigger on First Bright Frame (0/1)` (`RiseTrigger`) | 1 | 0–1 | 1 | 1 = a single large rising transition, or a rising whole-screen flash, triggers immediately. 0 = trigger only on repeated events (less reactive to bright scene cuts; the first frame of a flash can pass unblended). |
| `Repeated Flash Trigger Rate (/s)` (`MinFlashRate`) | 2.00 | 1.00–8.00 | 0.10 | Leaky event rate that declares repeated flashing. 1.00 = every detected event triggers; 1.50 = second event within ~0.35 s; 2.00 = needs roughly a third event (dense strobes / storms). |
| `Min Screen Area for a Flash (0-1)` (`AreaThreshold`) | 0.30 | 0.02–1.00 | 0.01 | Fraction of the 256 tiles that must change in one frame for a tile event / instant tile onset. 0.30 = 30 % of screen. Also the reference for the local-boost gate. |
| `Luminance Flash Threshold (lower=sensitive)` (`LumaThreshold`) | 0.12 | 0.02–0.50 | 0.01 | Per-tile linear relative-luminance change that counts as a transition (default 0.12 = stricter than WCAG's 0.10 so ordinary transitions trigger less; lower toward 0.10 for WCAG sensitivity). |
| `Red Flash Threshold (lower=sensitive)` (`RedThreshold`) | 20.0 | 5–100 | 1.0 | Per-tile red-flash transition amount in WCAG units `(R−G−B)×320` (WCAG: 20). |
| `Dark-Scene Whole-Screen Flash (0-1)` (`DiffuseArea`) | 0.15 | 0.05–1.10 | 0.01 | Dark-scene palette/lighting flash threshold: fraction of the 256 probes that must change by ≥ 0.05 sRGB in the dominant channel's flash direction (and at least 2.5× the opposite-direction fraction). Only active while the scene's mean linear luminance is ≤ 0.03. **1.10 = disable**; 0.13 = more sensitive (measured DKC lightning sits at 0.16–0.27, so 0.15 is close to the lower edge). |
| `Chroma Flash Threshold (0=off)` (`ChromaThreshold`) | 0.0 | 0.00–1.00 | 0.01 | Optional colour-only flash detector for non-red / iso-luminant flashes: per-tile linear opponent-colour change `max(|Δ(R−G)|, |Δ((R+G)/2−B)|)` over the `AreaThreshold` area (also counted as an onset for `RiseTrigger`). **0 = off (default; existing behaviour unchanged)**. Lower = more sensitive; try 0.05–0.15 (e.g. sRGB 0.25 deep blue ↔ black is ≈ 0.05, sRGB 0.5 blue ≈ 0.21); raise to 0.20–0.40 if colourful scene changes/motion trigger too easily. Neutral white/grey luminance changes have zero chroma delta. |

### Debug

| Menu label (ID) | Default | Range | Step | Meaning |
|---|---|---|---|---|
| `Show Debug Meter (0/1)` (`DebugView`) | 0 | 0–1 | 1 | 1 = draw the debug meter (global envelope, tile area, repeated-flash rate). Kept last because it is mainly for tuning. |

### If something feels off

| Symptom | Try |
|---|---|
| Dimmed storms look too dark | raise `Gamma Lift During Dim` (default 0 = off; try 0.40–0.60) and/or lower `Dimming During Flash` (default 0.30; try 0.20–0.30) |
| Dimmed scenes look washed out in the shadows / lifted areas show more flash | lower `Gamma Lift During Dim` (0.20–0.30, or 0 = off) |
| Colours look too grey / washed while protecting | lower `Desaturation During Flash` (default 0.50; 0 = off) |
| Still see coloured (red/blue) flashes while protecting | raise `Desaturation During Flash` to 0.60–0.75, and/or `Blend Strength During Flash` to 0.85–0.90 (watch ghosting) |
| Colour-only flashes (saturated blue/purple, iso-luminant swaps, white↔yellow) slip through in bright scenes | set `Chroma Flash Threshold` above 0 (default 0 = off); try 0.05–0.15 (lower = more sensitive) |
| Optional chroma detector triggers on ordinary colourful motion / scene cuts | raise `Chroma Flash Threshold` (e.g. 0.20–0.40), raise `Min Screen Area for a Flash`, or set `Trigger on First Bright Frame = 0` |
| Too much ghosting / motion blur during flashes | lower `Blend Strength During Flash` (default 0.80; e.g. 0.60–0.70) and/or `Fade-Back Time After Flash (ms)` (e.g. 300–500) |
| Ghosting lingers after flashes end | lower `Fade-Back Time After Flash (ms)` (default 1000; e.g. 300–500) |
| Small blinking things (boss, sprite, indicator) leave a smear | keep `Also Blend Local Flashing = 0` (default); if local mode is on, lower `Local Flash Blend Strength` (default 0.15; e.g. 0.05–0.10) and/or `Local Fade-Back Time After Flash` (100–150 ms) |
| With `Also Blend Local Flashing = 1`, **moving objects trail / ghost even when no flash is happening** | make local detection stricter: raise `Local Toggle Trigger Rate` (default 1.25; try 2.00–3.00) and/or `Local Tile Change Threshold` (default 0.05; try 0.08–0.12); reduce the local response: lower `Local Flash Blend Strength` (default 0.15; e.g. 0.05–0.10) and/or `Local Fade-Back Time After Flash` (default 300 ms; try 100–150); if it still bothers, set `Also Blend Local Flashing = 0` |
| With `Also Blend Local Flashing = 1`, moving objects trail **during flash storms** | lower `Local Changing-Tile Blend Boost` (default 0.25; 0 disables the extra boost entirely while the sustained local envelope remains) |
| Triggers on scene cuts / too eager | `Trigger on First Bright Frame = 0`; raise `Min Screen Area for a Flash`; raise `Dark-Scene Whole-Screen Flash` (1.10 disables it) |
| A bright-sky lightning burst in a dark stage slips through | lower `Min Screen Area for a Flash` to 0.10 and `Luminance Flash Threshold` to 0.10, or `Dark-Scene Whole-Screen Flash` to 0.13 |
| Want stronger protection overall | `Blend Strength During Flash 0.85–0.90` (watch ghosting), `Dimming During Flash 0.55–0.65`, `Desaturation During Flash 0.50`, `Fade-Back Time 600–700`, `Repeated Flash Trigger Rate 1.50`, `Dark-Scene Whole-Screen Flash 0.13` |

### Suggested recipes

* **Defaults** — full-screen and dark-scene whole-screen palette flashes are
  caught on frame one; 30 % dim + 50 % desat + 0.80 blend while globally
  protected (gamma lift off); 1000 ms recovery; local guard off.
* **Dark storms look too dim** — `Gamma Lift During Dim 0.50–0.70` and/or
  `Dimming During Flash 0.20–0.30`.
* **Pure frame blending (no dimming / gamma lift)** — `DimStrength = 0.00`,
  `GammaLift = 0.00`, `GuardDesat = 0.00`, `MaxBlend = 0.75–0.85` (accept more
  ghosting).
* **Optional other-colour coverage** — `ChromaThreshold = 0.10` (try 0.05 for
  deep blue; raise to 0.20–0.40 if colourful scene cuts/motion trigger too
  easily). Default 0 = off; existing detection is unchanged.
* **Less ghosting, more dimming** — `Blend Strength During Flash 0.65`,
  `Gamma Lift During Dim 0.30`, `Dimming During Flash 0.55`.
* **Local flashing mode with low motion blur (opt-in)** — `LocalGuard = 1`,
  `LocalBlend = 0.10–0.20`, `LocalHold = 0.00–0.20`, `LocalReleaseMS = 150–300`,
  `LocalTrigger = 2.00–3.00` if ordinary animation engages it,
  `LocalStep = 0.08–0.10` if subtle motion engages it.
* **Old v1–v3 / least intrusive** — `AreaThreshold = 0.20`,
  `RiseTrigger = 0`, `ReleaseMS = 250`, `DimStrength = 0.00`,
  `DiffuseArea = 1.10`, `Also Blend Local Flashing = 0`.
* **Hold/freeze instead of smoothing** — `MaxBlend = 1.00`.
* **Very strong** — `AreaThreshold = 0.06`, `MinFlashRate = 1.20`,
  `LumaThreshold = 0.10`, `MaxBlend = 0.85`, `ReleaseMS = 800`,
  `DimStrength = 0.60`, `GuardDesat = 0.55`, `DiffuseArea = 0.13`.

---

## Quick test ideas

1. Load the preset with `Show Debug Meter = 1`; play normally. Orange and blue
   rows should stay empty during ordinary gameplay and scrolling; the green
   row should stay below its tick.
2. Trigger a full-screen white/black strobe or a DKC-style lightning storm:
   orange jumps to full width, the picture blends/dims, green pulses near full
   width for tile-flagged flashes, blue climbs past its tick after the second
   transition.
3. Stop flashing: the orange row slides down over `Fade-Back Time` and the
   picture becomes crisp again.
4. A localized flashing sprite/boss: the orange row may stay empty while that
   region (and only that region) softens; during a storm the same region is
   suppressed much more strongly.
5. Compare with the shader toggled off (RetroArch's shader toggle hotkey).

---

## Implementation notes / limitations

* **Scope:** only content going through RetroArch's libretro cores. Not the
  desktop, browsers, standalone emulators, or RetroArch's menu/OSD.
* **SDR assumed.** Detection linearizes core output with the sRGB EOTF;
  HDR/10-bit frontend pipelines are not handled. The final pass outputs 8-bit
  to the backbuffer as usual.
* **First localized flash:** the local guard needs two opposing (on→off)
  toggles in the same tile within ~0.7 s before it engages, so the first
  isolated localized flash (and the second toggle) pass; once engaged, the
  following flashes are blended while the envelope lasts.
* **Scene brightness & whole-screen probing:** the probe detector is restricted
  to dark scenes (mean linear luminance ≤ 0.03). Flashes in bright scenes are
  handled by the absolute WCAG per-tile detector; movement in bright scenes
  (which changes many probes every frame) is ignored by the probe path.
  * Steep few-step fades in a dark scene could still look like a directional
    whole-screen change; gradual fades change too little per frame.
  * **Dim-in-feedback caution:** while the global guard is pinned and the blend
    weight is high, dim is applied inside the feedback loop, so the steady
    state approaches `(1−Dim)(1−w)/(1−(1−Dim)w)` of raw brightness (very dark
    with `Blend Strength` near 1 combined with the local hold boost). With the
    v1.0 defaults (dim 0.30, blend 0.80) that factor is 0.14/0.44 ≈ 0.32;
    with local mode enabled and the default `LocalHold = 0.25` boost at full
    hold, `w = 1 − 0.2·0.75 = 0.85` gives 0.105/0.405 ≈ 0.26. Raising
    `Blend Strength` toward 1.0 changes both the ghosting and the steady-state
    dimming strongly; the gamma lift is applied after the feedback buffer and
    does not change this loop.
* **Resolution changes / reload** recreate the feedback textures; each state
  pass detects the empty feedback (alpha marker) and restarts cleanly without
  treating the first frame as a flash.
* **Timing:** uses the built-in `FrameTimeDelta` when available
  (`_HAS_FRAMETIME_UNIFORMS`); otherwise assumes 60 Hz. Long pauses are clamped
  so envelopes do not snap to zero while the menu is open.
* **Sampling details:** pass 0's linear filter also feeds the `Original` /
  `OriginalHistory1` samplers of passes 1 and 2 (RetroArch applies pass 0's
  filter to those semantics chain-wide). The blend pass reads `Original` with
  `texelFetch` so the idle picture stays pixel-exact nearest.
* **Blend domain:** temporal blend, desaturation, dim and all probe thresholds
  operate on signal (sRGB-encoded) values; only the WCAG tile detector
  linearizes. The blend in gamma space biases the temporal average slightly
  darker.
* **Rewind / fast-forward / frame advance** are not special-cased.
* **Testing:** logic verified against 60 fps captures off-line; always check
  new games with the debug meter before relying on it.

---

## Base and prior work

* **Base: Flash Guard 1.5.0 (stable) by A.NAKADA** — its 4-stage shape
  (downsample → 1×1 state counter → previous-frame save → final), tile
  statistics on a small offscreen target and the "hold previous frame briefly"
  guard concept. Rewritten for slang: float feedback state instead of the
  8-bit RGBA8 counter, WCAG-style linear-light criteria, envelope-weighted
  temporal blending + dim (no latch / no permanent freeze), then extended with
  whole-screen probes, a local tile guard and desaturation.
* **Flash Guard 1.6.5 beta** — reviewed, not used as base (beta, heavier 1×1
  sampling, same 8-bit counter); its anti-freeze idea is adopted in spirit.
* **aitest/** — reviewed, not reused (single-pass per-pixel blends with
  hard-coded diffs, no linearization/area/state, double gamma).
* Flash Guard (c) 2026 A.NAKADA (support page: ko-fi.com/90s_gamer). This folder
  is an independent slang reimplementation inspired by its architecture; no
  Flash Guard code is copied verbatim.

---

## Revision history

* **v1** — 4-pass chain: tile detector, leaky-rate state, IIR blend + dim, display.
* **v2** — direction-aware rising flags (`RiseTrigger`), removed the absolute
  "white flash" gate; added `GuardDesat`. Fixes: first frame of title colour
  cycle and whole 8-frame lightning plateau passed unblended before.
* **v3** — idle sharpness: blend pass reads `Original` with `texelFetch`
  (RetroArch filters `Original` with pass 0's filter chain-wide).
* **v4** — `AreaThreshold` default 0.20 → 0.10 for partial-area flashes
  (DKC bright-sky lightning: 31/256 tiles = 12.1 %).
* **v5** — whole-frame probe in the state pass (diffuse palette flashes: DKC
  lush-area lightning, tile flags only ~2 %, mean luma +60 %); luma-jump +
  changed-probe area gates; `GlobalJump`, `DiffuseArea`.
* **v6** — localized flashing + menu cleanup:
  * whole-screen detector generalised: **changed-probe area (`DiffuseArea`,
    default 0.20) + mean-colour shift ≥ 0.012** (`GlobalJump` removed). Catches
    DKC platform-area lightning where the whole-frame luma jump is only +11 %
    (probes changed ~35 %, colour shift ~0.026, tile flags 0 %), and rejects
    scrolling/random motion via the zero-mean shift gate.
  * new pass 2 **local tile guard** (16×16 state): detects tiles that toggle
    (opposing visible changes within ~0.24 s) and outputs a local envelope plus
    a decaying "hold" mask. Blend pass combines it with the global guard
    (`w = 1−(1−wG)(1−wL)`) and, while the global guard is active, boosts
    changing tiles in localized frames (`gate`), which cuts the residual
    platform/plant/sprite leakage of DKC storms to ~1–2 % of the raw flash
    step. Full-screen tile-flagged flashes have `gate = 0` and keep their
    previous strength. Local-only protection never dims or desaturates.
  * every parameter got a plain-language menu label with direction hints
    (`Dimming During Flash`, `Desaturation During Flash`, `Blend Strength
    During Flash`, `Fade-Back Time After Flash (ms)`, `Also Blend Local
    Flashing`, …), ordered with the feel controls first; the README gained an
    "If something feels off" table.
* **v7** — regression fix (DKC bright daytime scene / map screen): in v6 the
  whole-screen probe (changed-probe area ≥ 0.20 + mean colour shift ≥ 0.012)
  fired **every frame while moving** through bright detailed scenes (measured
  on the raw segments: changed-probe area 0.23–0.29, mean shift 0.02–0.04).
  The global guard stayed pinned, and with tile-flag area ~0 the local-hold
  gate boosted the blend for every changing tile, pushing `w` towards 0.98
  while dim sat in the feedback loop: output collapsed to ~6 % of raw
  brightness (dark, smeared "black artifacts", orange/blue meter bars stuck).
  Fix:
  * the whole-screen probe is now **restricted to dark scenes**
    (max probe-mean luminance ≤ 0.03; DKC night flashes 0.010–0.019, bright
    scenes 0.042–0.076);
  * the shift gate is replaced by a **directional dominance test**: dominant
    channel by `|mean change|`, its sign gives the direction; need
    `dirArea ≥ DiffuseArea` and `dirArea ≥ 2.5 × oppArea`. DKC night flashes:
    dirArea 0.16–0.27, oppArea 0.004–0.04; bright-scene movement samples:
    dirArea ≤ 0.15, oppArea 0.055–0.125 → rejected. `DiffuseArea` default is
    now 0.13 (label `Dark-Scene Whole-Screen Flash (0-1)`).
  Re-validated off-line: DKC platform-area flashes 86/86 detected with 0 false
  fires in 1372 other transitions; DKC lush-area flashes 48/48 with 0/735;
  bright-scene movement samples 0/324. Bright-scene fire is unaffected
  (per-tile detector unchanged; local-only guard never dims).
* **v8** — gentler default feel (no logic change). v7's detector now pins the
  guard during real flashes more often (longer storms, extra whole-screen and
  local paths), so its old feel defaults (blend 0.85, dim 0.25, desat 0.30,
  fade-back 500 ms) produced more ghosting than desired out of the box.
  New defaults: `Blend Strength During Flash` **0.70**, `Dimming During Flash`
  **0.15**, `Desaturation During Flash` **0.20**, `Fade-Back Time After Flash`
  **300 ms** (`Also Blend Local Flashing` and all detection parameters
  unchanged: `RiseTrigger 1`, `MinFlashRate 1.50`, `AreaThreshold 0.10`,
  `LumaThreshold 0.10`, `RedThreshold 20`, `DiffuseArea 0.13`). The previous
  v7 values are documented as the "Stronger" recipe and in the "If something
  feels off" table. Effect: first white-flash frame shows ~25 % of the step
  (was ~11 %), ghost decay per frame `(1−Dim)·w` ≈ 0.60 (was 0.64) with a
  300 ms fade-back instead of 500 ms, and the local hold boost caps at
  `w = 0.91` (was 0.9775) so its steady-state gain is ≈ 0.34 instead of
  ≈ 0.06 — much less smearing and no near-black look.
* **v9** — final defaults (taken from the tuned parameters the user settled
  on) + local-guard ghosting mitigation:
  * defaults: `Dimming During Flash` **0.45**, `Desaturation During Flash`
    **0.45**, `Blend Strength During Flash` **0.20**, `Fade-Back Time After
    Flash` **500 ms**, `Repeated Flash Trigger Rate` **2.00**,
    `Luminance Flash Threshold` **0.20**, `Red Flash Threshold` 20,
    `Dark-Scene Whole-Screen Flash` **0.15**, `Min Screen Area for a Flash`
    0.10, `Trigger on First Bright Frame` 1, `Also Blend Local Flashing` 1,
    `Show Debug Meter` 0. Detection paths unchanged.
  * **local guard now requires repeated toggling:** the local pass
    (`less_screen_flash_local.slang`) keeps a leaky counter of opposing toggles
    (0.5 s window, stored in channel B) and only raises the local envelope at
    rate ≥ 1.25 — i.e. after at least two opposing toggles in the same tile
    within ~0.7 s. Previously a single fast-moving sprite crossing a tile
    (one enter/exit toggle) engaged the local envelope, so a high `Blend
    Strength` smeared ordinary gameplay even without real flashing. Now a
    single pass-through never triggers local blending; local-only blending is
    reserved for genuinely repeating localized flashing (blinking boss /
    sprite / UI / plant).
* **v10** — tuned defaults + optional gamma lift while dimmed:
  * defaults updated to the values validated by the tester:
    `Dimming During Flash` **0.25**, `Desaturation During Flash` **0.35**,
    `Blend Strength During Flash` **0.65**, `Fade-Back Time` 500 ms,
    `Also Blend Local Flashing` **0 (off)** (it still caused motion blur
    during normal gameplay for the tester, so it is opt-in per game),
    `Repeated Flash Trigger Rate` 2.00, `Min Screen Area for a Flash`
    **0.15**, `Luminance Flash Threshold` **0.15**, `Red Flash Threshold` 20,
    `Dark-Scene Whole-Screen Flash` 0.15, `Trigger on First Bright Frame` 1,
    `Show Debug Meter` 0.
  * new parameter **`Gamma Lift During Dim (0=off)`** (`GammaLift`, default
    0.50): a shadow-lifting gamma curve applied **only while
    `Dimming During Flash` is actually active** — exponent `1 − GammaLift·dim`
    (0.875 at full dim = 0.25 env 1), computed after the feedback buffer and
    faded by the same envelope. It lifts dark/mid tones that the dim (inside
    the feedback loop) had crushed in dark scenes (0.045 → ≈ 0.066 at full
    dim) while highlights stay dimmer than raw (0.375 → ≈ 0.424). When dim is
    0 the curve is skipped entirely, so idle output stays bit-exact
    passthrough. Trade-off: lifting shadows also lifts residual flash
    difference in dark areas, hence the parameter; lower to 0.25–0.35 (or 0)
    if lifted dark areas show more residual flashing, raise to 0.70–0.90 if
    storms look too dark.
  * **v10 is the current stable version.** A frozen snapshot of this folder
    (same files, same defaults, including the gamma lift) is kept in the work
    folder as `less_screen_flash_stablev10`, alongside `stablev3`.
* **v11 — rename only (no functional change):** the filter, its files, docs
  and folders were renamed from the old working name to
  **`less_screen_flash`** (`less_screen_flash.slangp`,
  `less_screen_flash_common.inc`, `less_screen_flash_detect.slang`,
  `less_screen_flash_state.slang`, `less_screen_flash_local.slang`,
  `less_screen_flash_blend.slang`, `less_screen_flash_display.slang`), because
  the old name could be misread as a certified treatment. Shader logic,
  parameter IDs and the default values in the live folder are unchanged.
  Installed folders in `shaders_slang`: `less_screen_flash` (live),
  `less_screen_flash_stablev3` (v3 snapshot) and
  `less_screen_flash_stablev10` (v10 snapshot, whose
  `less_screen_flash_common.inc` keeps its own manually tuned defaults).
* **v12 — separate local-mode parameters + menu regrouping:**
  * `Also Blend Local Flashing = 1` now has its own controls instead of
    reusing the global feel settings: `LocalBlend` (default 0.50; base blend
    weight for tiles with an active local envelope), `LocalHold` (default
    0.25; extra changing-tile boost during a global flash), `LocalReleaseMS`
    (default 300 ms; local envelope fade-back), `LocalTrigger` (default 1.25;
    local opposing-toggle rate needed to engage) and `LocalStep` (default
    0.05; per-tile change threshold). They are all ignored while `LocalGuard`
    is 0, and the local path no longer uses `MaxBlend` or `ReleaseMS`.
  * Parameter menu reordered by function, most effective first: global flash
    protection (`MaxBlend`, `DimStrength`, `GuardDesat`, `GammaLift`,
    `ReleaseMS`), local flashing mode (`LocalGuard` + the five `Local*`
    controls), global detection tuning, and `DebugView` last. IDs and
    behaviour of the existing global parameters are unchanged.
  * Defaults at v12: `MaxBlend` 0.80, `DimStrength` 0.50, `GuardDesat` 0.40,
    `GammaLift` 0.0, `ReleaseMS` 500, `LocalGuard` 0, `LocalBlend` 0.50,
    `LocalHold` 0.25, `LocalReleaseMS` 300, `LocalTrigger` 1.25, `LocalStep`
    0.05, `RiseTrigger` 1, `MinFlashRate` 2.00, `AreaThreshold` 0.30,
    `LumaThreshold` 0.12, `RedThreshold` 20, `DiffuseArea` 0.15, `DebugView` 0
    (later retuned for v1.0, see below).
* **v1.0 — first public release:**
  * Traditional **GLSL version** added (`less_screen_flash.glslp`,
    `less_screen_flash_detect/state/local/blend/display.glsl`) with the same
    parameters, defaults, parameter order and detection/blend behaviour as the
    slang version, for maximum compatibility. GLSL's single feedback pass is
    used creatively: pass 3's RGB holds the previous displayed frame while its
    alpha channel stores all temporal state in a 16×49-pixel strip. The two
    formats are kept in separate repository folders,
    `less_screen_flash_slang/` and `less_screen_flash_glsl/`.
  * Live defaults retuned to the final validated values: `MaxBlend` **0.80**,
    `DimStrength` **0.30**, `GuardDesat` **0.50**, `GammaLift` **0.0**,
    `ReleaseMS` **1000**, `LocalGuard` **0**, `LocalBlend` **0.15**,
    `LocalHold` **0.25**, `LocalReleaseMS` **300**, `LocalTrigger` **1.25**,
    `LocalStep` **0.05**, `RiseTrigger` 1, `MinFlashRate` 2.00,
    `AreaThreshold` **0.30**, `LumaThreshold` **0.12**, `RedThreshold` 20,
    `DiffuseArea` 0.15, `ChromaThreshold` **0**, `DebugView` 0.
  * Optional **`Chroma Flash Threshold (0=off)`** (`ChromaThreshold`, default
    **0 = off**) added for colour-only / iso-luminant flashes that the
    luminance and saturated-red rules can miss; existing defaults and
    behaviour are unchanged.
  * Released under the MIT License; versioned in git with `v1.0` as the first
    release tag.

---
