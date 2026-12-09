# 4J-3a — Menu-bar app + command layer + Move Mode + group recenter
# Prompt for Xcode Claude Code Extension
# MODEL: Opus — spec-driven UI implementation; design decisions are all made.

Paste into the Claude Code extension in Xcode (NOT the desktop app).
Project: `<repo-root>/`,
Swift app `poc-swift-display/XrealPOC2/` (main at `a7e19a1`).
Feature branch + merge-after-wear-test.

READ FIRST:
1. `planning/4J3_UI_DESIGN_REFERENCE.md` — the researched UI design
   (Immersed/Virtual Desktop patterns adapted to this app). This session
   implements its menu-bar menu + interaction model; the settings window
   and layouts are 4J-3b.
2. `planning/xreal-mac-app-pocs.md` — §"Product expectation added by user
   2026-07-07" (UI-first, single command layer rule) + §Ground rules.
3. `poc-swift-display/XrealPOC2/4J2_NOTES.md` + `4J2B_NOTES.md` — current
   hotkey actions and arrangement machinery.

## User decisions (made 2026-07-08 — implement, don't re-ask)

- Move Mode: **mouse drag + arrow keys** (mouse captured while active).
- Main recenter: **whole wall as a rigid group**; per-monitor recenter
  stays via select+R.
- Placement controls: **position + size only** (no pitch/curve this session).
- First glasses connect: **auto-create Monitor 1** (full flow is 4J-3b;
  nothing to build here — current behavior already conforms).
- Settings window (4J-3b): native tabbed — noted for the architecture.

## Task 1 — Command layer (do this first; it's the plan's standing rule)

Extract every user-facing action into a single `AppCommands` (or similar)
layer: selectMonitor(n), nudge(dx,dy,coarse), resize(±), recenterMonitor,
recenterWall, toggleBillboard, toggleMoveMode, addMonitor/removeMonitor
(wire to existing targetMonitorCount machinery). EventTapController's key
handlers become thin dispatchers into it; the menu items call the same
functions. No logic left in key handlers. This is refactoring of working
code — keep behavior identical and verify by wear-test smoke check before
building UI on top.

## Task 2 — Menu-bar app

Per the design reference's menu spec: LSUIElement app (no Dock icon —
confirm with user at wear-test whether they miss the Dock icon), menu-bar
status item with: status line (glasses connected/attached state, monitor
count), monitor slots 1–3 (checkmark = enabled, click = add/remove via
command layer, shows the hotkey), Recenter (wall), Move Mode toggle,
Billboard toggle, Settings… (stub opening a placeholder window — 4J-3b
fills it), Quit. Menu state must live-update from the attach state machine
(attached/detached/monitor count changes).

## Task 3 — Group recenter

`recenterWall`: re-anchor the ENTIRE arrangement in front of the current
head yaw, preserving all relative positions/sizes (rigid transform of the
wall). Rebind: ⌘⌥R = wall recenter (the universal action, per design
reference), select+R keeps per-monitor behavior. Persist nothing extra —
positions update through the existing ArrangementStore save path.

## Task 4 — Move Mode

Toggle via menu or ⌘⌥M. While active:
- Mouse is captured (CGEventTap already exists — extend it; suppress normal
  pointer movement) and drags the SELECTED monitor along the wall (X/Y);
  scroll wheel = resize; arrows still nudge; 1/2/3 switch selection;
  Esc or ⌘⌥M exits.
- Visual feedback in AR: selected monitor gets a visible border/highlight
  while Move Mode is on (the 4J-2 selection flash made persistent during
  the mode).
- Safety: Move Mode auto-exits on detach/teardown and never survives quit;
  mouse capture MUST be released on every exit path (a stuck captured
  mouse is a system-hostage bug — treat any doubt here as blocking).
- All movement flows through the command layer → ArrangementStore saves as
  usual.

## Wear-test — exit criteria

1. Command-layer refactor: all existing hotkeys behave exactly as before
   (smoke check first, before UI work — catch regressions early).
2. Menu bar: every menu action works with any app focused; state
   (attach/detach, monitor count) updates live; add/remove monitor from
   the menu works end-to-end (display created/released, quad appears/goes).
3. ⌘⌥R re-anchors the whole wall in front of the user, relative layout
   preserved; select+R still does single-monitor.
4. Move Mode: drag + scroll-resize + arrows work; selection border visible;
   Esc exits; mouse ALWAYS released (test: toggle rapidly, unplug glasses
   while active, quit while active).
5. Arrangement memory still intact after moving monitors via Move Mode
   (quit/relaunch → same).
6. User verdict on the menu-bar app feel, verbatim (4J-3b input).

## Wrap-up

`poc-swift-display/XrealPOC2/4J3A_NOTES.md`, per-criterion results, command
layer API listing (4J-3b builds on it), merge approval after wear-test.
