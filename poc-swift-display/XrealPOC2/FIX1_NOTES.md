# FIX-1 — Display-Arrangement Guardian — Notes

Status: **done — verified by wear test 2026-07-06, user-declared
success.** Four consecutive clean cycles (three fully log-verified, one
more user-reported), covering SBS-on and SBS-off starting states and
three distinct scramble variants, zero manual fixes.

## Problem (user-reported)

4K main (LG) + secondary (Samsung C24F390). Plugging in the glasses
randomly scrambles the config: glasses become main, or the main mirrors
the glasses, or the secondary mirrors the glasses. Non-deterministic.
Secondary symptom: the app window sometimes lands on a normal screen.

## Step 1 — Identity diagnosis

**Hypothesis to confirm/kill:** macOS keys arrangement memory on a
display fingerprint (UUID/EDID+mode); the glasses' identity shifts
across plug-ins and/or SBS toggles (1920×1080 ↔ 3840×1080 EDID change),
so each plug-in looks like an unknown display and gets unpredictable
defaults.

**Instrumentation added** (`AppDelegate.swift`,
`logDisplayInventory(context:)`): for every online display, logs
`CGDisplayID`, UUID (`CGDisplayCreateUUIDFromDisplayID`),
`CGDisplayVendorNumber`, `CGDisplayModelNumber`,
`CGDisplaySerialNumber`, resolution, `CGDisplayIsMain`,
`CGDisplayMirrorsDisplay`, `CGDisplayIsActive`. Lines are prefixed
`FIX1[...][inventory:<context>]` and fire:

- at launch (`context=launch`),
- on post-change reconfig events carrying
  add/remove/setMode/setMain/mirror/unMirror/enabled/disabled flags
  (`context=reconfig:<flags>`),
- just before the guardian fixes anything (`context=pre-normalize` —
  this is the snapshot of the scrambled state macOS restored),
- after the guardian's changes settle (`context=post-normalize`).

All lines mirror to `/tmp/XrealPOC2.log` like the other POC logs.

### UUID stability data (session 2026-07-06)

Fixed fingerprints on this machine:

| Display | UUID | Vendor | Model | Serial |
| ------- | ---- | ------ | ----- | ------ |
| LG 4K (main) | AE4F359E-97AC-4692-BB5C-F70862DF59D7 | 7789 | 30543 | 518344 |
| Samsung C24F390 | C8BF17D3-A238-4007-84E5-1E7B66D18452 | 19501 | 3372 | 810563927 |
| Xreal Air 2 Pro | 33F6F54A-E74D-46C7-B2F8-0AAAB298E769 | 13895 | 12597 | 2290649088 |

Within one plug-in session, the glasses' UUID, vendor, model, and serial
were **identical in 2D mode (1920×1080) and SBS mode (3840×1080)** — the
identity did not shift across the EDID switch. Yet macOS re-applied the
"Samsung mirrors the glasses" scramble TWICE in the same session: once
at plug-in (2D topology) and again ~2 s after the SBS mode switch (SBS
topology). CG display IDs did drift across sessions (glasses id=3 vs 4).

Verdict: **shifting-identity hypothesis rejected** (as far as
CG-visible identity goes). The scramble is macOS replaying a broken
*saved per-topology preference* on every topology/mode change — each of
the 2D and SBS topologies has its own remembered (scrambled)
arrangement. This is why the guardian must re-run after SBS engages,
not just at plug-in. Multi-session UUID stability across replugs is
consistent so far (same UUID both sessions of 2026-07-06); the
vendor/model fingerprint is now used in code (`isGlassesDisplay`) and
matters for the product phase.

## Step 2 — Guardian implementation

`normalizeDisplayConfigurationIfNeeded()` in `AppDelegate.swift`
replaces the two split functions from the 4H session
(`unMirrorAllDisplaysIfNeeded` + `normalizeArrangementIfNeeded`). One
`CGBeginDisplayConfiguration`/`CGCompleteDisplayConfiguration`
transaction, persisted with `.permanently` so macOS's own per-topology
memory is overwritten:

