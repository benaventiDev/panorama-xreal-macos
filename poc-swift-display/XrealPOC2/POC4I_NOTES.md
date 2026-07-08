# POC 4I — Implementation Notes: Mirror Architecture + First Big Virtual Monitor

Date: 2026-07-07. Builds on `POC4I_PROBE_NOTES.md` (all 10 probes) and
`FIX1_NOTES.md`. Base commit `6740a24`.

Status: **DONE — wear-test PASSED on all six criteria (2026-07-07,
user-confirmed: "ok now everything worked… everything still works").**
Three bugs were found and fixed during round 1 (see the wear-test
section); the final build cold-launches the full chain in ~12 s with
every transaction rc=0 and zero manual fixes.

## What landed

The mirror architecture is now the app's ONLY display path. The POC 4H
`CGDisplayCapture` attach path is DELETED (capture call, shield-level
window-on-glasses, post-capture self-checks, `capturedDisplayID` latch,
`CGReleaseAllDisplays` atexit, D1 fail-loud branch) — git history and
`POC4H_NOTES.md` preserve it. The `POC4I_MIRROR=1` env gate is gone; the
probe-7 scaffolding was promoted into the real flow.

### Attach state machine (`attachToGlasses`, AppDelegate.swift)

Re-entrant, one step per pass, driven by launch / reconfig callbacks /
IMU-init / settle timers. Strictly ALL topology before any capture
(probe 4 rule):

0. FIX-1 guardian normalization (standing repair loop, see below).
1. Glasses online, identified by vendor/model fingerprint 13895/12597 —
   **never by resolution** (closes the AV-1 side observation on
   `findGlassesCGDisplay()`; CG queries lie after mirror transactions).
2. SBS engage if the glasses aren't 3840 px wide (skipped once the mirror
   is up — a mirror-slave reads the set's mode, not its own).
3. Create **"Xreal Compositor"** — 3840×1080@60 LoDPI, identity
   vendor=0x5852 ("XR") product=0x0001 serial=0x0001. Single 60 Hz mode
   pins refresh to the glasses panel (probe 8: system auto-picks highest).
4. Create **"Xreal Monitor 1"** — 5120×1440@60 HiDPI, 10240×2880 backing
   (probe 1 recipe), identity vendor=0x5852 product=0x0002 serial=0x0001.
5. Park + post-creation normalization, one `.permanently` transaction:
   un-hijack any real monitor 26.5 pulled into mirroring our virtuals
   (+ default-mode restore, FIX-1 lesson); content parked immediately
   right of the real displays (must stay cursor-reachable — the user
   drags windows onto it); compositor parked far corner beyond it.
   `.permanently` so the un-hijack sticks per identity (probe finding)
   and parking persists across launches (probe 9).
6. Glasses hardware-mirror the compositor
   (`CGConfigureDisplayMirrorOfDisplay`, `.forSession` — deliberately NOT
   permanent: persisting a mirror onto a display that won't exist at next
   login would hand the scramble replay a new broken preference).
7. Borderless stereo render window on the compositor virtual (same POC 4H
   window recipe: shielding level, storyboard re-host, frame re-assert).
8. SCK capture of the content virtual at **native pixels**
   (cfg = SCDisplay points × 2 = 10240×2880 — folds in audit AV-4/H4;
   text sharpness is the point of the monitor). First frame verifies
   routing (FB17797423 re-check with TWO virtuals live); SCK display
   inventory is logged at start (glasses must be absent, both virtuals
   present).

### Guardian changes (FIX-1, extended for 4I)

- Runs after EVERY topology change including our own (26.5 scramble
  replay fires on all of them — probe extra finding 1). No longer gated
  on capture state.
- Excludes exactly ONE mirror from dissolution: glasses ← compositor.
  Everything else (Samsung hijacked onto our virtuals, glasses mirroring
  a real monitor, …) is dissolved with same-transaction mode restore.
- Wrong-main check extended: main must be a REAL display — never the
  glasses, never our virtuals (`isOwnVirtualDisplay` = vendor 0x5852).
- `staleMirrorModeDisplays` skips our virtuals (the compositor is a real
  3840×1080 display — the exact stale-SBS pixel signature it hunts).
- After a guardian fix, the render window's frame is re-asserted from the
  compositor's current bounds (moving main back to (0,0) re-bases the
  global coordinate space, silently invalidating cached frames).

