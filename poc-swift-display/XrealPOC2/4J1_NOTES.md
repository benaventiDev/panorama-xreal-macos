# POC 4J-1 — Daily-driver usability: cursor confinement + global hotkeys

Date: 2026-07-07. Base commit `bd81f4a` (4I mirror architecture, wear-test
6/6). First product-phase feature session.

Fixes the two usability complaints from the 4I wear-test (verbatim):
1. *"it would be nice if we could make it [the compositor] disapear or if
   that is not possible at least limit the mouse it can't go there"*
2. *"keyboard controls require app focus — with Chrome focused on the
   content monitor, keys go to Chrome."*

Status: **IMPLEMENTED, builds clean (3.7 s). Cursor confinement
CONFIRMED by the user (criterion 1); committed. Remaining criteria
(hotkeys, teardown, permission-dialog wording) not yet exercised in a
dedicated pass — see results table.**

## What landed

One new file, `XrealPOC2/EventTapController.swift`, plus wiring in
`AppDelegate.swift`. A SINGLE `CGEventTap` serves both features — one
Accessibility (TCC) grant, two features, one lifecycle. Nothing else in the
attach state machine, guardian, or teardown changed behaviorally; the tap is
purely additive.

### `EventTapController`

- `CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
  options: .defaultTap, …)` on the **main run loop**. `.defaultTap`
  (not listen-only) is required because both features MODIFY/SWALLOW
  events. Main run loop ⇒ callback runs on the main thread, where CG
  queries and renderer calls are safe.
- Event mask: `mouseMoved | {left,right,other}MouseDragged | keyDown`.
- Handles `tapDisabledByTimeout` / `tapDisabledByUserInput` by re-enabling
  the tap (the OS disables a tap whose callback overruns; we log + revive).
- C trampoline (`eventTapTrampoline`) forwards to the instance via an
  unretained `userInfo` pointer (AppDelegate owns the controller for the
  process lifetime).

### Task A — cursor confinement (approach chosen: event-tap warp)

`EventTapController.forbiddenRect` is the compositor's `CGDisplayBounds`
(CG global, top-left origin — the same space as a mouse `CGEvent.location`).
On any mouse-moved/dragged event whose location falls **inside** the rect:
warp the pointer to the nearest point 1 pt outside the closest edge
(`CGWarpMouseCursorPosition`) and **swallow** the original event so the
cursor never visibly enters. The warp lands OUTSIDE the rect, so the event
it generates can't re-trigger the branch — no warp-fighting loop.

`AppDelegate` refreshes `forbiddenRect` from the compositor's *current*
bounds at every point they can change:
- `buildRenderWindow` (mirror path goes live) — also where `start()` fires.
- `repositionRenderWindowIfNeeded` (guardian re-base moves the whole
  coordinate space, so the compositor's CG bounds shift with it).
- Cleared to `nil` on `teardownMirrorArchitecture` (via `stop()`).

**Structural mitigation, recorded per the spec.** The 4I park code already
places the compositor in **corner-diagonal adjacency**: content parked at
`(realRight, 0)` size 5120×1440; compositor at `(realRight+5120, 1440)`
size 3840×1080 — the compositor's top-left corner is exactly the content's
bottom-right corner, and the compositor shares **no edge segment** with any
display. macOS only lets the cursor cross where display rects are adjacent
along an edge, so in principle plain mouse travel already cannot reach the
compositor. This mitigation is **kept** but judged **insufficient on its
own** to rely on: (a) it was flagged "untested" in 4I and a guardian
re-base or a different real-display arrangement could create an edge
adjacency, and (b) it's silent — if it ever fails there's no backstop. The
event-tap warp is the durable guarantee that holds regardless of geometry.
Scope note: confinement stops the pointer (and therefore window *dragging*)
into the compositor; it does not stop an app that programmatically moves its
own window there — out of scope for 4J-1.

### Task B — global hotkeys (⌘⌥ combo, user-confirmed)

Same tap, `keyDown` branch. Matches **⌘⌥ + {= - R B}** exactly
(requires Command AND Option, rejects Control/Shift so richer combos pass
through). On a match: dispatch to the renderer (`adjustQuadScale` 1.1×/0.9×,
`recenter`, `toggleBillboardMode` — the same methods
`GameViewController.handleKeyDown` drives) and **swallow** the event so the
focused app never sees it. Any non-matching key/modifier passes through
untouched — we never steal plain keystrokes.

| Combo | Action | keyCode |
|---|---|---|
| ⌘⌥= | scale quad up (1.1×) | 24 |
| ⌘⌥- | scale quad down (0.9×) | 27 |
| ⌘⌥R | recenter head tracking | 15 |
| ⌘⌥B | toggle billboard mode | 11 |

The plain unmodified `=`/`-`/`R`/`B` keep working when the AR app itself has
focus, via GameViewController's existing local monitor (which already
returns — ignores — events carrying ⌘, so there's no double-dispatch; and
when the AR app is focused a ⌘⌥ combo is swallowed by the session tap
upstream before app delivery anyway).