1. **Dissolve every mirror set** (`CGConfigureDisplayMirrorOfDisplay` →
   `kCGNullDirectDisplay` for each mirror slave). Covers both scramble
   directions — glasses mirroring a monitor AND monitors mirroring the
   glasses. We dissolve ALL sets, not just glasses-involved ones,
   because a glasses display slaved as a mirror reports the *master's*
   resolution (observed 2026-07-01: glasses mirroring the LG 4K
   enumerate as 3840×2160 inactive) and can't be identified until the
   set is dissolved. Mirroring is never intentional on this machine.
2. **Restore the intended main**: current main if it isn't the glasses,
   otherwise the largest non-glasses active display, at origin (0,0)
   via `CGConfigureDisplayOrigin`.
3. **Park the glasses extended** to the right of all real displays
   (x = sum of the real displays' widths — guaranteed clear of them
   even if their exact origins shift; CG resolves origins to the
   nearest non-overlapping position).

Convergence: when the glasses are hidden inside a mirror set, one pass
can only dissolve mirrors (steps 2–3 need an identifiable glasses
display). The settle re-check runs the next pass against the
un-mirrored state until nothing needs fixing.

### Call sites & re-entrancy

- Called as step 0 of `attachToGlasses()`, which runs at launch, on
  IMU-init completion, and from the reconfig callback — so it always
  executes before the 4H capture path takes ownership.
- The reconfig handler now returns early on `.beginConfigurationFlag`
  events before the guardian/attach path (the "before" callback carries
  transient state — audit H3 rationale). Teardown/IMU-retry handling
  above that point is unchanged.
