# POC 4J-3f — LIVE resolution change (retry both approaches)

Date: 2026-07-09. Base: `main` tip (contains the merged 4J-3d roll+portrait,
4J-3e curve, and 4J-3e-follow-up resolution-on-reconnect). Branch:
`poc-4j3f-live-resolution` (branched from main, == `poc-4j3d-roll-portrait` tip
`4cceccd` in tree). **Never commit until user confirms the wear-test.**

Status: **WEAR-TEST PASS (user-confirmed 2026-07-10: "It worked now … I'm really
happy with what we have now").** Live resolution ships via mode **A (full
rebuild)** — the only path that routes correctly (see ROOT CAUSE). Awaiting commit
approval.

## OUTCOME (2026-07-10)

Live resolution change now works, verified by pixel probe across ALL presets incl.
**5120×1440**: after each change Monitor 1's stream carries its OWN content (full
frame, ≠ Monitor 3). Shipping mode = **`.fullRebuild` (A)**, the DEFAULT.

- **A works, B does not.** The surgical single-monitor rebuild (B) is defeated by a
  ScreenCaptureKit bug (FB17797423): creating a virtual MID-SESSION corrupts SCK's
  display→stream map, so the rebuilt monitor's stream delivers ANOTHER live
  display's content, scaled to fit (Monitor 1 showed Monitor 3's portrait desktop
  letterboxed → the "portrait ghost mirroring Monitor 3"). Restarting all captures
  in-process did NOT clear it. Only recreating EVERY display from scratch (A =
  clean-attach order) resets SCK's routing.
- **Cost of A (accepted by user):** ~12–15 s; a ~1 s "Adjusting resolution…" cover,
  then the native SBS desktop/wallpaper + brief Monitor-3 mirror-hijack flashes
  during the gap. NOT coverable: the black cover is drawn by the render window,
  which the full teardown removes — keeping a surface up to cover the churn means
  not doing the teardown that fixes SCK. User understood and accepted the trade.
- Mode B kept selectable (menu-bar → Resolution Apply Mode) only for comparison,
  labelled BROKEN. `.reconnect` also available.

### Watch-items
- **Orientation / roll (portrait toggle)** still use the surgical `recreateOwnVirtual`
  (single-monitor) path — the SAME one that trips FB17797423 for resolution. Left
  as-is (4J-3d wear-tested portrait as working; don't change without evidence).
  If a live orientation change ever shows the wrong-monitor ghost, route it through
  the full rebuild too.
- Settings→Displays resolution-mode picker (SwiftUI Menu) did NOT switch the mode in
  the AR-hosted window (same class as the 4J-3c Picker bug); the **menu-bar**
  selector is the reliable control. The Settings menu is left in but is unreliable.

## Goal

Changing a monitor's resolution in Settings should apply WITHOUT the user
manually quitting/relaunching. 4J-3e landed on "persist + toast, apply on
reconnect" (safe but requires a replug/relaunch). This session re-tries two LIVE
approaches behind a setting so both can be worn back-to-back and compared.

Hard-won context (do NOT re-derive — see 4J3E_NOTES.md addendum + 4J3C_NOTES.md):
on 26.5 resizing a live virtual unavoidably churns the topology, and creating any
new virtual makes macOS briefly HIJACK the glasses' hardware mirror onto it (a
flat, head-locked flash). `reassertGlassesMirrorIfNeeded()` re-points
glasses→compositor on every reconfig event (kept). A fully guaranteed blackout is
NOT achievable. The glasses' un-mirrored native state is an EXTENDED DESKTOP
(wallpaper), not black. Trust `logPostRecreateState` over the eye (the prior
"portrait/min-res" report was the churn transient + confusion with the
legitimately-portrait, larger Monitor 3).

## What was implemented

A new setting **Settings → Displays → "Resolution changes" → Apply:** selects the
strategy (persisted in `UserDefaults` `resolutionApplyMode`, default = Live/B):

| Mode | Enum | Behavior |
|------|------|----------|
| Live (B) | `.liveSurgical` | Keep compositor + glasses mirror + render window ALIVE; raise the head-locked black "Adjusting resolution…" cover; rebuild ONLY the changed monitor via `recreateOwnVirtual`. Cover ends on that monitor's FIRST captured frame (not a timer). ~1–2 s, black almost throughout (bar sub-second hijack flashes). |
| Full rebuild (A) | `.fullRebuild` | Flash the cover ~1 s on the still-live mirror, THEN `rebuildMirrorArchitecture` = full `teardownMirrorArchitecture` + reattach so every virtual comes up at current dims. Rock-solid but ~12–15 s; glasses show the native extended desktop (wallpaper) during the gap. |
| On reconnect | `.reconnect` | 4J-3e final: persist + toast; next clean cold attach applies it. |

