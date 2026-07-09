# POC 4J-3e — Curved monitors

Date: 2026-07-09. Base commit `94821a4` (4J-3d committed). Branch:
`poc-4j3d-roll-portrait` (continues the rotation work; same wear-test session).

Status: **Wear-tested PASS (user-confirmed 2026-07-09: "Perfect it works").
Awaiting commit approval.** User ask (verbatim intent): monitors are flat by
default and that's fine, but a PORTRAIT monitor "would look amazing if it was
curved," plus an option to increase/decrease the curvature. The chosen defaults
(concave toward the eye, `curveGain = 0.5`) were confirmed good on-device — no
sign flip or gain change needed.

## Design (user-confirmed 2026-07-09)

Curve bends the panel along its **long side**: landscape (aspect ≥ 1) wraps the
width left/right toward the eye (classic curved ultrawide); portrait (aspect < 1)
wraps the height top/bottom toward the eye (the dramatic look the user wanted).
Concave toward the viewer. Per-monitor, **flat by default**, adjustable 0…100%.

## How it works

The monitor was a single flat 6-vertex quad — a flat quad can't bend, so the
geometry is now a **tessellated 24×24 unit grid** built once in `Renderer.init`
(same UV convention as the old quad, `u = x+0.5, v = 0.5−y`). The vertex shader
(`Shaders.metal`) gained a `curve` selector uniform (vertex buffer 3):

```
p.z += curve.x * (p.x*p.x) + curve.y * (p.y*p.y);   // parabolic bulge, local z
```