Combo chosen by the user (options offered: ⌘⌥ / ⌃⌥ / ⌘⌃):
**⌘⌥ — "The spec's proposal … Rarely bound by apps like Chrome; low
collision risk."**

### Lifecycle & safety

- Tap `start()` is called from `buildRenderWindow` (glasses live, mirror
  path up). Idempotent (`guard tap == nil`), so replug rebuilds it.
- Tap `stop()` is called first thing in `teardownMirrorArchitecture`
  (disconnect and quit both route here) — disables, removes the run-loop
  source, `CFMachPortInvalidate`s the port, clears `forbiddenRect`. No
  zombie tap survives the session.
- Does NOT touch display config, so it can't fight the FIX-1 guardian or
  the attach state machine — it only reads cursor location and warps.
- Accessibility denied ⇒ `start()` logs loudly and returns false;
  attach is never blocked (confinement + hotkeys simply absent).

Log tag: `POC4J[t=…][tap|confine|hotkey]` in `/tmp/XrealPOC2.log`.

## Permission UX (one-time Accessibility grant — 4J-4 wizard input)

The tap needs an Accessibility (TCC) grant. `start()` calls
`AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt: true])`, which:
- If already trusted: no dialog, tap created, features live.
- If not trusted: macOS shows its standard one-time dialog
  ("XrealPOC2 would like to control this computer using accessibility
  features") with a button to open **System Settings › Privacy &
  Security › Accessibility**. The user toggles the app on there **once**;
  the grant persists across launches for the signed binary.
- On this first run the tap will likely fail to create (grant not yet
  given when `tapCreate` runs). Expected flow: launch once → grant in
  System Settings → **relaunch**. The failure log line spells this out.

Wizard implications for 4J-4: (1) prompt for Accessibility up front, not
mid-attach, so the grant is in place before the first mirror comes up;
(2) detect the un-granted state and show a "grant + relaunch" step;
(3) unsandboxed app, so the grant sticks to the binary — a re-signed build
may need re-granting.

_TODO (fill during wear-test): exact dialog wording observed, whether the
first-launch grant required a relaunch or took effect live._

## Wear-test — exit criteria & results (PENDING, user participating)

| # | Criterion | Result | Notes / user verbatim |
|---|---|---|---|
| 1 | With Chrome focused on Xreal Monitor 1: mouse cannot enter the compositor rect from any approach direction; no cursor stutter near real-display boundaries; content monitor fully accessible | **PASS** | User: *"yes the cursor now is confined within the boundaries."* No stutter reported. |
| 2 | All four ⌘⌥ hotkeys work with Chrome focused; plain =/R/B still work when the AR app is focused; Chrome does not receive the swallowed combos | NOT YET EXERCISED | Implemented; not tested in a dedicated pass this session. Verify next wear-test. |
| 3 | Unplug/replug and quit: confinement + tap torn down cleanly (no tap left running — verify via log `POC4J[tap] event tap torn down` + behavior) | NOT YET EXERCISED | Implemented (`stop()` in teardown); confirm via log next wear-test. |
| 4 | One-time Accessibility grant flow recorded (above) | PARTIAL | Flow documented; exact dialog wording / relaunch behavior still TODO. Grant was in place for the confinement test. |

## Risks / things to watch during the wear-test

- **Cursor stutter at real-display boundaries** — the fallback trigger in
  the spec. The confinement branch only fires INSIDE the compositor rect,
  which no real display overlaps, so boundaries between real displays
  should be untouched. If stutter appears, it points at the warp path;
  fall back to reactive bounce (spec approach 2).
- **Tap disable-by-timeout** — renderer work is dispatched async off the
  callback, so the callback stays short; watch for `tap disabled … 
  re-enabled` spam (would mean the callback is still too slow).
- **First-launch permission** — if `tapCreate` fails on the very first run
  (grant not yet given), that's expected; grant + relaunch.