`setMonitorResolution` (AppDelegate) persists the new dims (drops the stale macOS
origin, 4J-2b rule) then branches on the mode. If the mirror path isn't live, or
the monitor is a mirror source (no own virtual), it only persists (applies at the
next attach / return-to-own) regardless of mode.

### Key pieces
- **(B) cover-end hook.** `ScreenCapture.onFirstFrame` (lock-guarded, fires once
  on the main queue at the first COMPLETE frame — the existing "routing OK" path).
  `startCapture(for:)` wires it when `coverEndMonitorIndex == index`; the callback
  clears the index and calls `Renderer.hideAdjustingResolution()`. If the frame
  never lands (e.g. SCK start fails), the cover auto-fades on the renderer's 5.5 s
  hold. Ends exactly when the correct content is on screen, not on a guessed timer.
- **(A) `rebuildMirrorArchitecture(reason:)` re-added** (removed in 4J-3e). Calls
  `teardownMirrorArchitecture` then `advanceTopologyGate(by: 0.8)` to kick the
  attach state machine (glasses stay online, so a reconfig event isn't guaranteed
  to re-enter attach). Each attach step re-arms the gate + recheck from there.
- Reused as-is: `recreateOwnVirtual`, `reassertGlassesMirrorIfNeeded` (per-reconfig
  hijack correction), `Renderer.showAdjustingResolution()/hideAdjustingResolution()`
  + the black-cover draw, `logPostRecreateState`.

### Files
New: this notes file. Modified: `AppDelegate.swift` (mode enum + pref +
`coverEndMonitorIndex`; `setMonitorResolution` rewrite + `applyResolutionLiveSurgical`
/ `applyResolutionFullRebuild` / `rebuildMirrorArchitecture`; `startCapture` hook;
`SettingsSnapshot`), `ScreenCapture.swift` (`onFirstFrame`), `SettingsModel.swift`
(published mode + setter), `SettingsView.swift` (Displays "Resolution changes"
menu). Not touched: `project.pbxproj`.

## Wear-test — exit criteria (to fill on-device)

Setup: eyeglasses menu → Settings → Displays → Resolution changes. Test each mode
back-to-back; watch `/tmp/XrealPOC2.log` for `POST-RECREATE(+…s)` verdicts (want
MIRROR-OK, WIN-OK, correct quad aspect/orientation, render loop alive).

| # | Criterion | B (liveSurgical) | A (fullRebuild) |
|---|-----------|------------------|-----------------|
| 1 | Change Monitor 1 across ALL presets incl. 5120×1440, several times → correct resolution, no wrong-panel view | **FAIL** (Mon 3 letterboxed ghost, FB17797423) | **PASS** (pixel-confirmed own content 1920×1080 / 2560×1440 / 5120×1440) |
| 2 | Same on a PORTRAIT monitor | not re-tested (uses surgical path — watch-item) | not separately re-tested |
| 3 | UX reads as intentional | cover reads fine but content wrong | **PASS** ("adjusting" then SBS/rebuild; user OK with it) |
| 4 | Other monitors + AR arrangement intact; capture returns live | — | **PASS** (Mon 2/3 route correctly; heartbeats resume) |
| 5 | Pixel probe at settled state | LETTERBOX (0,0,0 bars + Mon-3 centre) | full content, ≠ Mon 3 |
| 6 | User verdict + winning mode | rejected | **A WINS** — *"It worked now … I'm really happy with what we have now"* |

## Wear-test run 1 (2026-07-09, mode B) — Monitor 1 3840×1080 → 2560×1440

User report: "it put it in portrait mode and then switched the resolution to the
minimum one" → on Identify: **"identify display still shows display 1, but
display 1 is mirroring display 3 after I change the resolution."** So panel #1
(landscape quad) is showing **Monitor 3's content** (Monitor 3 is the legit
portrait 1440×2560), which read as portrait/tiny.

