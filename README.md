# less_screen_flash — temporal flash reduction for RetroArch (slang + GLSL)

## Important Disclaimer

The name **less_screen_flash** says what it does: it only lessens screen flashing. It is experimental software and is not a medical device, treatment, therapy, or certified safeguard. It can miss flashes, and while a guard is active it deliberately ghosts, dims, and desaturates the picture it protects.

Use with caution: it can miss flashing, and in some cases it may make things worse — for example, excessive dimming can create a "reverse black flash" effect instead. Be careful when testing so you don't flashbang yourself.

This shader is provided as-is. See [Project Scope](#project-scope) below for the project's main — and only — intention.

## Project Scope

As a kid, my eyes and brain could get constantly nuked by white and colorful flashbangs like it was nothing. As I get older, my brain and eyes don't like it as much anymore.

So the only intention for this shader is: *"wow, this screen sure flashes a lot — let's try to make it flash less."*

That is all.

## Video Examples

You can find some examples of the shader in this video.

WARNING: Still contains some screen flashing.

[![Watch the video](https://img.youtube.com/vi/_k7X47LxPVk/0.jpg)](https://www.youtube.com/watch?v=_k7X47LxPVk)

## Discussions Page

Feel free to use the Discussions page to share specific parameter settings per game. Better, more finely tuned default options are welcome too.

## Quick Details

A five-pass RetroArch shader chain (with both slang and GLSL versions) that detects screen flashing and reduces it by temporally blending the flashing frames together, optionally dimming and desaturating as well, and then fades back to normal gameplay output when the flashing stops. It reacts to:

* Rapid whole-screen luminance / saturated-red flashes (plus optional color-only flashes when `Chroma Flash Threshold` is enabled),
* **Whole-screen palette/lighting flashes** that stay below the per-tile threshold everywhere but shift most of the picture at once (for example, DKC's second stage lightning: a bright sky band, or platforms/plants/flowers lighting up),
* **Localized flashing (still experimental):** small regions that toggle repeatedly — a boss or sprite flashing white or multiple colors when damaged, a blinking platform edge or plant, a flashing UI element — blended only where they flash.

## Download and Initial Setup (Release Zip)

1. Download and extract the release zip (`less_screen_flash_v1.0.zip`).
2. Drag the folder you need into your RetroArch shaders folder:
   * **Slang (recommended):** drag `less_screen_flash_slang` into `RetroArch\shaders\shaders_slang\`. It contains `less_screen_flash.slangp` and all the slang files at its root.
   * **GLSL (compatibility):** drag `less_screen_flash_glsl` into `RetroArch\shaders\shaders_glsl\`. It contains `less_screen_flash.glslp` and all the GLSL files at its root.
3. In RetroArch, open **Quick Menu → Shaders → Load Shader Preset** and pick `less_screen_flash.slangp` (or `less_screen_flash.glslp`) from the folder.

Both folders are ready to drag and drop as-is — no renaming needed.

### GLSL Version (Compatibility with Older Devices)

The GLSL version is included for maximum compatibility with devices that don't support slang shaders. It is also not as thoroughly tested as the slang version.

## Usage and Parameters

The default parameters provided by the shaders have been (mostly) tested to provide a "middle point" that doesn't affect regular gameplay when the screen isn't flashing.

The defaults also try to cover a couple of the most egregious cases of full-screen flashing that I know of, at least.

However, every game flashes the screen very differently. One game might flash only white lights; another might flash multiple colors; another might not do a full-screen flash at all, but enough sprites and background elements might flash at once that it practically is a full-screen flash.

It's impossible to account for every single case. That's why it's recommended to tweak the parameters for your own personal experience and for each specific game — and sometimes even for individual sections or stages.

Assuming you've already loaded the shader as explained above, you can adjust parameters by:

1. Opening the main RetroArch menu.
2. Selecting **Quick Menu**.
3. Scrolling down to **Shaders**.
4. Opening **Shader Parameters**.

Note that you can save your own shader presets by selecting **Manage Presets** in the main Shaders menu. This lets you save per-game shader presets that might work better for reducing flashing in those games.

You can also use **Save Global Preset** in that menu to make a specific shader load automatically whenever RetroArch starts, since otherwise you'll usually need to load your preset again for each new game.

Please consult RetroArch's own documentation (or ask your favorite LLM) for more details on the specifics of RetroArch's options.

## Shader Parameters

The menu is grouped in this order:

* **Global flash protection:** most effective first.
* **Optional local flashing mode options:** every `Local*` control only takes effect while `Also Blend Local Flashing = 1`.
* **Global detection tuning.**
* **Debug meter:** for testing (please be careful when testing!).

Note that "Local" refers to localized flashing — flashing from individual elements rather than the whole screen at once, such as individual sprites or background elements flashing.

These options are a little special, since they're somewhat outside the initial scope of "full-screen flash". The implementation does work, but it may need even more finely grained tuning.

### Quick, Simple Explanation of the Parameters

* **Blend Strength During Flash** — how strongly flashing frames are blended together. Higher values smooth out flashes more, but can create a motion-blur-like ghosting effect when set too high. Higher values are usually needed for the heaviest flashing.
* **Dimming During Flash** — how much the picture's brightness is reduced while protection is active. Some types of flashing can make the screen too dark. Extreme flashing can still need higher values, but not every game — or every stage or section — needs dimming at all (or needs much of it), and some may only need desaturation (for example, the first Cyclops robot boss in Contra on Genesis).
* **Desaturation During Flash** — reduces color intensity during protection. This is practically always needed for flashing that involves multiple colors (think a certain scene from a certain monster-catching anime/game series, the Cyclops boss above, or the rotating triangles and sword in a certain intro to a certain game on a certain console about some links or something). I recommend always having some enabled just in case, though games that only flash white may not need as much. Increase it if colors are still too much; decrease with caution if the effect feels like too much for you.
* **Gamma Lift During Dim** — tries to compensate for `Dimming During Flash` when dark scenes get too dark. It may seem counterproductive (and it probably is a little), but it can still help in some cases. Default is off (0.00); raising it lifts dark/mid tones, but can also make leftover flash differences in dark areas more visible.
* **Fade-Back Time After Flash (ms)** — how long protection takes to fade back to normal after the last flash. A shorter time can produce an unwanted "reverse black flash" feel (the picture brightening/dimming repeatedly as protection switches on and off) and may catch repeated flashing less smoothly. A longer time makes the fade-back softer and smoother, but the picture takes longer to return to normal.
* **Also Blend Local Flashing** — turns on the optional local flashing mode for smaller localized regions (flashing sprites, background elements, and so on). Enabling it activates all the `Local*` controls below it. These options are still experimental and can cause motion blur during normal gameplay, so this is off by default. See [Technicals](TECHNICALS.md) for the detailed explanation of each `Local*` parameter; in short, they control local blend strength, the extra boost changing tiles get during a global flash, local fade-back time, how easily local flashing triggers, and how large a tile change must be to count.

  **Local parameters (only active while `Also Blend Local Flashing = 1`):** `Local Flash Blend Strength`, `Local Changing-Tile Blend Boost`, `Local Fade-Back Time After Flash (ms)`, `Local Toggle Trigger Rate (/s)`, and `Local Tile Change Threshold`.

* **Trigger on First Bright Frame** — basically always leave this on (1). Turning it off can miss the first moments of a flash, because protection then only reacts after repeated flash events. (When `Chroma Flash Threshold` is enabled, color-only transitions are also treated as onsets.)
* **Repeated Flash Trigger Rate** — how many flash events per second are needed before repeated flashing triggers protection. Too high a value can miss repeated flashing. Leaving it at 2.00 is recommended; try lowering it toward 1.00 if flashing still gets through too often, or raise it (for example, toward 3.00) if ordinary flicker or lots of motion causes too many unwanted/false-positive activations.
* **Min Screen Area for a Flash** — how much of the screen has to change at once before a global flash event triggers protection (blending, dimming, desaturation, and so on). The default 0.30 means about 30% of the screen. Leave it as is for now; it needs more fine-grained testing.
* **Luminance Flash Threshold** — how much a tile's relative brightness must change to count as a brightness flash transition. Higher values make detection less sensitive and can miss flashing; lower values are more sensitive but may trigger more often on normal brightness changes. Needs more fine-grained testing.
* **Red Flash Threshold** — dedicated detector for saturated-red transitions (based on WCAG's red-flash rule), so red flashes can trigger protection even when their overall brightness change is small. This helps catch red flashes earlier, but it does not guarantee that no red frames will ever be visible — the first frame can still show a small fraction of a flash. Leave it at the default or tweak it (lower = more sensitive) if you still see red flashes.
* **Dark-Scene Whole-Screen Flash** — catches whole-screen palette/lightning flashes in already-dark scenes (for example, DKC's second stage / Ropey Rampage), where the per-tile brightness check might not notice enough change. It only runs in dark scenes so normal movement in bright scenes doesn't cause false triggers. Needs further testing.
* **Chroma Flash Threshold** — optional color-only detector, similar in spirit to `Red Flash Threshold` but for other colors: saturated blue/purple flashes, color swaps with similar brightness (such as blue↔green), white↔yellow, and similar cases that the luminance and red rules can miss. `0.00` means off (the default, so existing defaults behave as tested); raise it to enable (for example, 0.05–0.15, where lower values are more sensitive). When enabled, it reuses the existing area, onset, rate, and response controls. Needs further testing.
* **Show Debug Meter** — shows a small debug meter in the top-left corner with orange, green, and blue bars: orange = global protection envelope, green = tile-flag area (with a white tick at `Min Screen Area for a Flash`), and blue = repeated-flash rate (with a white tick at `Repeated Flash Trigger Rate`). It is useful for testing and tuning. Be careful when testing so you don't flashbang yourself. It only shows the global guard, not local-only blending.

You can find more technical details about each parameter in [Technicals](TECHNICALS.md).

## Limitations

* **Scope:** this is only a RetroArch shader, so it only affects content going through RetroArch's libretro cores. It does not cover the desktop, browsers, standalone emulators, or RetroArch's menu/OSD.
* **SDR assumed:** the final pass outputs 8-bit color, and HDR/10-bit pipelines are not supported. Detection linearizes the core output with the sRGB EOTF.
* **Localized flashing needs a moment to kick in:** the optional local guard works by watching for a small area that changes back and forth repeatedly. It can't react to the very first blink of a single sprite or tile, or to the first change back — it needs to see the same spot flip back and forth at least twice in quick succession before it can tell this is real localized flashing rather than normal movement. Once it has recognized that repeating pattern, it blends the following flashes while its protection lasts.
* **Dark-scene whole-screen flashes and brightness:** the whole-screen palette/lightning detector only runs in dark scenes, because in bright scenes normal scrolling and movement would look too much like a whole-screen flash. Bright scenes rely on the tile-based checks instead. A sudden steep fade in a dark scene could still look like a whole-screen change, while normal gradual fades change too little from frame to frame to trigger it.
* **Dimming can build up during long flashes:** while protection stays active and blending is high, dimming is applied repeatedly inside the feedback loop, so the picture can end up much darker than the dimming amount alone suggests — especially with `Blend Strength` near 1 and the local boost active. With the default settings (Dimming 0.30, Blend Strength 0.80), a guard that stays pinned settles at roughly a third (~32%) of normal brightness; with the local hold boost active at full strength, it can drop to about a quarter (~26%). Pushing `Blend Strength` toward 1.00 changes both ghosting and this darkening a lot. `Gamma Lift` is applied after the feedback loop and does not change this.
* **Resolution changes and reloads:** the shader detects a fresh/reset state and starts cleanly without mistaking the first frame for a flash.
* **Timing:** uses RetroArch's frame timing (`FrameTimeDelta`) when available; otherwise it assumes 60 Hz. Long pauses (such as opening the menu) are clamped so protection doesn't reset instantly.
* **Rewind / fast-forward / frame advance** are not handled specially, so you might see flashing during those modes.
* **Tested at 60 fps only:** higher frame rates (including "artificial" ones such as frame doublers) have not been tested yet.

## Disclaimer on Derivatives Based on This Shader

Another limitation: I am not a programmer — everything here has been vibecoded by DeepSeek. This means I can't provide further support, especially for developing derivative implementations such as (re)implementing this back into a ReShade shader or into any standalone application.

All I can offer is my support that you can do it (preferably as long as it's also free) (...you know who you are...).

## Credits

* **Initial base used while researching whether this shader was viable: Flash Guard 1.5.0 (stable) by A.NAKADA** — its four-stage shape (downsample → 1×1 state counter → previous-frame save → final), tile statistics on a small offscreen target, and the "hold previous frame briefly" guard concept. Rewritten for slang: float feedback state instead of the 8-bit RGBA8 counter, WCAG-style linear-light criteria, envelope-weighted temporal blending + dim (no latch / no permanent freeze), then extended with whole-screen probes, a local tile guard, and desaturation.
* **Flash Guard 1.6.5 beta** — reviewed but not used as a base (beta, heavier 1×1 sampling, same 8-bit counter); its anti-freeze idea was adopted in spirit.
* Flash Guard © 2026 A.NAKADA (support page: ko-fi.com/90s_gamer). This project is an independent slang/GLSL reimplementation inspired by its architecture; no Flash Guard code is copied verbatim.
* This RetroArch shader project is not affiliated in any way with Flash Guard's author. The original Flash Guard author should not be held responsible for any effects or damages caused by this project's shaders (and neither should I, to be honest, nor any other LLM-related parties as below, nor Github, etc.).
* **DeepSeek V4.1 Flash 1214** — all the code, implementation, maintenance, and most of the documentation used to adapt this current version. All the — are credit to her (yes her) too. I did in fact initially manually wrote (or at least re-wrote and adapted from self-generated docs), a lot of this in humanese, but you know how it be after asking "review this and fix my mistakes, make no mistakes".
* **Previous work by older ChatGPT, Claude, and Gemini models back in 2023 and over the years** — reviewed, not reused (single-pass per-pixel blends with hard-coded diffs, no linearization/area/state, double gamma).

## License

MIT License — see [`LICENSE`](LICENSE).
