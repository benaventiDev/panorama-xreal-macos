# POC 4H — Exclusive Display Ownership (CGDisplayCapture) — Closure Notes

Status: **closed 2026-07-06 — implementation works as an exclusive
render surface, but FAILED the headline exit criteria.** The captured
display is NOT hidden from the system.

## Provenance

Implementation happened in a prior undocumented session (discovered by
the 2026-07-01 audit; code committed in `046ef15` together with FIX-1).
This file is closure paperwork: the wear-test evidence below was
gathered on 2026-07-06, not a new investigation.

## Capture-engagement evidence

- `CGDisplayCaptureWithOptions(id, .noOptions)` returned success and the
  borderless shielding-level window rendered on the glasses on **every**
  FIX-1 verification cycle (4 cycles, mixed SBS-on/SBS-off starts — see
  `FIX1_NOTES.md`) and again on every launch of the 2026-07-06 closure
  session (`POC4H[capture] owning glasses display id=3` at t≈0.3 s).
- Teardown is clean: `CGDisplayRelease` fires on disconnect and the app
  waits for reconnect (also verified across the FIX-1 cycles).

## Headline exit-criteria checks (2026-07-06, app running + attached)

| # | Check | Expected | Observed | Result |
| - | ----- | -------- | -------- | ------ |
| 1 | System Settings → Displays | glasses absent | glasses listed as a normal extra monitor | FAIL |
| 2 | Cursor cannot enter the glasses display | blocked | user moved the mouse onto it normally | FAIL |
| 3 | Other apps cannot see the display | absent from enumeration | separate-process probe: glasses online, `CGDisplayIsActive=1`, present in `NSScreen.screens` with an arrangement frame | FAIL |

Check 3 detail: probe run twice (two separate app sessions, capture
confirmed held via the log each time) from an independent `swift`
process — `CGGetOnlineDisplayList`, `CGGetActiveDisplayList`, and
`NSScreen.screens` all include the glasses (id=3, vendor 13895, model
12597, 3840×1080 at arrangement position (-3840, 1080)). Consistent
with the app's own post-capture self-check, which has always logged
`enumerated=true active=true`.

## Verdict

**FAILED against the exit criteria as written.** On macOS 26,
`CGDisplayCapture` grants exclusive *drawing* rights — the shield plus
our `CGShieldingWindowLevel()` window means no other app's windows
appear on the glasses, which is why every FIX-1 cycle rendered
correctly — but it does **not** remove the display from the arrangement,
from System Settings, from other processes' enumeration, or from the
cursor's travel space.

## Implication (recorded for 4I planning, not acted on here)

The product expectation "connected glasses are hidden from the system
entirely" (plan, 2026-07-06) cannot be met by `CGDisplayCapture` alone.
The 4I/4J arc needs a different mechanism for system-hiding (e.g.
disabling the display from the arrangement while driving it directly,
or accepting a parked-but-visible display plus the FIX-1 guardian).
What 4H *does* deliver — a guaranteed-exclusive render surface with no
window-server compositing surprises — remains useful and stays in.
