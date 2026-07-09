# POC 4J-3d — Monitor rotation: fine roll + 90° portrait

Date: 2026-07-09. Base commit `cee17fc` (4J-3c merged). Branch:
`poc-4j3d-roll-portrait`.

Status: **Portrait wear-tested PASS (user-confirmed 2026-07-09: "the portrait
works awesome and is what I like"); committed. Roll + remaining criteria not yet
separately verdicted.** Two additive features on the existing machinery; design
was decided in the prompt. Neither introduces a new topology path: roll is a
per-monitor render matrix; portrait reuses the proven 4J-3c mirror→own
virtual-display rebuild.

## Feature A — Fine roll (AR-side tilt)

A cosmetic per-monitor tilt about the panel's own view/Z (face) axis. The
desktop *inside* stays landscape — only the quad tilts. Capture, cursor
confinement, and Move Mode drag are unaffected (they key off the display rect /
world position, not the render roll).

- **Renderer** (`Renderer.swift`): `VirtualMonitor.rollDegrees` (degrees, stored;
  converted to radians only in `draw()`). Composed as
  `translation · billboard · rotX(facePitch) · rotZ(roll) · scale` — roll is the
  innermost rotation, so its axis is carried by the billboard+pitch into the
  panel's final face normal. This makes the tilt about the panel's *own* face
  regardless of where it hangs on the wall, and it applies in FULL-billboard mode
  too (facePitch is 0 there, but roll still composes on the head-facing frame).
  New `rotationZMatrix`; `rotateSelected(byDegrees:)` + `setMonitorRoll(index:degrees:)`,
  clamped to **±45°** (`maxRollDegrees` — beyond that stops reading as fine tilt;
  90° is the separate portrait feature).
- **Command layer** (`AppCommands.swift`): `rotateMonitor(_ dir, coarse:)`
  (**1° fine / 5° coarse**), `setMonitorRoll`, `resetMonitorRoll`.
- **Hotkeys** (`EventTapController.swift`): **⌘⌥[ = roll left, ⌘⌥] = roll right**
  (keyCodes 33/30), ⇧ = coarse. User-confirmed combo (2026-07-09). Plain `[` / `]`
  stay the AR-focused debug IPD keys — these are the ⌘⌥ globals, previously unused.
  Wired through `HotkeyAction.rotate` → `handleGlobalHotkey` → command layer.
- **Settings** (Displays tab): a Roll stepper (±45°, 1° step) + "Reset Roll";
  Tracking tab hotkey reference gains the ⌘⌥[/] row.
- **Persistence**: `MonitorConfig.rollDegrees: Float?` (schema v4). Carried on the
  world-side save (`rebuildArrangementFromRenderer` reads the live renderer
  snapshot), applied at attach (`configureRendererMonitors` / `addMonitor`), and
  captured/re-applied by layout slots (`saveCurrentLayout` / `applyLayout`).

## Feature B — 90° portrait (display-level)

Per-monitor orientation, implemented by RECREATING the virtual display with
swapped logical dimensions (e.g. 5120×1440 → 1440×5120), keeping the HiDPI 2×
backing and the SAME identity/serial (`contentSerial(forIndex:)`) so macOS
arrangement memory keys correctly.

- **Model**: `MonitorConfig.portrait: Bool?` (schema v4). `widthPoints`/
  `heightPoints` always store the LANDSCAPE resolution preset; orientation is
  orthogonal. New `physicalPoints(forIndex:)` returns the saved dims **swapped
  when portrait**, and is the single source for both the `makeVirtualDisplay`
  call sites (attach step 4 + `addMonitor`) and `monitorAspect` (so the AR quad
  aspect flips, giving a taller-than-wide portrait quad that keeps the monitor's
  world position/size scale).
- **Runtime switch** (`setMonitorOrientation(index:portrait:)`, via the command
  layer): OWN monitors only. Persists the flag first (so the recreate reads it),
  then reuses the 4J-3c own-recreate machinery — stop stream, detach quad
  texture, release the virtual (autoreleasepool), retarget the quad aspect via
  `setMonitorAspect`, `virtualsParked=false` + `advanceTopologyGate` → attach
  recreates the swapped-dims virtual, re-parks, re-captures. Expect the scramble
  replay; the guardian handles it (same as own↔mirror).
- **macOS-side**: `setPortraitFlag` DROPS the saved `macOSOriginX/Y` for that
  monitor (the old shape's origin is nonsense for the swapped dims — 4J-2b rule),
  so park places the portrait display fresh side-by-side, then the post-park
  settle captures + persists the new origin. The existing overlap sanity-clamp
  still applies.
- **Mirror monitors are disabled** for rotate (their shape follows the real
  display): menu item disabled with a tooltip; Settings button disabled; the
  command/AppDelegate guard rejects it with an AR toast. Fine roll IS still
  allowed on a mirror monitor (it's a render-only tilt).
- **UI**: a "Rotate 90° (Portrait)" / "Rotate to Landscape" button in the
  Settings Displays row AND the menu-bar per-monitor submenu.
  `monitorIsPortrait(index:)` reads the live virtual's pixel dims for the label.
- **Layout slots**: `applyLayout` re-applies orientation via
  `reconcileOrientationsToArrangement` (releases any own monitor whose live
  orientation ≠ the slot, so the re-park rebuilds it at the swapped dims) — this
  also closes the 4J-3c limitation for orientation specifically (source is still
  not re-applied to already-present monitors).

## Schema

`Arrangement.currentVersion` **3 → 4**. Two new optional `MonitorConfig` fields
(`rollDegrees`, `portrait`), tolerant decode as before (a v3 file → both absent →
no tilt / landscape). `layouts.json` inherits both for free (Layout reuses the
`Arrangement`/`MonitorConfig` Codable types).

## Files

New: this notes file. Modified: `ArrangementStore.swift` (v4 + 2 fields),
`Renderer.swift` (rollDegrees + rotationZ + setters + snapshot),
`AppCommands.swift` (rotate/roll/orientation verbs),
`EventTapController.swift` (`.rotate` ⌘⌥[/] ),
`AppDelegate.swift` (`.rotate` dispatch, `physicalPoints`, orientation-aware
creation + aspect, `setMonitorOrientation`/`setPortraitFlag`/
`monitorIsPortrait`/`reconcileOrientationsToArrangement`, roll+portrait in
rebuild/settings-snapshot/applyLayout), `SettingsModel.swift` + `SettingsView.swift`
(roll stepper + reset + rotate button + hotkey row), `MenuBarController.swift`
(rotate item in the monitor submenu). Not touched: `project.pbxproj`.

---

## Wear-test — exit criteria & results

| # | Criterion | Result | Notes |
|---|-----------|--------|-------|
| 0 | **4J-3c leftovers** (its criteria 3–5 + c2 sub-checks): mirror persists across relaunch; explicit mirror→own works; unplug a mirrored source → auto-revert + toast; regression sweep (layouts, memory both sides, Move Mode, identify, glasses replug) | _pending_ | Carried in from 4J3C_NOTES — close before signing off new features. |
| 1 | Fine roll: tilt Monitor 2 ±few° via ⌘⌥[/] and Settings; reset to 0; persists across relaunch; composes sanely with billboard toggle + recenter (no wall skew) | _pending_ | Watch `Monitor N roll: …°`; roll is per-monitor, wall recenter must not skew it. |
| 2 | Portrait: rotate Monitor 1 → System Settings shows a tall rectangle; drag a window there + maximize → portrait proportions; readable in AR; rotate back → desktop + arrangement intact | **PASS** (user-confirmed 2026-07-09: *"the portrait works awesome and is what I like"*) | |
| 3 | Portrait survives quit/relaunch AND glasses unplug/replug (orientation + position restored both sides) | _pending_ | v4 arrangement carries `portrait`; recreate on attach reads it. |
| 4 | Layout slots capture orientation + roll (save a portrait layout, switch to a landscape layout, switch back) | _pending_ | `applyLayout` reconciles orientation + pushes roll. |
| 5 | Mirror-source monitor: rotate button disabled (tooltip); fine roll still allowed | _pending_ | |
| 6 | User verdict verbatim on both | _pending_ | |

## Risks / watch-items

- **Portrait backing size**: 5120×1440 → portrait 1440×5120 → 2880×10240 HiDPI
  backing. 4J-3b proved 10240-wide backing is accepted; 10240-tall is the same
  budget rotated. If `CGVirtualDisplay` rejects it, the recreate caps like any
  failed creation (logged). Watch `topology … created` vs `creation FAILED`.
- **Scramble replay on recreate**: releasing + recreating a content virtual mid-
  session fires the 26.5 hijack + guardian pass (same as an own↔mirror switch,
  already proven). Watch for a brief re-mirror then self-heal.
- **Saved macOS origin dropped on rotate** is intentional (old shape). The
  portrait display re-parks side-by-side; the user re-drags once and it persists.
- **Roll clamp ±45°** is a first guess; widen if the wear-test wants more tilt.
- In-AR: a rolled selection/Move-Mode border rolls with the panel (border shares
  the rolled base) — expected.

## Merge

After the user confirms the wear-test, propose a commit referencing this notes
file (git discipline ground rule — never commit autonomously).
