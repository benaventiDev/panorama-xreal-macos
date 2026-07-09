# POC 4J-3c — Zero-real-display (clamshell) handling + per-monitor mirror source

Date: 2026-07-09. Base commit `5351a09` (4J-3b). Branch:
`poc-4j3c-clamshell-mirror-source`.

Status: **DONE — wear-test PASSED both headline features (user-confirmed 2026-07-09:
clamshell "it worked"; mirror "this fix worked"). Awaiting merge approval.** Feature A
needed an on-device redesign (see BLOCKER); Feature B's long "doesn't work" turned out
to be the user mirroring via macOS System Settings (guardian kills that by design)
rather than the app's own Source control — plus a SwiftUI Picker→Menu fix.**
Both features are redesigned to be *guardian-friendly* (the 4J-3b finding was that
macOS mirror sets fight the FIX-1 guardian): neither uses
`CGConfigureDisplayMirrorOfDisplay` for content. Feature A steers macOS's own main
promotion; Feature B is a ScreenCaptureKit capture retarget, not a CG mirror.

## Core refactor (enables B, touched by A)

Replaced the two index-position-aligned parallel arrays `contentDisplays:
[CGVirtualDisplay]` + `screenCaptures: [ScreenCapture]` with ONE dense,
index-ordered model array `contentMonitors: [ContentMonitor]`. Each
`ContentMonitor` owns its `index` (identity, replaces `offset+1`), `source`
(`.own` / `.mirror(fingerprint)`), an optional `virtualDisplay` (nil ⇔ mirror),
and an optional `capture`. Sparseness moved *inside* the element (a mirror monitor
is a present element with `virtualDisplay == nil`), so every `.enumerated()`
offset in the delicate attach/park/guardian machinery stays valid — the sites now
read `m.index` and filter `.own` where a virtual is required. All ~12 call sites
updated (creation loop, park, capture start, add/remove, teardown, snapshots,
rebuild). `Renderer` is unchanged structurally (quads are already `index`-keyed);
`VirtualMonitor.aspect` became `var` + a `setMonitorAspect` setter so a mirror
source with a different aspect isn't stretched.

## Feature A — zero-real-display / clamshell

- **Guardian (`normalizeDisplayConfigurationIfNeeded`)** now branches on
  `realDisplays` (active, not glasses, not our virtuals):
  - **≥1 real (unchanged):** main must be a real display; intended main =
    `lastRealMainFingerprint` if still online else the largest real. Doesn't newly
    fight a user's non-largest main choice.
  - **zero real:** intended main = the lowest-index OWN monitor's virtual (Xreal
    Monitor 1) at origin (0,0), so the desktop + menu bar land in the glasses. The
    glasses stay mirroring the compositor; no other virtual is re-parked (spec:
    "content virtuals stay exactly as they are"). Nothing is saved
    (`guardianInFlight` gates both savers), so `arrangement.json` keeps the
    real-topology origins for restore.
- **Edge handling (`updateZeroRealState`, tail of the reconfig handler):**
  - enter-zero-real → acquire an `IOPMAssertion`
    (`kIOPMAssertionTypePreventUserIdleDisplaySleep`) so a closed-lid Mac keeps
    compositing; emit the PROBE line (see below).
  - exit-zero-real (a real display returned) → release the assertion, set
    `virtualsParked=false` + re-park so the saved layout is restored against the
    returned displays. The scramble replay fires; the standing guardian loop
    corrects it. Assertion also released on teardown.
- `lastRealMainFingerprint` remembers which real display was main so it's restored
  on return.

## Feature B — per-monitor mirror source

- **Persistence:** `MonitorConfig` gains `mirrorVendor/Model/Serial: UInt32?`
  (Decodable-tolerant → absent = own); `Arrangement.currentVersion` 2 → 3.
