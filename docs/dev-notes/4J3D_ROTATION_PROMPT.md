# 4J-3d — Monitor rotation: fine roll + 90° portrait
# Prompt for Xcode Claude Code Extension
# MODEL: Opus — additive features on existing machinery, design decided.

Paste into the Claude Code extension in Xcode (NOT the desktop app).
Project: `<repo-root>/`,
Swift app `poc-swift-display/XrealPOC2/` (main at `cee17fc`).
Feature branch + merge-after-wear-test.

READ FIRST: `XrealPOC2/4J3C_NOTES.md` (ContentMonitor model, aspect setter,
view refinements — roll must compose with gravity-vertical + face-pitch),
`4J2B_NOTES.md` (arrangement persistence), plan §Ground rules.

## Feature A — Fine roll (AR-side tilt)

Per-monitor roll angle about the panel's view axis (Z), small steps.
- Command layer: `rotateMonitor(±step)` — suggest 1° fine / 5° coarse
  (Shift), hotkeys ⌘⌥[ and ⌘⌥] on the selected monitor (confirm combo with
  user), plus steppers in Settings → Displays row and a reset-to-0 control.
- Renderer: compose roll AFTER yaw-billboard/face-pitch so the tilt is
  about the panel's own face axis regardless of where it hangs on the wall.
  Full-billboard mode: roll still applies (user tilt is intentional).
- Persist per monitor in ArrangementStore (+ layout slots); include in
  identify overlay state only if trivial.
- This is cosmetic tilt: the desktop inside stays landscape. Cursor
  confinement, Move Mode drag, and capture are unaffected (verify).

## Feature B — 90° portrait (display-level)

Per-monitor orientation: landscape ⇔ portrait, implemented by RECREATING
that monitor's virtual display with swapped logical dimensions (e.g.
5120×1440 → 1440×5120; keep HiDPI 2× backing, same identity/serial so
macOS-side arrangement memory keys correctly).
- Command layer `setMonitorOrientation`, UI: rotate-90° button in Settings
  row + menu-bar monitor submenu (own-source monitors only; disable with a
  tooltip for mirror monitors — their shape follows the real display).
- Flow reuses the mirror→own rebuild machinery from 4J-3c: stop stream,
  release virtual, create swapped-dims virtual, re-park, restart capture,
  update quad aspect via `setMonitorAspect`. Expect the scramble replay;
  guardian handles it.
- macOS side: System Settings must show the tall rectangle; windows must
  maximize portrait. Saved macOS origin may be nonsense for the new shape —
  sanity-clamp (4J-2b rule) and re-park if needed, then the new origin
  persists.
- AR side: portrait quad keeps the monitor's world position/size scale
  (height becomes the long axis); roll (Feature A) composes on top.
- Persist orientation per monitor (+ layouts). Arrangement schema bump with
  tolerant decode, as before.

## Wear-test — exit criteria

0. **4J-3c leftovers first** (from its notes, criteria 3–5 + c2 sub-checks):
   mirror persists across relaunch; explicit mirror→own works; unplug a
   mirrored source → auto-revert + toast; regression sweep (layouts, memory
   both sides, Move Mode, identify, glasses replug); record verdicts. These
   were pending — close them before new features.
1. Fine roll: tilt Monitor 2 ±few degrees via hotkeys and Settings; reset
   to 0; persists across relaunch; composes sanely with billboard toggle
   and recenter (no wall skew).
2. Portrait: rotate Monitor 1 to portrait → System Settings shows tall
   rectangle; drag a window there, maximize — portrait proportions; readable
   in AR; rotate back to landscape — desktop and arrangement intact.
3. Portrait survives quit/relaunch AND glasses unplug/replug (orientation
   + position restored both sides).
4. Layout slots capture orientation + roll (save portrait layout, switch to
   landscape layout, switch back).
5. Mirror-source monitor: rotate button disabled; fine roll still allowed.
6. User verdict verbatim on both.

## Wrap-up

Notes at `XrealPOC2/4J3D_NOTES.md`: per-criterion results incl. the closed
4J-3c leftovers, schema changes, anything packaging inherits. Merge approval
after wear-test.
