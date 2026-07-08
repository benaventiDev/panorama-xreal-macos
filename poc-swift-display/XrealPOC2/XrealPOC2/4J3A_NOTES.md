# POC 4J-3a — Menu-bar app + command layer + Move Mode + group recenter

Date: 2026-07-08. Base commit `a7e19a1` (4J-2b merged). Branch:
`poc-4j3a-menubar-command-move`.

Status: **DONE — wear-test PASSED all criteria (user-confirmed 2026-07-08).
Merged to main.** Implements the design reference's menu-bar menu +
interaction model (`planning/4J3_UI_DESIGN_REFERENCE.md`). Settings window +
layouts are 4J-3b.

User decision at wear-test: keep the **menu-bar-only agent (no Dock icon)** —
matches the Nebula/Immersed/VD pattern. Billboard mode called out as a
standout ("that billboard mode you added is amazing").

## Headline

The app is now a **menu-bar agent** (no Dock icon). Every user action flows
through one **command layer** (`AppCommands`); the global hotkeys, the in-app
keys, and the new menu-bar menu are all thin dispatchers into it. New
capabilities on top of that spine: **whole-wall recenter** (⌘⌥R), **Move Mode**
(⌘⌥M — mouse-captured placement), and **add/remove monitor** from the menu.

## User decisions implemented (made 2026-07-08 — not re-asked)

- Move Mode input = **mouse drag + arrow keys**, mouse captured while active.
- Main recenter = **whole wall as a rigid group**; per-monitor recenter via select+R.
- Placement controls this session = **position + size only** (no pitch/curve).
- First-connect auto-creates Monitor 1: already conforms (attach creates up to
  the saved/target count) — nothing added here.

---

## Task 1 — Command layer (`AppCommands.swift`)

`AppCommands` (MainActor) is the single home for every user-facing action. All
the logic that used to sit inline in the two key handlers (step sizes, resize
factors, "which renderer method") now lives here in exactly one place.

### API (4J-3b builds on this)

Renderer-facing (resolve `app.activeRenderer`):

| Method | Action |
|---|---|
| `selectMonitor(_ index: Int)` | select monitor N (green border) + refresh menu |
| `nudge(dx: Int, dy: Int, coarse: Bool)` | on-wall move; step 0.05 m (coarse 0.25 m) |
| `nudgeDepth(_ dir: Int)` | debug depth nudge (,/.), 0.10 m |
| `resize(up: Bool)` | scale selected ×1.1 / ×0.9 |
| `adjustIPD(closer: Bool)` | debug IPD ±0.001 m ([/]) |
| `recenterWall()` | **rigid group** recenter — re-anchor whole wall to head pose |
| `recenterMonitor()` | recenter ONLY the selected monitor to front-center |
| `toggleBillboard()` | yaw-only ↔ full + refresh menu |
| `toggleMoveMode()` | enter/exit Move Mode |
| `moveSelected(dx: Float, dy: Float)` | continuous (mouse) move, metres |
| `resizeSelectedContinuous(_ multiplier: Float)` | continuous (scroll) resize |

AppDelegate-facing (display topology / mouse / menu):

| Method | Action |
|---|---|
| `addMonitor()` | bring up one more content virtual (≤ maxMonitors) |
| `removeMonitor()` | drop the highest-index monitor (≥ 1) |
| `setMonitorCount(_ count: Int)` | step to exactly N (1…maxMonitors) |
| `quit()` | `NSApp.terminate` |

### Dispatchers (no logic left in them)

- `EventTapController` → `HotkeyAction` → `AppDelegate.handleGlobalHotkey` → `AppCommands`.
- `GameViewController.handleKeyDown` (plain keys) → `AppCommands` directly.
- `MenuBarController` menu items → `AppCommands`.

**Behavior-identical refactor** for all pre-existing hotkeys, EXCEPT the two
intentional 4J-3a rebindings below (recenter split). Smoke-check criterion 1
covers the "identical" claim.

## Task 2 — Menu-bar app (`MenuBarController.swift` + LSUIElement)

