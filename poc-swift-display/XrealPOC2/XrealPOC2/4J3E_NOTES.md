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

## Merge

Same branch as 4J-3d. After the user confirms the wear-test, fold into the 4J-3d
merge (or commit separately referencing this file) — never commit autonomously.