### Teardown (`teardownMirrorArchitecture`)

Reverse order of construction: stop SCK → window down + VC re-host →
un-mirror glasses WITH same-transaction native-mode restore (probe trap
2: un-mirror alone wedges the slave; mode-sets then no-op silently) →
drop both `CGVirtualDisplay` refs inside an explicit `autoreleasepool`
(probe 10 sharp edge: the reference IS the display's lifetime). At quit,
`applicationWillTerminate` then pumps the run loop ~1.2 s and runs one
final guardian pass — the scramble replay fires on our own teardown.
Unplug mid-session takes the same path (mirror already died with the
glasses); replug rebuilds everything from scratch.

### PACE-1 companion (`enforceMainDisplaySixtyHz`)

Launch-time check: if the main display isn't at 60 Hz (the LG's silent-50
disease — bitten twice now), log loudly and restore a 60 Hz mode with
identical pixel+point dimensions, `.permanently`. MTKView paces to the
MAIN display, so this is load-bearing until the real pacing fix
(CVDisplayLink on the glasses — still deferred).

### Renderer

Quad geometry changed 16:9 → **32:9** (1.6 m × 0.45 m base) to match the
content monitor's 5120×1440 — a 16:9 quad would have squashed captured
text 2× horizontally. Fallback `test-image.png` (16:9) now renders
stretched; irrelevant once capture is live.

### AV-6 telemetry

Collector kept as-is. `presented: no samples, skipped=N` is EXPECTED on
the virtual display (known limitation, probe 7) — callback cadence is the
metric for now. Do not chase it; 4J inherits the telemetry gap.

## Wear-test — exit criteria & results (PENDING, user participating)

| # | Criterion | Result | Notes / user verbatim |
|---|---|---|---|
| 1 | Cold launch, glasses connected (both SBS states across runs): AR live in a few seconds, no manual fixes, LG stays main, Samsung untouched | PASS | Final build: full chain live at t≈12 s (compositor t=2.6, content t=5.9, park rc=0 t=6.7, mirror rc=0 t=7.8, window t=9.0, SCK routed t=12.3), no manual fixes, LG main, Samsung untouched. Round 1 (SBS-off start) had the guardian fix the plug-in scramble twice before the chain came up — same pattern as FIX-1 cycles. |
| 2 | Hiding: glasses absent from System Settings active arrangement, NSScreen, SCK enumeration; cursor can't occupy them. Virtuals ARE visible — how intrusive does that feel? (4J input) | PASS (hiding) | Glasses absent from SCK enum + active list, `mirrors=<compositor> active=0`; no distinct cursor rectangle. Compositor visibility verdict: "I still see the other xreal monitor I dont think it is a bug, but it wouold be nice if we could make it disapear or if that is not possible at least limit the mouse it can't go there" — confinement confirmed as the 4J ask. Arrangement pane shows the mirror set as two stacked rectangles (glasses on compositor) — surprised the user; Settings lists 5 "monitors" incl. the mirror pair. |
| 3 | Product moment: drag a real app window (e.g. Chrome) onto "Xreal Monitor 1", full-screen it, READ it in the glasses, head-turning to the 5120×1440 edges. Text legibility verdict, verbatim | PASS | "It worked now. As expected." Legibility: "yes" (usable to work in). Native 10240×2880 capture confirmed end-to-end. |
| 4 | World-lock, =/- resize, R recenter behave as before (no regression from losing the direct render path) | PASS | Tested after Cmd-Tab focus: world-lock under head turns, =/- resize, R recenter all behave as before ("everything still works"). Note: keyboard controls require app focus — with Chrome focused on the content monitor, keys go to Chrome (4J UX item). |
| 5 | Unplug mid-session → clean teardown; replug → full recovery | PASS | User-reported "it worked" — teardown + full automatic rebuild on replug (FFIWorkThread + guardian held up in the new architecture). |
| 6 | Quit → displays exactly as pre-launch (no stuck modes, no leftover virtuals, no scramble) | PASS | User-reported "it worked" — no leftover virtuals, LG/Samsung back to normal, glasses restored. |

Log: `/tmp/XrealPOC2.log` (tags: `POC4I[...][topology|mirror|capture|attach|teardown|pace]`,
plus the FIX1/POC4H/AV6 lines as before).

## Wear-test round 1 (2026-07-07) — mirror LIVE, three bugs found & fixed