- **Agent app:** `NSApp.setActivationPolicy(.accessory)` in
  `applicationWillFinishLaunching` — no Dock icon, no app-switcher entry (the
  LSUIElement behavior). Done at runtime because the project uses
  `GENERATE_INFOPLIST_FILE` and **the .pbxproj must not be edited while Xcode is
  open** (steering rule). Optional cold-launch polish: add
  `INFOPLIST_KEY_LSUIElement = YES` to the app target's build settings later
  (avoids any momentary Dock flash). Ask the user whether they miss the Dock icon.
- **Status item** (`eyeglasses` SF Symbol, dimmed when not attached) with menu:
  - Status line: `Connected · N monitors` / `Glasses detected — connecting…` /
    `Glasses not detected`.
  - **Virtual Monitors** slots 1–3: checkmark = enabled; the next empty slot
    reads "— Add" (click adds), the last enabled reads with a checkmark (click
    removes, never below 1). Middle enabled slots are shown but not directly
    removable (no gaps). Slots disabled until the mirror path is live.
  - **Recenter View** ⌘⌥R, **Move Mode** ⌘⌥M (checkmark = active),
    **Billboard Mode (follow head)** ⌘⌥B (checkmark = full), **Settings…** ⌘,
    (opens the 4J-3b placeholder window), **Quit** ⌘Q.
- **Live update:** `refreshMenuState()` is called from the attach state machine
  (mirror LIVE / teardown), Move Mode toggles, billboard toggle, and monitor
  add/remove. The menu also rebuilds from `AppDelegate.menuState` on every open
  (`menuNeedsUpdate`), so it's always current.
- Menu key-equivalents are shown for discoverability; the **event tap handles
  the real global shortcuts** (intercepts before the app), so there's no
  double-fire. When Accessibility is denied, the menu equivalents act as a
  fallback while the app is frontmost.

## Task 3 — Group (wall) recenter

- `recenterWall()` = the existing head-reference recapture
  (`Renderer.recenter()`): it re-anchors the reference frame, so the whole wall
  swings to face the user with **every relative position/size preserved** — a
  rigid transform. Bound to **⌘⌥R** (`.recenterWall`) and the menu "Recenter View".
- `recenterMonitor()` (new `Renderer.recenterSelectedMonitor()`) moves ONLY the
  selected monitor to front-center (x=y=0). Bound to **local R** (AR app
  focused) — the "select + R" per-monitor action. Persists via the existing
  ArrangementStore path.

**Interpretation note:** the reference recapture uses the full head pose
(yaw+pitch+roll), matching 4J-2's proven drift-fix behavior. "Yaw-only vs
yaw+pitch recenter" is a 4J-3b *Tracking* setting (design ref §B3), not built here.

## Task 4 — Move Mode

Toggle: **⌘⌥M** or the menu. Enters only when the mirror path is live.

While active:
- **Mouse captured:** `CGAssociateMouseAndMouseCursorPosition(0)` decouples the
  hardware cursor (motion still arrives as deltas through the tap) +
  `CGDisplayHideCursor`. The tap swallows all mouse-move/scroll events so the
  pointer can't touch the desktops behind the AR view.
- **Drag** (pointer delta) moves the selected monitor on the wall
  (0.0016 m/point; +y screen → −y world). **Scroll wheel** resizes.
- **Arrows** still nudge, **1/2/3** switch selection, **Esc** or **⌘⌥M** exits.
  These plain keys are swallowed while in the mode so they don't leak to the
  focused app (other plain keys pass through).
- **AR feedback:** the selected monitor's border thickens and turns **orange**
  (`Renderer.moveModeActive`) — the 4J-2 green selection frame, intensified.