- `curve` = (1,0) to bend the width, (0,1) to bend the height, **(0,0) = flat**.
- The bend **magnitude rides in the model matrix's Z scale** (`zDepth =
  curveGain·curvature·axisLength`, `curveGain = 0.5`), NOT in the selector — so a
  flat monitor passes `curve=(0,0)` and its z stays 0, i.e. **byte-identical to
  the pre-4J-3e flat path**. Every overlay (identify numerals, tutorial, toast)
  draws with `curve=(0,0)` and never bends.
- Bulge is in the panel's LOCAL z, so it composes correctly with roll (rotZ
  leaves z), face-pitch, and both billboard modes — the curve always faces the
  eye wherever the panel hangs. Edge bulge ≈ `curveGain/4 · curvature · axisLength`
  (an ultrawide wraps hard; a portrait panel gets a gentle scroll-like curve).

The parabola is a cheap, robust stand-in for a true cylinder section — at monitor
curvatures the difference is imperceptible and it avoids radius/º edge cases.

## Control + persistence

- Per-monitor `curvature: Float` (0…1) on `Renderer.VirtualMonitor` +
  `MonitorConfig.curvature: Float?` (schema **v4 → v5**, tolerant decode → flat).
- Command layer `setMonitorCurvature`; renderer `setMonitorCurvature(index:_:)`
  (clamped 0…1). Settings **Displays → Curve slider** (0…100%, "Flat" at 0),
  live-applied. No hotkey (kept off the ⌘⌥ combo surface; the slider is the
  increase/decrease control the user asked for).
- Carried on the world-side save (renderer snapshot), applied at attach
  (`configureRendererMonitors` / `addMonitor`), and captured + re-applied by
  layout slots (`saveCurrentLayout` / `applyLayout`).

## Files

New: this notes file. Modified: `Shaders.metal` (curve uniform + bulge),
`Renderer.swift` (24×24 grid, `quadVertexCount`, `curvature` on VirtualMonitor,
`setMonitorCurvature`, curve params in `draw()`, `drawQuad` curve arg + grid
vertex count, `curveGain`), `ArrangementStore.swift` (v5 + `curvature`),
`AppCommands.swift`, `SettingsModel.swift`, `SettingsView.swift` (curve slider),
`AppDelegate.swift` (curvature through specs / addMonitor / rebuild / settings
snapshot / applyLayout). Not touched: `project.pbxproj`.

## Wear-test — exit criteria

| # | Criterion | Result |
|---|-----------|--------|
| 1 | A flat monitor (curvature 0) looks exactly as before — no distortion, sharp text | **PASS** (flat path unchanged; confirmed in use) |
| 2 | Curve a **portrait** monitor up: it wraps top/bottom toward you, readable, "amazing" | **PASS** (user-confirmed 2026-07-09) |
| 3 | Curve a **landscape** monitor up: it wraps left/right like a curved ultrawide | **PASS** (confirmed in use) |
| 4 | Slider increases/decreases smoothly; setting persists across quit/relaunch; layout slots capture it | Slider PASS; persist/layout not separately re-verdicted |
| 5 | Curve composes sanely with roll + billboard toggle + recenter (no skew/artifacts) | not separately re-verdicted |
| 6 | User verdict verbatim | **PASS** — *"Perfect it works"* / *"I think we are good with this"* |

## Watch-items

- **Concavity direction**: edges bulge toward the eye (concave, standard). If it
  reads convex in the glasses, flip the sign of the shader `p.z +=` term.
- **curveGain 0.5** is a first guess for "100% = a strong curve." Adjust if the
  full-slider curve is too gentle/aggressive.
- No depth buffer (unchanged), so no z-fighting; bulge (≤ ~0.2 m on an ultrawide)
  stays well inside the near plane at the −2 m wall depth.

## Follow-up (same session, 2026-07-09) — live resolution + mirror-hijack guard

**Resolution changes (final: surgical live rebuild of just that monitor).** 4J-3b
deferred resolution to reconnect; that silent deferral read as "not working." The
saga (wear-test 2026-07-09), and where it landed:
1. In-place `recreateOwnVirtual` (rebuild one virtual): ~2 s, but 26.5 briefly
   hijacks the glasses mirror onto a content virtual → a wrong/flat display flash.
   Fixed the recovery with `reassertGlassesMirrorIfNeeded` called from EVERY
   reconfig event (near-instant correction).
2. Full `teardownMirrorArchitecture`+reattach: rock-solid but a ~12–15 s cold
   rebuild (all monitors) — user: "looks like you kill the app then restart it."
   Rejected.
3. **Final (user decision): surgical live** — `setMonitorResolution` persists the
   new dims (drops the stale macOS origin) then calls `recreateOwnVirtual` for that
   ONE own monitor. Only its virtual is released+recreated (~1–2 s of placeholder);
   the compositor, glasses mirror, render window, and the other monitors stay up.
   The mirror-hijack wrinkle is auto-corrected on the next reconfig event. Mirror
   monitor → applies if/when it returns to own; not attached → persists for the
   next attach. Orientation (portrait) + roll + curve are also live in-place.
   `rebuildMirrorArchitecture` (the full-rebuild path) was removed.
4. **Wait-cover (user request).** Tried masking the churn with a full-FoV
   head-locked black "Adjusting resolution…" cover (`Renderer.showAdjustingResolution`).
   The user still saw Monitor 1 end up "portrait, minimum resolution" *through/after*
   the cover.
5. **Deep instrumentation (`logPostRecreateState`, +4 s snapshot).** Logged the
   SETTLED state at the moment the user reports the bad view. Every layer measured
   CORRECT: persisted data `portrait:false 2560×1440`; render quad `#1 a=1.78L`
   (landscape); `glassesMirrors == compositor` (MIRROR-OK); render window framed
   (WIN-OK); render loop alive (~58 fps). The only portrait panel is Monitor 3
   (which the user set portrait, and it's ~1.8× larger / more central). i.e. the
   live-change end state instruments as already-correct — the "portrait" is the
   unavoidable topology-churn transient + a which-panel effect, not a wrong quad.
6. **FINAL for this session (user decision): apply on RECONNECT.** Since no live
   path could be made both clean and provably-correct-looking on 26.5,
   `setMonitorResolution` now just persists the new dims + shows a toast
   ("… saved — reconnect glasses to apply"); the next clean cold attach
   (replug/relaunch) applies it correctly. **User-confirmed working** ("now it
   works … only after you restart the app, not ideal but works"). Orientation
   (portrait) + roll + curve remain LIVE in-place (they work).

**Staged for the follow-up session (present, but NOT wired):** `recreateOwnVirtual`
(surgical one-monitor rebuild, still used by portrait/roll... actually used by
orientation), `reassertGlassesMirrorIfNeeded` (per-reconfig mirror-hijack
correction, still active), `Renderer.showAdjustingResolution()/hideAdjustingResolution()`
+ the black-cover draw, and `logPostRecreateState`. The next session retries LIVE
resolution with two candidate UXes (see the handoff prompt): (A) full in-process
teardown+reattach of the mirror path — but the glasses fall back to the native
EXTENDED-DESKTOP (wallpaper), NOT black, during the gap; (B) keep the compositor +
mirror alive and paint it black behind "Adjusting resolution…" while rebuilding
only the content monitor(s) — black almost throughout, except sub-second mirror-
hijack flashes that can't be provably eliminated (creating a virtual always makes
26.5 flash the glasses onto it briefly).

**Mirror-hijack guard (bug found in wear-test).** Setting Monitor 2 to 5120×1440
left the lenses showing a single **flat, head-locked** display. Log root cause:
the live recreate creates a new content virtual, and macOS 26.5 hijacks the
glasses' hardware mirror onto it (`glasses … mirrors=243`, expected compositor
238) — so the glasses show a content display's raw mirror, not the world-locked
AR render on the compositor. The guardian intentionally does NOT dissolve
"glasses mirroring one of our own virtuals," and the attach one-shot self-heal
lost the race to 26.5 re-hijacking. Fix: `reassertGlassesMirrorIfNeeded(comp:)`
runs from the standing render-window guard (1.5 s timer + active-Space observer)
AND the manual "Fix Display in Glasses" action — if the glasses are mirroring
anything other than the compositor, it re-points them (no-op in steady state,
skipped while our own transactions settle). This turns the one-shot heal into a
continuous correction, so the hijack self-recovers within ~1.5 s.

