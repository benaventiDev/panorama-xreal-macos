# AV-1 — "Tracking dies silently or crashes" (audit C1, C2, C3, H1) — Notes

Status: **done 2026-07-06 — exit criterion PASSED.** All three probes end
graceful; one audit finding was already fixed, one didn't reproduce, one
was fixed by inspection sanction — and the unplug probe surfaced a real
crash with a *different* root cause than the audit predicted, now fixed
and re-verified by wear test.

## Setup

- Mac Studio M2 Max, macOS 26.3.x; Xreal Air 2 Pro
- Swift repo base `046ef15`; Rust dylib as committed in `8d9556a` (no
  Rust changes this session)
- User-participating wear test; log evidence from `/tmp/XrealPOC2.log`

## C1 — IMU never wired when glasses already in SBS at launch

**Already fixed before this session** (in `046ef15`, alongside FIX-1):
`AppDelegate.swift` holds a `currentGameViewController` computed property
that searches all windows for the GameViewController instead of guessing
`NSApp.windows.first`, and both wiring sites use it. Its comment records
the bug was reproduced 2026-07-01.

**Probe (PASSED):** cold launch with SBS already engaged — capture won
the race (borderless window up at t=0.29 s, IMU init done at t=1.72 s,
the exact audit scenario) and the log shows `wired into renderer`, not
the "no renderer view yet" branch. Wear test: floating monitor
world-locked under head motion. Closed: **fixed in a prior session,
confirmed working.**

## C2 — IMU thread dies on 250 ms PacketTimeout (fold)

**Code landmine confirmed present** (`runner.rs`: any `read_event` error,
including `PacketTimeout`, breaks the reader loop; FFI then returns rc=0
with a frozen quaternion forever).

**Probe (NOT reproduced, twice):** glasses folded flat on the desk with
cable connected — once for ~5–15 min, once for ~1 min. The glasses'
display blanks while folded, but no teardown/reconfig event fired, the
reader thread survived, and after unfolding the monitor was still
world-locked with correct tracking. Conclusion: **folding an Air 2 Pro
does not interrupt the IMU HID stream**, so the audit's documented
trigger for `PacketTimeout` doesn't occur in reality.

Closed as **not reproduced** per AV rule 4 (no fix without
reproduction). Caveat recorded: the code path is real — a genuine
transient read error would still silently kill tracking with rc=0.
If a silent freeze is ever observed in the wild, this is the prime
suspect and the audit's fix (continue on `PacketTimeout` with a
consecutive-timeout cap) plus H1's staleness signal is the remedy.

## C3 — crash on unplug

Two distinct items under this heading:

**(a) The audit's `fatalError` landmine — fixed by inspection sanction.**
`XrealIMU.swift` crashed on any FFI code other than 0/−4 on the 60 Hz
poll path. Both `fatalError` calls replaced with return-nil + a
per-code-deduped `pocLog` line. (Never actually observed firing — after
the reader thread dies the getter keeps returning rc=0, so the audit's
"crash window on unplug" required a −1/−3 race that didn't occur in any
probe.)

**(b) Probe found a REAL unplug crash with a different root cause.**
Sequence: unplug mid-session → wait ~2 min → replug → app crashed with
`EXC_BREAKPOINT` on a global-queue worker thread. Stack (from lldb):

```
__CFCheckCFInfoPACSignature ← CFRunLoopAddSource
← IOHIDDeviceScheduleWithRunLoop ← __IOHIDManagerDeviceAdded
← IOHIDManagerSetDeviceMatchingMultiple ← hid_enumerate (hidapi)
← ar_drivers::any_glasses ← xreal_init
← XrealIMU.init (DispatchQueue.global worker, "attempt #11")
```

**Mechanism:** hidapi's macOS backend schedules its `IOHIDManager` on
the run loop of the thread that first initializes it and keeps that
reference for the process lifetime. IMU init ran on
`DispatchQueue.global()`, whose worker threads are recycled when idle.
During the ~2 min unplugged wait the original worker thread (and its
CFRunLoop) was destroyed; on replug the glasses finally *matched*, the
manager tried to schedule the new device on the freed run loop, and the
PAC pointer-signature check trapped. This is why the audit couldn't see
it (it's not in our code), why FIX-1's rapid replug cycles never hit it
(worker thread still warm), and it plausibly explains FIX-1's earlier
"xreal_init HID open wedged" observation as the same rot presenting as
a hang.

**Fix:** `FFIWorkThread` in `AppDelegate.swift` — a single immortal
`Thread` with a live run loop, named `xreal-ffi`; every `xreal_init`
call now runs there, so the run loop hidapi captures can never dangle.

**Verification (PASSED):** replug after ~40 s idle → clean re-init and
re-capture; replug during active head motion → clean; fold/unfold →
tracking intact. Zero crashes. (Idle was shorter than the original
2 min repro; accepted because the fix removes the failure precondition
by construction — the ffi thread never dies.)

## H1 — staleness/health signal in the FFI

**Deferred, with reasoning.** Every real scenario the user can
physically produce ends gracefully without Swift needing to detect a
stale stream: folding doesn't stall the stream (C2), unplug is detected
at the display level (reconfig → teardown) long before stream staleness
would matter, and replug re-inits from scratch. The signal currently
has no consumer. Revisit when (a) a silent freeze is ever observed
(C2's documented landmine is the likely cause), or (b) prediction work
needs sample-age for correctness (audit M2 pairs with that).

## Side observation (recorded, not fixed — FIX-1/product territory)

In the crash session's guardian pass, `findGlassesCGDisplay()`'s
resolution fallback misidentified the *Samsung* as the glasses
(`glassesID=4`) while the Samsung was a mirror slave (slaves are absent
from `NSScreen.screens`, which is the fallback's "not in arrangement"
test). Harmless that pass — the guardian only un-mirrors on such a pass
and the vendor/model fingerprint guard protected the mode restore — but
capture targeting uses the same helper; worth hardening with the
fingerprint (13895/12597) when FIX-1 code is next touched.

## Exit criterion verdict

**PASSED.** Tracking works at SBS-cold-launch (C1), survives fold
(C2 — stream never stops), and unplug/replug no longer crashes (C3
fixed + verified). Swift cannot yet detect a dead IMU stream; H1 is
explicitly deferred with the reasoning above.

## Code changed this session (Swift repo)

- `XrealIMU.swift` — fatalError → nil + deduped log (C3a)
- `AppDelegate.swift` — `FFIWorkThread`, `xreal_init` pinned to it (C3b)
- `.gitignore` — added `default.profraw`
- No Rust changes (C2 not reproduced; dylib untouched)