logPostRecreateState verdict (every measurable layer CORRECT — the 4J-3e trap):
- `renderer quads after recreate: #1 aspect=1.78(landscape) cfgPortrait=false cfg=2560×1440`
- `content virtual #1 created id=336 (2560x1440@60 HiDPI, 5120x2880 backing)` — landscape
- `POST-RECREATE(+4s) #1: glassesMirrors=332 compositor=332 (MIRROR-OK) vd#1=2560x1440 … (WIN-OK)`
- `[Monitor 1] SCK … targeting id=336`, `routing OK — first frame 5120x2880` (336's own size, landscape) → cover ended on that frame
- glasses `mirrors=332` (compositor) throughout, bar ONE 77 ms hijack onto the new
  virtual 336 (itself landscape), corrected by `reassertGlassesMirrorIfNeeded`
- **NO** guardian `un-mirror` events after the change (guardian would dissolve any
  content↔content CG mirror) → no CG mirror formed among our virtuals.

So the content-mirror hypothesis is DISPROVEN by the log, and a simple SCK
cross-delivery is ruled out too (335 is 2880×5120 portrait — a cross-deliver would
size-MISMATCH; the first frame was 336's 5120×2880). Yet the panel shows Monitor
3's content. Cause still unpinned → added a decisive diagnostic (below), need one
fresh repro.

**Diagnostics added this session (in `logPostRecreateState`):**
- `POST-RECREATE-TOPO(+Ns)`: every display's kind / id / bounds(origin+size) /
  `mirrors=`(0=standalone, else SLAVE!) / main — reveals a content↔content mirror,
  **overlapping desktop origins** (two displays sharing screen space → the same
  windows), or clean-but-wrong.
- quads line now logs `capTgt=<displayID>` per quad (`ScreenCapture.targetDisplayID`)
  — ties each renderer quad's texture to the DISPLAY it captures (is the wrong
  display wired to quad #1, or the right display showing wrong content?).

Leading remaining hypothesis: after releasing old Monitor 1 (id=333) and creating
336, **macOS overlaps 336's desktop origin with 335's** (or migrates 335's windows
onto 336) — the TOPO dump's bounds will confirm/deny.

## Wear-test runs 2–3 (2026-07-09, mode B) — decisive instrumentation

Runs 2 & 3 reproduced identically ("1 mirrors 3, portrait"). The `+9s` snapshot
(taken after the capture is live) is UNAMBIGUOUS that the rebuild is correct:

```
POST-RECREATE(+9s) #1: … MIRROR-OK vd#1=2560x1440
  quads=[#1 a=1.78L capTgt=346 tex=5120x2880 | #2 …344 tex=3840x2160 | #3 a=0.56P …345 tex=2880x5120]
POST-RECREATE-TOPO(+9s): … own#1:id=346 @(9600,0)2560x1440 mirrors=0 … own#3:id=345 @(-1440,0)1440x2560 mirrors=0
```

- Quad **#1** texture = **5120×2880 (landscape)**, captured from its OWN display
  346 — NOT Monitor 3's 2880×5120. So panel #1 holds its own landscape content.
- Topology fully clean: own#1 standalone landscape @(9600,0), own#3 standalone
  portrait @(-1440,0), no mirror, no overlapping desktop origins.

So the content-mirror AND wrong-texture hypotheses are BOTH disproven by the pixel
dimensions bound to the quad. The rebuild is functionally correct.

**Run-3 key observation (user):** on recenter, the green border flashed at the
**correct landscape shape** (Monitor 1's real geometry), and INSIDE it sat a
**portrait "ghost" showing Monitor 3**. Border and content share the same
curve+geometry in the shader, so a portrait panel inside a landscape border is NOT
a curve/border mismatch and NOT a stretched texture — it can only be a SEPARATE
portrait quad (Monitor 3) sitting at Monitor 1's AR location = an **AR-position
overlap**. Recenter moves the selected Monitor 1 to dead-ahead, i.e. onto the
already-central portrait Monitor 3. Added pos/curv/scale to the dump to confirm
whether quads #1 and #3 coincide in world space.

Working conclusion: the LIVE resolution change (B) works; the "portrait mirror"
is an AR placement/overlap perception (Monitor 3 is central + portrait), to be
confirmed by the next dump's `pos(x,y,z)` for #1 vs #3.

## ROOT CAUSE FOUND (2026-07-10) — SCK cross-delivery (FB17797423), pixel-proven

The size-based "routing OK" check was a red herring: SCK scales the WRONG source
display to fit our stream config, so the frame is ALWAYS config-sized and the check
passes even on cross-delivery. A pixel probe (`CONTENT-PROBE`, samples 5 columns of
the mid-row) settled it:

| When | Mon 1 target | L L2 C R2 R (RGB) | Verdict |
|------|-------------|-------------------|---------|
| Clean attach | id=382 own | (79,66,53)(85,66,50)**(180,206,228)**(35,21,10)(66,60,47) | full content — CORRECT |
| After live recreate | id=385 own | **(0,0,0)(0,0,0)(180,206,228)(0,0,0)(0,0,0)** | LETTERBOX — black bars + Mon 3's centre pixel |

Monitor 1's centre pixel after the change == Monitor 3's centre pixel
(180,206,228). So the live recreate makes **ScreenCaptureKit deliver Monitor 3's
portrait desktop into Monitor 1's stream, scaled/letterboxed into the landscape
frame** — the "portrait ghost in a shadow, inside the correct landscape border" the
user described. User verbatim confirming the transient→bug transition: *"it worked
for a few seconds, I saw adjusting resolution, then the terminal message [fallback
image] with the right resolution, then again mirroring screen 3"* (fallback = right
shape; then the bad SCK frame lands = Monitor 3). Clean attach is always correct —
only creating a virtual MID-SESSION corrupts SCK's display→stream map (FB17797423).

**Attempted fix that did NOT work (reverted):** stopping + rebuilding ALL content
captures together on a surgical recreate — SCK still cross-delivered (the corruption
is process-level, survives in-process capture restarts). **Actual fix:** mode A
(full teardown + reattach), see OUTCOME. The heavy `CONTENT-PROBE`/`-TOPO`/`tex`/`pos`
diagnostics were removed after diagnosis; a lightweight `POST-RECREATE` line +
menu-bar mode selector remain.

## User verbatim

Run 1: "it put it in portrait mode and then switched the resolution to the minimum
one"; on Identify: "identify display still shows display 1, but display 1 is
mirroring display 3 after I change the resolution."
Runs 2–4: "same as always, still mirrors monitor 3" (across curve=0, move, and the
Settings mode picker — which turned out not to switch the mode; a menu-bar selector
was added). Run 5: the fallback→Monitor-3 transition quote above.

---

# POC 4J-3g — recenter roll fix + gravity-level wall + FOV centering + progress border

Date: 2026-07-10. Same branch (`poc-4j3f-live-resolution`). Status: **WEAR-TEST PASS
(user-confirmed 2026-07-10: "It works now").** Four linked head-tracking/recenter
fixes in `Renderer.swift`:

1. **Gravity-level wall (roll fix).** Recenter after a left/right yaw tilted the
   whole wall like a diamond. Cause: the reference removed only heading via a Euler
   `yawOnly` extraction, which couples with pitch and left a residual ROLL in the
   render frame; the view applied the head's full rotation, tilting the world. Fix:
   new `rollFree(_:)` reconstructs the orientation from (forward, world-up) — same
   look direction, zero roll — applied to `renderRot`. The wall is now genuinely
   gravity-level regardless of yaw; pitch (look up/down) is preserved (forward
   unchanged).
2. **Progress border.** The anchor monitor's selection border is held SOLID while a
   (re)calibration is in flight (`pendingRecenter || referenceQuaternion == nil`) and
   fades out once the reference locks — a visual reference while holding still.
3. **Immediate recenter snap.** On ⌘⌥R the wall now moves to the new point of view on
   the NEXT frame (`immediateRecenter`), then the still-gate REFINES to a stable
   reference — instead of leaving the monitors at the old spot until calibration
   finishes.
4. **FOV centering + initial run == recenter.** The selected (main) monitor's centre
   is placed on the line of sight (FOV centre) via `centerSelectedMonitorInFOV`, a
   rigid group shift (relative layout + depth preserved) using the same roll-free
   frame as the view. The INITIAL calibration now KICKS the exact recenter flow
   (immediate + refine) on first-capture completion, so it centres identically to
   ⌘⌥R and — running after the saved arrangement is applied at attach — isn't
   overwritten. (Earlier one-shot attempts: gaze-centre "slightly off"; world-(0,0)
   "way off" — both wrong; reusing the recenter flow is what worked.)

Watch-item (carried): live orientation/roll still use the surgical `recreateOwnVirtual`
(FB17797423 risk); resolution ships via mode A.

## Merge

Propose folding the whole `poc-4j3d-roll-portrait` lineage (4J-3d roll+portrait,
4J-3e curve, 4J-3e resolution-on-reconnect, 4J-3f live resolution via mode A, and
4J-3g recenter/centering) to `main`. Never commit autonomously.