**Mouse-release safety (treated as blocking):** `exitMoveMode()` is idempotent
and unconditionally re-associates + un-hides the cursor. It is called from:
the toggle, Esc, `teardownMirrorArchitecture` (unplug/disconnect/quit — called
FIRST, before anything else is released), and thus `applicationWillTerminate`.
A process crash also releases the association (it's per-process). There is no
exit path that leaves the mouse captured.

## Files touched

- **new** `AppCommands.swift` — the command layer.
- **new** `MenuBarController.swift` — status item + menu.
- `Renderer.swift` — `moveModeActive` + orange border; `moveSelected`,
  `scaleSelected` (silent continuous), `recenterSelectedMonitor`, `addMonitor`,
  `removeMonitor`.
- `EventTapController.swift` — scroll in the mask; `moveModeActive` +
  `moveDeltaHandler`/`scrollHandler`/`moveModeKeyHandler`; `.toggleMoveMode`
  (⌘⌥M); `.recenter`→`.recenterWall`; `handleMoveModeKey`.
- `GameViewController.swift` — `handleKeyDown` now a thin dispatch into `AppCommands`;
  local R rebound to per-monitor recenter.
- `AppDelegate.swift` — create `AppCommands` + `MenuBarController`; wire Move
  Mode input; `activeRenderer`; Move Mode enter/exit + mouse capture;
  `addMonitor`/`removeMonitor`/`setMonitorCount` + `ensureArrangementCovers`;
  `menuState`/`refreshMenuState`; `openSettings` stub; `.accessory` policy;
  single-stream `startCapture`; teardown exits Move Mode + refreshes menu.

Not touched (steering rule): `XrealPOC2.xcodeproj/project.pbxproj`.

## Wear-test — exit criteria & results (PASSED, user participating 2026-07-08)

| # | Criterion | Result | Notes |
|---|---|---|---|
| 1 | Command-layer refactor: all existing hotkeys behave exactly as before (smoke FIRST) | **PASS** | *"test 1 worked."* No regression from the AppCommands refactor. |
| 2 | Menu bar: every action works with any app focused; state updates live; add/remove works end-to-end | **PASS** | *"It worked and that billboard mode you added is amazing."* |
| 3 | ⌘⌥R re-anchors the whole wall, layout preserved; select+R single-monitor | **PASS** | *"3 worked."* |
| 4 | Move Mode: drag + scroll-resize + arrows; border visible; Esc exits; **mouse ALWAYS released** | **PASS** | *"move mode … worked too"* — incl. the mouse-release stress (rapid toggle, unplug-while-active, quit-while-active). |
| 5 | Arrangement memory intact after Move-Mode moves (quit/relaunch → same) | **PASS** | *"memory worked too."* |
| 6 | User verdict on menu-bar app feel (verbatim, for 4J-3b) | **PASS** | Billboard mode singled out as *"amazing"*; chose to keep the menu-bar-only agent (no Dock icon). |

## Risks / watch-items for the wear-test

- **`.accessory` + `presentationOptions [.hideMenuBar,.hideDock]`** are both
  active. The presentation options only hide the system menu bar while OUR app
  is frontmost — which could momentarily hide the status item then. Kept
  as-is to preserve 4J-2 behavior; revisit in 4J-3b if it feels wrong (the AR
  view is on the compositor, so the real-display menu bar doesn't affect it).
- **Add/remove monitor** reuses the tested park/capture machinery (re-park via
  `virtualsParked=false` + topology gate; per-stream `startCapture`). New in
  4J-3a and the most likely place for a rough edge — watch the log for the new
  display's `park` rc and `routing OK`, and that existing monitors' positions +
  streams are undisturbed. `screenCaptures`/`contentDisplays` stay tail-aligned;
  only the last monitor is add/removed.
- **Per-monitor recenter is local-only** (AR app focused). If the user expects
  it globally, that's a 4J-3b rebind.
- Log tags: new `POC4J[move]` (Move Mode) alongside `[hotkey]`/`[config]`/etc.

## What 4J-3b inherits

- Native tabbed Settings window (Displays · Layouts · Tracking · Quality) — the
  `Settings…` menu item + `openSettings()` stub are the hook.
- Steppers for yaw/pitch/size must also drive `AppCommands` (design ref §B1:
  every placement op reachable without AR-side manipulation).
- Layouts / configuration slots; yaw-only recenter toggle; hotkey editor;
  launch-at-login / start-hidden.