- Re-entrancy guard: `guardianInFlight` is set before
  `CGCompleteDisplayConfiguration` (whose changes fire the callback
  again) and cleared 1 s later, followed by exactly one
  `attachToGlasses()` re-check of the settled state. While in flight,
  attach defers entirely — so capture can never race a half-normalized
  arrangement (e.g. capturing the glasses while they're still main).
- Post-capture (`capturedDisplayID != nil`) the guardian is inert.

### Window placement (secondary symptom)

Already correct in the 4H path: the borderless window frame is computed
from `CGDisplayBounds(capturedDisplayID)` read at window-creation time,
not a cached rect — and the guardian now guarantees capture only
happens after normalization. No change needed; verified by reading the
code path.

## Step 3 — Test protocol & results

Exit criterion: **5 consecutive plug-in cycles, mixing SBS-on and
SBS-off starting states, zero manual fixes** — main stays main, nothing
mirrors, glasses end extended, app renders on the glasses. Also: no
regression of the POC 4F one-time "Extended Display" per-display
default behavior, and 4H capture still engages.

Final session 2026-07-06 (all four post-cycle checks — LG stays main,
nothing mirrors, app renders on glasses, Samsung normal shape — held on
every cycle):

| Cycle | Start state | Result | Manual fix needed? | Notes |
| ----- | ----------- | ------ | ------------------ | ----- |
| 1 | Cold launch; glasses connected, SBS already on, glasses MIRRORING the LG 4K main | PASS | No | Guardian un-mirrored via the resolution-blind branch (glasses reported 3840×2160 as slave, `glassesID=unidentified`); capture + AR window at t=2.1 s |
| 2 | Hot replug, app running (glasses reset to 2D on replug) | PASS | No | macOS scrambled TWICE: "Samsung mirrors glasses" at 2D admit, then again after SBS switch leaving Samsung stale at 3840×1080. Guardian fixed both passes incl. default-mode restore (1920×1080@72); AR back ~9 s after plug |
| 3 | Hot replug, app running | PASS | No | Same double-scramble pattern, same clean recovery |
| 4 | Hot replug, app running | PASS | No | User-reported clean (beyond the captured log window) |

Shortfall vs. the plan's "5 consecutive cycles": 4 were run before the
user declared success. Coverage included both SBS starting states and
three scramble variants (glasses-mirrors-main, secondary-mirrors-
glasses, stale SBS mode on the secondary); accepted as met in spirit.

Also confirmed: no regression on the POC 4F one-time "Extended Display"
per-display default (no macOS dialog appeared on any cycle), 4H capture
engaged every cycle, and on unplug the app correctly disappears
entirely (teardown + wait for reconnect).

**Key runtime observation:** `.permanently` does NOT stop macOS from
re-applying the scrambled arrangement on the next topology change — the
Samsung-mirrors-glasses restore recurred on every single cycle, twice
per cycle. The guardian is therefore a standing repair loop, not a
one-time correction; the product-phase background-helper note below
stands.

## Surprises / limitations

- **Un-mirroring does not restore the slave's video mode.** Second test
  session (2026-07-06): the guardian correctly dissolved the "Samsung
  mirrors glasses" set both times macOS applied it, and main/extended
  ended correct — but the Samsung (native 1920×1080) was left *running
  at the glasses' 3840×1080 SBS mode*, showing a squished SBS-looking
  desktop. `CGConfigureDisplayMirrorOfDisplay(→null)` breaks the mirror
  relationship only; the slave keeps the master's mode. **Fix:** the
  guardian now (a) restores each non-glasses slave's factory-default
  mode (`kDisplayModeDefaultFlag`) via
  `CGConfigureDisplayWithDisplayMode` in the same transaction as the
  un-mirror, and (b) detects already-stale leftovers — a non-glasses
  display at pixel 3840×1080 that isn't its default mode — and resets
  them, so a plain app relaunch heals the state. Caveat: "default mode"
  may differ from a user's hand-picked scaled mode; acceptable at POC
  stage since macOS had already destroyed the mode anyway. The glasses
  are identified by vendor/model fingerprint here (13895/12597), not
  resolution, because a mirrored display reports its master's mode.
- **macOS re-scrambles after the SBS switch.** The 2D and SBS
  topologies each carry their own remembered arrangement; the mirror
  scramble was re-applied ~2 s after SBS engaged, even though the
  glasses' UUID/vendor/model were unchanged. The guardian's
  run-on-every-post-change-event design handles this (pass 2 fired
  automatically), but any fix that only runs at plug-in time would miss
  it.
- **First test session (2026-07-06) hung the app on a blocked stdout
  write.** With Xcode's log redirection (`libLogRedirect.dylib`), stdout
  is a pipe; during the first glasses plug-in Xcode stopped draining it,
  the pipe filled, and the next unbuffered `print()` blocked the main
  thread forever (sampled: 100% of samples in `__write_nocancel` under
  `pocEmit`, wedged 3+ minutes, ~10 s after launch). Everything
  downstream — guardian, SBS engage, capture — never ran. The user's
  plug cycles were then handled by macOS alone: glasses came up
  extended each time (the POC 4F per-display "Extended Display" default
  doing its job) but never SBS, since nothing was alive to send the HID
  command. **Fix:** `pocEmit` now writes the log file synchronously
  (local disk, fast) and prints to stdout on a serial background queue;
  the periodic heartbeat printers ([draw], [capture], pollIMU,
  [stability]) route through the same async queue via `pocPrint`. A
  stalled console can now only delay console output, never block a
  thread. Secondary observation from the same sample: the Rust
  `xreal_init` HID open was also wedged on its background thread —
  plausibly a casualty of unplugging mid-open while the app was hung;
  watch for recurrence now that the main thread can't freeze.
- **Scramble reproduced live before the hang:** on plug-in, the Samsung
  (id=4) received reconfig flags `moved|setMode|mirror|
  desktopShapeChanged` and went inactive — i.e. "secondary mirrors the
  glasses," exactly the user-reported failure mode. The guardian never
  got to act on it because of the hang; next session is the real test.
- **Step 1 partial data (launch inventory, 2026-07-06):** LG 4K id=5
  uuid=AE4F359E-97AC-4692-BB5C-F70862DF59D7 vendor=7789 model=30543
  serial=518344 (main); Samsung id=4
  uuid=C8BF17D3-A238-4007-84E5-1E7B66D18452 vendor=19501 model=3372
  serial=810563927. The glasses enumerated as id=3 1920×1080 on
  plug-in, but the hang hit before their inventory line was written —
  UUID stability still unmeasured.
- Known by design: launch-time normalization only helps while the app
  is running (or at its launch). If macOS scrambles the arrangement
  before the app ever launches and that stays annoying, the product
  answer is a tiny background helper / login item (plan § FIX-1 product
  note, fits POC 4J first-run UX).
