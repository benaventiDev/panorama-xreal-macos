# POC 4I — Probe Notes: Virtual Displays & Mirror-Hiding on THIS Machine

Date: 2026-07-07. Machine: Mac Studio M2 Max, **macOS 26.5 (25F71)** — note:
newer than the 26.3.x the research notes assumed. Probe code:
`poc4i-probes/` (throwaway Swift CLI `probes.swift` +
`CGVirtualDisplayPrivate.h`, built with `swiftc -import-objc-header`,
ad-hoc signed, unsandboxed). Main app quit during all probes.

Status: **ALL 10 PROBES COMPLETE.** Probes 1–3, 8–10 ran in the first
sitting (glasses absent); probes 4–7 ran in the second sitting with the
glasses connected, including the probe 7 wear-test (user participating).
Architecture recommendation at the end.

## Session setup observations (before any probe)

- The LG main display had silently reverted to **50 Hz** again ("UI Looks
  like: 3840x2160 @ 50.00Hz" in system_profiler). Restored to 60 Hz via
  `CGConfigureDisplayWithDisplayMode` + `kCGConfigurePermanently`
  (`probes fixlg`, all CGError(0), verified rr=60.0 after). This is the
  same silent-50 that caused the AV-6 glass judder — it does NOT stay
  fixed permanently. Consider a launch-time check in the app (PACE-1
  companion).
- Baseline displays: LG id=5 (main, 3840x2160), Samsung C24F390 id=4
  (1920x1080@72, origin (3840,576)). Glasses absent.

## Probe 1 — 5120x1440 HiDPI virtual display — VERIFIED

- Descriptor `maxPixels=10240x2880`, `hiDPI=1`, mode `5120x1440@60`,
  P3-fallback primaries, dispatch queue = main.
- Raw: `applySettings=true displayID=9`; CGDisplayCopyDisplayMode:
  `logical=5120x1440 pixels=10240x2880 rr=60.0`; NSScreen
  `scale=2.0`. Mode list includes both `5120x1440 px=10240x2880` (2x,
  active) and `5120x1440 px=5120x1440` (1x), plus native `10240x2880`.
- **The 10240-px backing store is NOT capped on M2 Max.** The A.4 worry
  (7680 wire budget) does not apply to composited virtual displays.

## Probe 2 — resolution ceiling — VERIFIED (no ceiling found in range)

All created as HiDPI (mode = points, maxPixels = 2x), all
`applySettings=true`, all came up at NSScreen `scale=2.0`:

| Logical mode | Backing store | Result |
|---|---|---|
| 3840x2160 | 7680x4320 | OK, scale=2.0 |
| 5120x1440 | 10240x2880 | OK, scale=2.0 (probe 1) |
| 5760x1620 | 11520x3240 | OK, scale=2.0 |
| 7680x2160 | 15360x4320 | OK, scale=2.0 |
| 7680x4320 | 15360x8640 (132 MP) | OK, scale=2.0 |

Practical cap not reached; anything we plausibly want (incl. multiple
5120x1440 HiDPI monitors) fits. (Sustained-rendering perf at these sizes
not measured — that's 4I implementation territory.)

## Probe 3 — ScreenCaptureKit capture — VERIFIED; FB17797423 NOT reproduced

- Virtual display present in `SCShareableContent.displays` (reported at
  logical size: `19(5120x1440)`).
- `SCStream` with `showsCursor=true` delivered frames with buffer
  `(5120, 1440)` — matches requested cfg (logical size; native-pixel
  capture would need cfg.width*2, same as AV-4's Retina question).
  Low frame count (1–3 in 2 s) is change-driven delivery on a static
  display, not a throttle.
- **Mis-routing bug test (faithful trigger):** stream A live while a 2nd
  virtual display was disconnected (verified gone: `B gone? true`) and a
  3rd created; a NEW stream on A still delivered A's content/size
  (`buffer=(5120, 1440)`, not 1920x1080). **FB17797423 did not reproduce
  on macOS 26.5 with virtual displays created/destroyed by our own
  process.** Keep-to-one-virtual-display remains cheap insurance but is
  no longer load-bearing on this build.
- TCC note: no Screen Recording prompt appeared (inherited from the host
  session context). The real app already has its own grant.
- colorsyncd briefly at 9.4% CPU right after the two-display test, back
  to 0.0% minutes later. The #5357 hang did not occur.

## Probe 8 — refresh-rate control — VERIFIED

Modes 60/90/120 on a 3840x1080 LoDPI virtual display: all three accepted
and enumerable (`gui=true` each), and the system auto-selected
**120 Hz** as the current mode. Refresh control works; if we mirror the
glasses (60 Hz panel) the virtual should be pinned to 60 to match.

## Probe 9 — identity persistence across relaunch — VERIFIED

Fixed identity vendor=0x7E57 product=0x1D51 serial=0x00C1, 2560x1440:
- phase1: default placement origin=(-2560,0); moved to (1234,-1440) via
  `CGConfigureDisplayOrigin` + `.permanently` (CGError(0)); process exit.
- phase2 (new process, same identity): came back at **origin=(1234,-1440)**.
- macOS remembers virtual-display arrangement keyed to
  vendor/product/serial, exactly as force-hidpi claimed. Use fixed
  non-zero IDs in the product.

## Probe 10 — termination cleanliness — VERIFIED (with a sharp edge)

- **Sharp edge:** dropping the array reference alone did NOT remove the
  display — a lingering local strong ref (and autorelease) kept it alive
  for the whole process life in early runs.
- With correct scoping (`autoreleasepool` + no live refs):
  `t+1s after release: online contains 18? false` — gone in ≤1 s,
  active list restored to [5, 4], no ghosts.
- Process exit also cleans up fully (verified repeatedly between probes).
- `terminationHandler` never fired for self-release (it's for
  system-initiated teardown). Product code must treat the CGVirtualDisplay
  reference as the display's lifetime and scope it deliberately.

## UNPLANNED FINDING — Samsung mirror-hijack on every creation (4J-critical)

On EVERY virtual-display creation, WindowServer immediately pulled the
Samsung C24F390 into a mirror set AS A MIRROR OF THE NEW VIRTUAL DISPLAY
(`id=4 ... inMirrorSet=1 mirrorsDisplay=<virtualID> active=0`), dropping
it from NSScreen/active list and even dragging its bounds to the
virtual's origin. Confirmed with three different identities including a
never-before-seen one (vendor=0xAB12) → it is a **systematic scrambled
default on this machine** (same disease FIX-1 treats for glasses
plug-in), not identity-keyed.

- Recovery: automatic and complete when the virtual display goes away.
- **Cure verified:** while the virtual display exists, remove the mirror
  (`CGConfigureDisplayMirrorOfDisplay(cfg, samsung, kCGNullDirectDisplay)`
  + restore origin + `.permanently`) → recreating the same-identity
  virtual display NO LONGER hijacks the Samsung (verified in a fresh
  process). One permanent normalization per identity sticks.
- **4I/4J rule:** after creating the app's virtual display(s), run a
  FIX-1-style normalization pass (kill any mirror onto the virtual,
  restore origins, persist permanently). First launch fixes it forever
  for that identity.

## Probe 4 — sequencing vs CGDisplayCapture — VERIFIED (nuanced)

Glasses connected (id=3, vendor 13895 / model 12597).

- **(a) Capture held by OUR OWN process:** `CGDisplayCapture(glasses)` →
  0; then `CGBeginDisplayConfiguration` / `CGConfigureDisplayOrigin` /
  `CGCompleteDisplayConfiguration` ALL returned **CGError(0)** — no 1004.
  **The config lock is against OTHER processes only** (matches AV-6's
  observation: System Settings failed with 1004, we didn't).
- **BUT virtual-display creation under held capture fails SILENTLY:**
  `applySettings=true`, `displayID=30` allocated — and the display **never
  came online** (`online contains it? false`). No error surfaced anywhere.
  Worse: that process's virtual-display machinery stayed wedged — a later
  create in the same process returned `CGVirtualDisplay init = nil` and
  `CGDisplayCapture` → **CGError(1001)**, even after `CGDisplayRelease`.
- **(b) Config first, capture second (fresh process):** virtual display
  created and online; `CGDisplayCapture` → 0; **the virtual display stays
  online while capture is held.**
- **Product rule confirmed & sharpened:** ALL virtual-display creation
  and mirror config must happen strictly BEFORE any capture, in a process
  that has never attempted create-under-capture.

## Probe 5 — mirror the glasses onto a virtual display — VERIFIED

Two runs (800x600 accidental, then matched 1920x1080), plus an
accidental scramble-induced "glasses hardware-mirror the LG" episode —
all three consistent. Checks made from SEPARATE processes (4H lesson):

| Enumeration | Glasses visible while mirror-slave? |
|---|---|
| `CGGetOnlineDisplayList` | yes — but `active=0`, `mirrorsDisplay=<source>` |
| `CGGetActiveDisplayList` | **NO — gone** |
| `NSScreen.screens` | **NO — gone** |
| `SCShareableContent.displays` | **NO — gone** |
| system_profiler | listed, marked "Mirror Status: Hardware Mirror" |
| Separate arrangement rect | **NO — bounds collapse onto the source's rect** |

- `CGConfigureDisplayMirrorOfDisplay(glasses ← virtual)` +
  `.forSession`: all CGError(0). system_profiler confirms **Hardware
  Mirror** (DCP-level, not WindowServer software mirror).
- macOS happily hardware-mirrors ACROSS RESOLUTIONS (glasses panel
  scaled an 800x600 and a 3840x2160 source when asked) — the virtual
  should still match the glasses' native mode to control scaling.

## Probe 6 — cursor under mirror — VERIFIED

With the mirror active there is **no independent glasses rectangle**:
the glasses' CGDisplayBounds equal the virtual's bounds, so a cursor
warp aimed at "the glasses" lands on the shared mirror-set rect (reported
inside both IDs at identical coordinates). The cursor cannot occupy the
glasses as a distinct display. (The mirror-source virtual IS a normal
arrangement member, so the cursor can wander onto THAT — see trade-offs.)

## Probe 7 — end-to-end latency wear-test — PASSED (user-judged)

Setup: temporary env-var-gated mirror path in the app (`POC4I_MIRROR=1`
→ skip FIX-1 guardian + skip capture; create 3840x1080@60 virtual;
glasses hardware-mirror it; render window on the virtual). Engaged in
~2.0 s from launch (`4I-mirror ... mirror path LIVE`). 60 fps callback
cadence mean 16.78 ms, p99 21.48 ms.

- **A (direct: capture + CAMetalLayer on glasses):** baseline, normal.
- **B (mirror: WindowServer composite → DCP hardware mirror):** user did
  quick head turns; world-lock held. Verbatim: *"I quickly turned my
  head and the lens worked monitor stay on same place and the difference
  from step A to B I think is small if even there is but I would keep B."*
- **Grade: imperceptible(-to-marginal). Mirror path passes the
  make-or-break test — and the user prefers it.**
- Telemetry note: `drawable.addPresentedHandler` produces **no presented
  samples on a virtual display** (`AV6[timing] presented: no samples,
  skipped=299`); only CPU callback cadence is measurable in mirror mode.
  Glass-side presentation timing telemetry is lost under the mirror path.

## Extra findings from the glasses session (all hit us for real)

1. **The scrambled-arrangement replay is aggressive on 26.5:** it fired
   on glasses plug-in (Samsung mirrored the glasses), after a mirror
   teardown mid-session (glasses re-mirrored the LG), and again right
   after the probe-7 app quit (glasses mirrored the LG again). Any
   topology change can trigger a replay. The FIX-1 guardian (or its probe
   equivalent) must run after EVERY topology change, including our own
   teardowns — matches FIX1_NOTES' "standing repair loop" conclusion.
2. **Mirror-break wedges the slave's mode (26.5 flavor):** after breaking
   a mirror without restoring the slave's mode in the same transaction,
   the glasses were stuck at 800x600 and **mode-sets returned CGError(0)
   as silent no-ops** (both `CGDisplaySetDisplayMode` and transactional).
   **Recovery recipe: transactionally set a DIFFERENT mode (e.g. @90),
   then the target mode (@120) — the two-step kick unsticks it.** FIX-1's
   same-transaction mode restore avoids this entirely; my probe teardowns
   now do the same.
3. **CG mode queries lie after mirror transactions:** `CGDisplayCopy-
   DisplayMode`/bounds intermittently report stale values (Samsung read
   800x600 px=1600x1200 while system_profiler said 1920x1080@72).
   Identify displays by vendor/model fingerprint, never by
   resolution — reinforces the AV-1 hardening note for
   `findGlassesCGDisplay()`. Ground truth: system_profiler.

## Architecture verdicts — FINAL

- **(A) Virtual displays: VIABLE on this machine, better than hoped.**
  Private API fully live on macOS 26.5 / M2 Max; HiDPI honored to at
  least 7680x4320@2x (132 MP backing); 60/90/120 Hz modes accepted; SCK
  captures them; arrangement persists by identity; teardown clean. The
  known SCK multi-virtual bug did not reproduce.
- **(B) Mirror-hiding: VIABLE and PREFERRED.** Enumeration collapse is
  real (active list, NSScreen, SCK, cursor space — all clear); latency
  is user-graded imperceptible; and it eliminates CGDisplayCapture,
  which also dissolves the 1004 config-lock problem and the
  create-under-capture silent-failure trap (probe 4).

## RECOMMENDATION for POC 4I implementation

**Adopt the mirror path; drop CGDisplayCapture.** The deciding evidence:
probe 7's wear-test grade (user: difference "small if even there is…I
would keep B") on top of probe 5's clean enumeration collapse. The
fallback (parked-but-visible + FIX-1) is no longer needed.

Design consequences to carry into 4I/4J:
1. All display topology work (create virtuals, configure mirror) happens
   at attach time, before anything else; capture is gone entirely.
2. The mirror-source virtual display is VISIBLE in System Settings and
   the arrangement (user saw "an extra monitor POC4I Mirror Source") and
   the cursor can enter it. Product needs: give it a product name, park
   it at a far corner, and add cursor confinement for its rect (research
   B.3 fallback) if cursor wandering annoys. Hiding the GLASSES is done;
   the compositor surface display is the new (much smaller) exposure.
3. Run FIX-1-style normalization after EVERY topology change we cause
   (creation, teardown, quit) — the 26.5 scramble replay fires on all of
   them. Un-hijack any monitor that starts mirroring our virtual
   (observed: Samsung does, systematically).
4. Keep exactly ONE virtual display until FB17797423 is re-tested on
   whatever macOS ships to users (did not reproduce on 26.5, but one
   display is also all we need for the compositor surface).
5. Glass-side presentation timing (`addPresentedHandler`) does not work
   on virtual displays — AV-6-style telemetry needs a different source
   in the mirror architecture (or accept CPU cadence).
6. PACE-1 note: in mirror mode the render window lives on the virtual
   display; MTKView still paces to the MAIN display. LG-at-60 remains
   load-bearing until the pacing fix.

## Probe-code status

`poc4i-probes/` (throwaway, uncommitted): `probes.swift` CLI with
subcommands list / fixlg / create / sck / sckenum / identity / teardown /
captureseq / mirror / unmirror / unmirror-glasses / samsungmode /
glassesmode. The app carries a TEMPORARY `POC4I_MIRROR=1` mirror path
(AppDelegate.swift, ShaderTypes.h import, CGVirtualDisplayPrivate.h) —
probe-7 scaffolding, also the seed of the real 4I implementation.