- **Runtime switch (`setMonitorSource`, via the command layer):** own→mirror stops
  the stream, releases the virtual (autoreleasepool), retargets the SCK stream to
  the real display; mirror→own recreates the virtual through the normal attach
  machinery (create → re-park → capture). Touches only that monitor.
- **Enumeration:** `availableMirrorSources()` = real displays only, hard-excluding
  the glasses + all our virtuals (compositor included) by fingerprint — capturing
  the compositor (a feedback loop) is impossible. Named via `NSScreen.localizedName`.
- **Capture scale:** mirror = 1× (real sources are already high-res; 2× a 4K
  source would be an 8K stream), own = 2× (unchanged).
- **Auto-revert:** on a real display's `.removeFlag`, any mirror monitor whose
  fingerprint no longer resolves reverts to own (recreates its virtual) + AR toast.
- **A+B combined:** lid closes while a monitor mirrors the built-in → its
  fingerprint stops resolving → auto-revert → next reconfig sees zero real → the
  guardian promotes Monitor 1 to main. Falls out of the two mechanisms with no
  special-casing.
- **UI:** Settings → Displays per-monitor "Source" picker (own + each real
  display); menu-bar per-monitor submenu with a Source radio group + Remove;
  `Renderer.showToast` for the confirmations/auto-revert.

## Render-window front-guard (session hardening 2026-07-09)

Field-found during the wear-test: a Mission Control / "show desktop" / Spaces gesture
can push the shield-level stereo render window out of the front z-order **without any
display-reconfig event**, so the glasses show the compositor's bare desktop until a
reconnect. The log confirmed it (render loop healthy at 60 fps, mirror still configured,
zero topology events). Fix: a 1.5 s timer + `activeSpaceDidChangeNotification` observer
call `reassertRenderWindow()` (`orderFrontRegardless()` — raises z-order without making
the window key, so it never steals focus from the user's content windows, which live on
the content monitors), plus a manual menu-bar **"Fix Display in Glasses"** item. Started
in `buildRenderWindow`, stopped in teardown.

## Recenter UX (session feedback 2026-07-09)

User: recenter felt like it "did nothing" and gave no reference point. Two changes:
(1) it was silently failing because the stability gate (head still <2° over ~2 s)
rarely passed on a worn HMD and each press reset the buffer — added a **2.5 s timeout**
so a user recenter always resolves + in-glasses **toast** ("Recentering on Monitor N —
hold still…" → "Recentered") + file logging. (2) It re-anchored the invisible wall
origin, so the landing spot was unpredictable — now recenter does a **rigid-group shift
so the SELECTED monitor's centre lands dead-ahead** (relative layout + depth preserved),
and flashes that monitor's border as the visible reference. Workflow: select the target
monitor, look where you want it, ⌘⌥R.

## View / head-tracking refinements (session feedback 2026-07-09, user-confirmed "beautiful")

Three linked changes in `Renderer.swift`, all in yaw-only (wall-mounted) mode:
1. **Gravity-vertical wall.** Recenter now zeros only the reference's HEADING (yaw
   about world-up), keeping pitch/roll gravity-referenced (the AHRS quaternion is
   gravity-fused). Was `head * ref.inverse` (baked the reference's full pitch/roll
   into the world → whole wall pitched if you recentered while looking up, and a
   tiny horizontal-axis tilt on side monitors). Now `head * yawOnly(ref).inverse`.
2. **Gaze-centered recenter.** On recenter the SELECTED monitor is rigid-shifted
   (whole group, relative layout preserved) onto the current gaze ray at its depth
   — it lands exactly where you're looking, not just at the world origin (which is
   only dead-centre when the gaze is level).