The chain came up end-to-end on first launch: guardian handled the
plug-in scramble twice, both virtuals created, mirror engaged
(`glasses mirrors=35 active=0`), stereo window on the compositor, SCK
routing verified (`routing OK — first frame 10240x2880`), glasses ABSENT
from SCK enumeration. The user saw the ultrawide with a Chrome window on
it in the glasses ("I see a new ultra wide new screen… a chrome window
was moved there") — the product moment is within reach. Three bugs:

1. **Park raced display registration (rc=1001).** A queued reconfig
   event re-entered attach 1 ms after content creation, beating the
   0.6 s settle timer; `CGConfigureDisplayOrigin` on the just-created
   display returned rc=1001 inside a transaction that still completed
   rc=0 — and the code latched "parked" off the transaction rc alone.
   Result: "Xreal Monitor 1" reachable only through a narrow band on the
   Samsung's right edge; the user couldn't mouse into it. **Fixed:** a
   `topologyStepNotBefore` gate (every topology step pushes it forward;
   a recheck fires after it opens) + park success now requires every
   per-display rc, with retry.

2. **Guardian mirror-exclusion was instance-local.** Diagnosing #1, a
   RunCodeSnippet call launched a full SECOND app instance whose
   guardian (`compositorDisplay` = nil) saw the running instance's
   glasses←compositor mirror as a scramble and dissolved it — killing
   the live session. Any second instance or the probe CLI would do the
   same. **Fixed:** exclusion is now fingerprint-based (glasses ←
   vendor-0x5852 display), instance-agnostic. Lesson recorded: never
   RunCodeSnippet in this project while the app runs.

3. **No self-heal for an externally dissolved mirror.** After #2 the
   app kept rendering to the compositor while the glasses showed plain
   extended desktop — `mirrorConfigured` stayed latched. **Fixed:**
   attach now verifies `CGDisplayMirrorsDisplay(glasses) == compositor`
   each settled pass and re-arms the mirror step if not; the render
   window frame is also re-asserted on every settled pass.

UX observations from round 1 (4J input): the user could mouse into the
COMPOSITOR ("the xreal display… I can move the mouse to that display,
even though is not needed") — the expected exposure; cursor confinement
is 4J. The user initially read the virtuals as "not mirroring anymore,
it's a new display" — the two-virtual setup needs explaining (first-run
wizard material).

## Surprises

- 26.5 accepts an origin-configure on a <1 s-old virtual display by
  returning rc=1001 INSIDE a transaction that still completes rc=0 —
  per-display rcs must be checked, transaction rc is not enough.
- No Samsung hijack on virtual creation this launch (the probe session's
  permanent per-identity cure may extend further than expected, or the
  0x5852 identities were never poisoned). Un-hijack code stays — it's
  the guardian's job anyway.

## What 4J inherits

- Cursor confinement for the compositor rect (research B.3) — now a
  DIRECT user request, not just a candidate: "make it disapear or if
  that is not possible at least limit the mouse". Hiding it is not
  possible (it's the mirror source — the probes found no hidden-yet-
  drawable mechanism); confinement is the answer. The user articulated
  the danger precisely: "I could by mistake move the mouse to that area
  or send windows to that area which will be dangerous as I have no
  visual way to see it" (windows land UNDER the shield-level render —
  invisible). The diagonal corner-parking may already block plain mouse
  travel — untested; verify in 4J before building confinement.
- Virtual displays visible in System Settings — user accepts it ("I
  dont think it is a bug"). The Arrangement pane drawing the mirror set
  as two stacked rectangles confused them — first-run wizard should
  explain what "Xreal Compositor" and the stacked pair are.
- Keyboard controls (=/-/R) require app focus; when the user is working
  in Chrome on the content monitor, keys go to Chrome. 4J needs global
  hotkeys or an alternative control surface.
- Second-instance safety is now partially in the code (fingerprint-based
  guardian exclusion, mirror self-heal, identity-collision creation
  failure is logged and self-recovers when the other instance exits) —
  but a real single-instance guard (NSRunningApplication check at
  launch) is cheap 4J insurance.
- Telemetry gap: no glass-side presentation timing under the mirror path
  (AV-6 collector reports callback cadence only).
- Launch-before-scramble: guardian only helps while the app runs; the
  background-helper / login-item note from FIX1_NOTES stands.
- Multi-monitor, floating windows, cursor confinement, config UI,
  first-run wizard — all explicitly out of 4I scope.
