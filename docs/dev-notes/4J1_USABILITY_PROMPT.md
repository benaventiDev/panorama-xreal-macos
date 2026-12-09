# 4J-1 — Daily-driver usability: cursor confinement + global hotkeys
# Prompt for Xcode Claude Code Extension
# MODEL: Opus — spec-driven implementation; the plan and notes contain the
# answers. Escalate to Fable only if an approach here is defeated by
# undocumented OS behavior (write findings to the notes file first).

Paste into the Claude Code extension in Xcode (NOT the desktop app).

Project: `<repo-root>/`,
Swift app `poc-swift-display/XrealPOC2/` (repo clean at `bd81f4a`).

READ FIRST: `poc-swift-display/XrealPOC2/POC4I_NOTES.md` (§wear-test rows 2
and 4 — the two user asks this session fixes), `POC4I_PROBE_NOTES.md`
(macOS 26.5 traps), `planning/xreal-mac-app-pocs.md` §Ground rules (commit
discipline, model policy).

## Context: first product-phase session

The 4I wear-test passed 6/6. Two usability complaints came out of it,
verbatim from the user:
1. "it would be nice if we could make it [the compositor virtual] disapear
   or if that is not possible at least limit the mouse it can't go there"
2. Keyboard controls (=/-, R, B) need app focus — with Chrome focused on
   the content monitor, keys go to Chrome.

## Task A — Cursor confinement

Keep the mouse out of the COMPOSITOR virtual display's rect. (The CONTENT
monitor "Xreal Monitor 1" must remain fully mouse-accessible — that's where
the user works.)

Suggested approach, in order of preference:
1. A `CGEventTap` (listenOnly won't do — needs `.defaultTap` to modify) on
   mouse-moved/dragged events: when the pointer would enter the compositor
   rect, clamp/warp it back (`CGWarpMouseCursorPosition` +
   `CGAssociateMouseAndMouseCursorPosition` care). Requires Accessibility
   permission (app is unsandboxed; one-time TCC grant — record the UX).
2. If the event-tap approach fights the OS (warp fighting, cursor stutter
   at boundaries), fall back to reactive: poll/observe cursor location and
   bounce it out, accepting brief excursions.
Also try the cheap structural mitigation first and record whether it's
enough on its own: park the compositor's origin so it shares the minimum
possible border with real displays (corner-diagonal adjacency) — macOS only
lets the cursor cross where rects are adjacent.

Constraints:
- Confinement active only while the app is attached (glasses live); fully
  released on teardown/quit — no zombie event taps.
- Must not interfere with FIX-1 guardian moves or the attach state machine.
- If Accessibility permission is denied, degrade gracefully (log + skip
  confinement, never block attach).

## Task B — Global hotkeys

Make resize (=/-), recenter (R), billboard toggle (B) work while ANY app
has focus. Suggested: a `CGEventTap` keyDown tap (same Accessibility grant
as Task A — one permission, two features) filtered to a modifier combo so
we don't steal plain keystrokes from the focused app. Proposal (confirm
with the user before implementing): Cmd+Option+= / Cmd+Option+- /
Cmd+Option+R / Cmd+Option+B, keeping the old unmodified keys working when
the AR app itself has focus. Swallow the hotkey events (don't pass them
through). Per the plan's old note, per-monitor recenter (Cmd+K+N style)
is 4J-2 territory — single-target recenter is fine here.

## Wear-test — exit criteria (user participating)

1. With Chrome focused on Xreal Monitor 1: mouse cannot enter the
   compositor rect from any approach direction; no cursor stutter near
   real-display boundaries; content monitor fully accessible.
2. All four hotkeys work with Chrome focused; plain =/R/B still work when
   the AR app is focused; Chrome does not receive swallowed combos.
3. Unplug/replug and quit: confinement and taps torn down cleanly (verify
   no event tap left running via log + behavior).
4. One-time Accessibility grant flow recorded in notes (4J-4 wizard input).

## Wrap-up

Write `poc-swift-display/XrealPOC2/4J1_NOTES.md` (what landed, approach
chosen for confinement and why, permission UX, per-criterion results, user
quotes). Ask the user for commit approval. If cursor confinement proves
OS-hostile after two approaches, stop, document exactly what fought back,
and leave it for a Fable escalation — do not burn the session on it; Task B
alone is still a shippable win.