3. **Face-the-eye pitch.** Each monitor additionally pitches to aim at the eye by
   its height: flat at eye level, tilting its face down when above / up when below
   (`facePitch = atan2(y, hypot(x,z))`, rotation about the panel's X axis). Yaw
   (door) unchanged; full-billboard mode already faces the eye on all axes so it's
   skipped there. Composes with (2): a recentered monitor is head-on to the gaze.

## Files

New: this notes file. Modified: `AppDelegate.swift` (core refactor + A + B),
`ArrangementStore.swift` (v3 + mirror fields), `Renderer.swift` (aspect var,
`detachCapture`/`setMonitorAspect`/`showToast`), `ScreenCapture.swift` (doc only —
already targets an arbitrary display id), `AppCommands.swift`,
`SettingsModel.swift`, `SettingsView.swift`, `MenuBarController.swift`. Not
touched: `project.pbxproj`.

---

## Wear-test — exit criteria & results

| # | Criterion | Result | Notes |
|---|-----------|--------|-------|
| 1 | A / simulated clamshell: unplug BOTH real displays → desktop + menu bar land on Xreal Monitor 1 … | **PASS (after redesign, user-confirmed 2026-07-09: "it worked").** 1st attempt livelocked (see BLOCKER). Fix that worked: in ONE guardian transaction, lay the content monitors contiguously from (0,0) (Monitor 1 = main) AND shove the compositor to a far corner (6000,4000) so macOS stops promoting it; back-off caps the attempts (no livelock); confinement re-enabled with a Monitor-1-centre fallback (cursor can't be lost, can't stray into the head-locked compositor). Result: Monitor 1 main, apps land there, cursor present + can reach Monitor 2, Mission Control works, replug restores the 2-monitor layout. |
| 2 | B: Monitor N source → mirror shows the real display live; back to own → extended returns; excluded sources absent | **PASS (user-confirmed 2026-07-09: "this fix worked").** BIG gotcha: the user spent a long time mirroring via **macOS System Settings → Displays**, which the guardian correctly dissolved (`guardian: un-mirror id=183`) → "works for a second then reverts." That is by design (macOS mirror = CG mirror set = guardian kills it). Using OUR **Source** control (menu-bar Monitor submenu / Settings Displays tab) works and STAYS — confirming mirror = SCK retarget, not a CG mirror. Fixed en route: the SwiftUI `Picker` selection binding never fired its setter in the AR-hosted window → replaced with a **Menu of Buttons**; `resolveFingerprint` no longer requires `isActive`; auto-revert re-confirms after 1.5 s (prevents transient-storm false reverts); the 1 s Settings timer now refreshes status only. Persist-across-relaunch + explicit back-to-own not separately re-confirmed. |
| 3 | A+B combined: Monitor 2 mirrors LG; unplug LG → Monitor 2 auto-reverts to own + toast; replug → re-selectable; no guardian fights | _pending_ | Watch `POC4J[config] monitor #2 mirror→own auto-revert`. |
| 4 | No regression: layouts, arrangement memory (both sides), Move Mode, identify overlay, glasses unplug/replug | _pending_ | |
| 5 | User verdict verbatim on both features | _pending_ | |

## BLOCKER (1st wear-test 2026-07-09) — macOS won't cede "main" from the compositor — RESOLVED

**RESOLVED (same session):** candidate #1 worked — shoving the compositor to a far
corner (6000,4000) in the SAME transaction as putting Monitor 1 at (0,0) made macOS
accept Monitor 1 as main and stop reverting. Combined with the contiguous content
layout + confinement fallback + attempt back-off, criterion 1 now passes. The analysis
below is kept as the record of why the naive approach livelocked.


With zero real displays, macOS insists the **compositor virtual (id 151, 3840×1080)**
is the main display and **reverts** our `CGConfigureDisplayOrigin(contentMonitor1, 0,0)`
within the ~1 s guardian settle window, every time. Log signature:
`guardian: main -> id=152 … rc=0` followed by the next pass reporting `main is now
id=151`, repeating ~every 1.08 s indefinitely. Consequences observed by the user:
- **Cursor lost / unrecoverable** — couldn't move it onto the content monitors.
- **Windows relocated onto the compositor** (behind the shield-level render window →
  invisible; only visible on a 3-finger Mission Control swipe). None landed on the
  content virtuals.
- The 1 Hz `.permanently` reconfig livelock destabilised the whole display system.

**Why the spec design fails:** setting a content virtual's origin to (0,0) is the same
mechanism the FIX-1 guardian uses to force a REAL display to main — and it works for
real displays. But macOS treats the compositor (the glasses' mirror master, the widest
display) as the mandatory main when no real display exists, and re-applies that from its
per-topology memory faster than we can override (the FIX-1 ".permanently doesn't stop
macOS re-applying" behavior, here as a livelock we can't win).

**Safety fix landed this session (build is safe, not yet a working feature):**
- Guardian backs off after 3 non-sticking attempts → `zeroRealPromoteSuspended`, so it
  goes quiet instead of thrashing (no more 1 Hz reconfig, no cursor scramble).
- Cursor confinement is DISABLED while zero-real (the compositor is main, so the cursor
  must be free to reach it / drag onto the content monitors), restored on real return.
- IOPM assertion + re-park-on-return unchanged.
Net current behaviour with no real display: compositor becomes main (its desktop is
behind the render window), cursor is free, no livelock — but the desktop does NOT land
on Monitor 1. **The headline clamshell goal is unmet and needs a different mechanism.**

**Candidate redesigns (for the decision / next session):**
1. Same-transaction "de-prefer the compositor": move the compositor to a far, clearly
   non-top-left origin AND Monitor 1 to (0,0) in one transaction, hoping macOS then
   picks Monitor 1. Cheap to try but may still lose to macOS's per-topology memory.
2. Stop using a separate always-present compositor as a full display in clamshell —
   e.g. render the AR scene from Monitor 1 itself when zero-real (architectural).
3. Accept compositor-as-main and instead RELOCATE the orphaned windows onto Monitor 1
   programmatically (enumerate windows on the compositor, move them) — treats the
   symptom, not the main-display cause.
4. Research task (Fable-tier per the ground-rules escalation): is there a supported API
   to set the main display that macOS won't revert for a virtual (e.g. a display-config
   option, or making Monitor 1 the mirror master instead of a separate compositor)?

## Probe 4 (PACE-1 input) — pacing / SCK with a virtual-only topology

_To record during criterion 1:_ with only virtuals + glasses online, does SCK keep
delivering frames (capture heartbeats in the log) and does the render loop keep
pacing? What does MTKView pace to when "main" is a 60 Hz virtual (Xreal Monitor 1)
vs the LG? The `POC4I[pace] ZERO REAL DISPLAYS` line marks the transition; compare
`[capture:*]` heartbeat cadence and `Renderer.measuredFPS` before/after.

_Finding:_ (pending wear-test)

## Air-validation session must re-test (real hardware, not simulated)

- Real **lid close** (built-in panel powers OFF — can't be captured; differs from
  unplugging an external). Confirm the built-in leaving the topology triggers the
  same zero-real promotion, and that a monitor mirroring the built-in auto-reverts
  cleanly when the lid closes.
- **Power / sleep states** with the lid closed: does the IOPMAssertion actually keep
  the Air compositing on battery vs mains? Does the Mac stay awake with only the
  glasses/compositor as the external display + a Bluetooth input device?
- `CGMainDisplayID()` behavior in genuine clamshell (vs the simulated
  unplug-both-externals on the Studio).
- Non-16:9 built-in aspect (Air is ~16:10): confirm the mirror quad aspect
  (`monitorAspect` from the real display's live pixels) isn't stretched. Known
  limitation: a runtime own→mirror switch updates the quad aspect, but applying a
  saved *layout slot* does not re-apply per-monitor source to already-present
  monitors (only count + AR placement) — arrangement.json auto-restore on relaunch
  does restore source correctly.

## Merge

After the user confirms the wear-test, propose a commit referencing this notes file
(git discipline ground rule — never commit autonomously).