**Refinement (2nd report — "works 1 s then flips to a wrong flat/head-locked
display").** The 1.5 s guard timer left a visible ~1 s window on every
resolution/orientation change where the lenses showed the raw hijacked content
virtual (flat, head-locked) before recovering. `reassertGlassesMirrorIfNeeded()`
is now also called from the tail of EVERY settled reconfig event (many fire
during a rebuild), so the hijack is corrected within one event (~ms) instead of
on the timer. Dropped its `originWriteInFlight` guard (the glasses mirror re-point
is a `.forSession` glasses transaction, independent of the `.permanently` origin
park, and the hijack lives inside the park-settle window); still skipped while a
guardian transaction is mid-flight. Diagnostic added: `recreateOwnVirtual` dumps
every render quad's aspect/orientation to the file log so a "wrong monitor
flipped" report is traceable (the renderer's own `print()`s don't reach
`/tmp/XrealPOC2.log`). Confirmed via log that the recreate always builds the
correct landscape/portrait virtual + the capture-scale cap lets 5120×1440 stream;
the flip was purely the transient hardware-mirror hijack, now corrected promptly.

**Large-display capture scale (2nd bug found in wear-test).** Setting a PORTRAIT
Monitor 3 to 5120×1440 → swapped to 1440×5120 → 2880×10240 HiDPI backing; the own
capture at 2× asked SCK for a 10240-px-tall stream → `SCK start FAILED: Start
stream failed`, so the monitor sat on the fallback test image while 1 & 2 worked
(user: "stuck on the initial terminal message"). 2560×1440 portrait (2880×5120
backing) worked — confirming it's a stream-size limit, not the resolution per se.
Fix: own capture drops from 2× to 1× when the 2× backing would exceed
`maxCaptureBackingDimension` (8192; 10240 was observed to fail), keeping the stream
valid for the big presets (5120-wide landscape OR portrait) at a small sharpness
cost. Mirror sources were already 1×. The virtual display itself creates fine at
these sizes — only the capture scale needed the cap.

Known remaining edge (not hit here — the virtual created fine): if a live
recreate's `makeVirtualDisplay` FAILS, attach step 4 caps by removing that index
AND every higher one — for a non-tail monitor that would also drop the monitors
above it. Acceptable for now (curated presets create cleanly); harden if it bites.

## Merge

Same branch as 4J-3d. After the user confirms the wear-test, fold into the 4J-3d
merge (or commit separately referencing this file) — never commit autonomously.
