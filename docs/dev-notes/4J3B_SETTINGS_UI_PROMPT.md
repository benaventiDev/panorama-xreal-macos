# 4J-3b — Settings window + layout slots + first-run flow (+ 4J-3a polish)
# Prompt for Xcode Claude Code Extension
# MODEL: Opus — spec-driven UI implementation; design decisions all made.

Paste into the Claude Code extension in Xcode (NOT the desktop app).
Project: `<repo-root>/`,
Swift app `poc-swift-display/XrealPOC2/` (main at `a581131`).
Feature branch + merge-after-wear-test.

READ FIRST:
1. `planning/4J3_UI_DESIGN_REFERENCE.md` — settings-window spec (4 tabs),
   layouts, first-run flow. This session implements the rest of it.
2. `poc-swift-display/XrealPOC2/XrealPOC2/4J3A_NOTES.md` — command layer
   API and menu-bar structure this builds on.
3. `planning/xreal-mac-app-pocs.md` §Ground rules.

## Task 0 — 4J-3a user feedback (do first, small)

Verbatim user feedback, all three accepted:
1. **Selection highlight must not persist.** On selecting a monitor
   (⌘⌥1/2/3 or menu), show the border/highlight for ~1 s then fade out.
   Outside Move Mode nothing stays highlighted.
2. **"Identify Monitors" action on the menu-bar icon:** shows each
   monitor's number rendered ON that monitor in AR (big numeral overlay),
   active/selected one visibly highlighted, all fading after a few
   seconds. (Same idea as macOS display-identify.) Also give it a hotkey
   via the command layer.
3. **Move Mode border stays persistent (correct as-is) but make it
   thinner/subtler** — "not that big."

## Task 1 — Settings window (native, tabbed — user decision)

Per the design reference's tab spec, wired ENTIRELY through AppCommands +
ArrangementStore (no new logic paths):
- **Displays:** per-monitor row — enable/disable, resolution preset
  dropdown (curated list; current 5120×1440 default), size stepper,
  position steppers (X/Y), recenter-this-monitor button, identify button.
- **Layouts:** the slots (Task 2) — save current, apply, rename, delete;
  option "restore layout on glasses connect" (default on — it's what
  arrangement memory already does, expressed in UI).
- **Tracking & Behavior:** billboard mode toggle (yaw-only/full — existing),
  wall-recenter button, launch-at-login checkbox (SMAppService), Move Mode
  mouse sensitivity if trivial, hotkey reference list (read-only this
  session; editor is future work).
- **About & Quality:** app version, glasses connection status, render/
  capture stats (reuse AV6 cadence + capture fps), log-file reveal button,
  and capture-resolution quality toggle ONLY if it reuses existing
  machinery trivially — otherwise leave for 4J-4 and say so.
Settings live-apply (no OK/Apply buttons); persist via existing stores.

## Task 2 — Layout slots (Immersed's best pattern)

Named snapshots of the full arrangement (monitor count, per-monitor
identity, AR position/size, macOS origins): save/apply/rename/delete, 3–5
slots, stored alongside `arrangement.json`. Applying a layout with a
different monitor count adds/removes displays through the existing attach
machinery. Expose in both the Settings tab and the menu-bar Layouts
submenu. The implicit "last state" memory keeps working independently of
slots.

## Task 3 — First-run flow

On first launch (no config file): a simple welcome window — permissions
checklist with live status (Accessibility, Screen Recording; buttons that
open the right System Settings panes), the one-time per-display "Use as:
Extended Display" note (from POC 4F, still required once per Mac), then
"plug in your glasses" → auto-create Monitor 1 (user decision) → a brief
in-AR overlay naming the three essentials (⌘⌥R recenter, ⌘⌥M move,
menu-bar icon for the rest) that fades away. Skippable at every step. No
account, no telemetry, nothing else.

## Wear-test — exit criteria

1. Task 0 items confirmed by the user: flash-and-fade selection, identify
   overlay, slimmer Move Mode border ("not that big" verdict).
2. Every settings control round-trips: change in UI → visible in AR →
   persists across relaunch → matches what hotkeys do (same command layer).
3. Layouts: save two different arrangements (different counts), switch
   between them repeatedly, relaunch → both intact; "restore on connect"
   honored.
4. First-run: delete config + TCC-reset (or simulate), walk the flow start
   to finish — permissions checklist reflects real grant state live; end
   state = working Monitor 1 + tutorial overlay seen and faded.
5. No regression: Move Mode, wall recenter, cursor confinement, arrangement
   memory, unplug/replug.
6. User verdict verbatim on the settings window vs the Immersed/VD feel
   they asked for.

## Wrap-up

`4J3A_NOTES.md`-style notes at
`poc-swift-display/XrealPOC2/XrealPOC2/4J3B_NOTES.md` (or alongside the
other notes — match 4J-3a's location), per-criterion results, merge
approval after wear-test.
