# AV-6 — Presentation-time measurement — Notes

Session date: 2026-07-06. Audit improvement 1 (`CODE_AUDIT_2026-07-01.md`),
plan item §AV-6 (`planning/xreal-mac-app-pocs.md`). Base commit: `db438c7`.

## Why

The old `POC4H[timing]` collector timestamped `draw(in:)` entry with
`CFAbsoluteTimeGetCurrent()` — CPU callback cadence on a wall clock. That
cannot detect the reported macOS 26 Tahoe presentation-timing bug: callbacks
can tick at 60 Hz while actual glass presentation is late or halved to
~30 Hz. All 4I smoothness judgments depend on presented-time data being real.

## Part A — What was implemented

All changes in `GameViewController.swift` (Renderer.swift untouched — the
delegate-tap pattern from POC 4H) plus one log helper in `AppDelegate.swift`.

1. **Presented-interval collector** (`PresentationTimingCollector`):
   `draw(in:)` registers `drawable.addPresentedHandler` on
   `view.currentDrawable` *before* forwarding to the renderer (handlers
   added after `present()` are not guaranteed to fire; MTKView hands the
   renderer the same drawable). The handler records deltas between
   successive `drawable.presentedTime` values — mach/host time, the same
   timebase as `CACurrentMediaTime`. Handlers run on CA's background
   completion thread, so state is behind an `NSLock`; samples go into a
   preallocated 2048-slot buffer — no per-frame allocations in the handler
   path. `presentedTime == 0` (drawable never actually shown) is counted
   separately as `skipped`.
2. **Callback collector kept for side-by-side comparison**, switched from
   `CFAbsoluteTimeGetCurrent` to `CACurrentMediaTime` so CPU-side intervals
   are on the mach clock too (AV rule: never wall clock for intervals).
3. **Reporting** every ~5 s window, prefix renamed `POC4H[timing]` →
   `AV6[timing]`, two lines per window:

   ```
   AV6[t=...][timing] presented: N intervals over 5.00s — mean=..ms median=..ms p95=..ms | ~16.7ms:N ~33ms:N other:N | dropped=N skipped=N overflow=N
   AV6[t=...][timing] callback:  N frames over 5.00s — mean=..ms p99=..ms min=..ms max=..ms (CPU cadence; cannot see late presents)
   ```

   Buckets: `<21 ms` → healthy 60 Hz present; `21–38 ms` → halved ~30 Hz
   (the Tahoe-bug signature); rest → other. `dropped` = missed vsync slots
   implied by each interval, assuming nominal 60 Hz (1080p@60 exclusive
   capture). `overflow` = samples discarded because the buffer filled
   before drain (should stay 0).

Build: clean (`BuildProject`, no errors or warnings).

## Part B — Wear-test verdict

Two wear-test runs on 2026-07-06/07 (glasses on, capture live, head motion,
full-screen video on the captured screen for load).

### Run 1 — surprise: 50 Hz render loop on a 60 Hz panel

Every window (~41 windows, ~3.5 min, load-independent) looked like this:

```
AV6[t= 56.585s][timing] presented: 250 intervals over 5.00s — mean=20.00ms median=16.67ms p95=33.33ms | ~16.7ms:201 ~33ms:48 other:1 | dropped=50 skipped=0 overflow=0
AV6[t= 56.587s][timing] callback:  250 frames over 5.00s — mean=20.00ms p99=21.00ms min=18.70ms max=21.04ms (CPU cadence; cannot see late presents)
```

Callbacks: dead-uniform 20 ms → the draw loop ran at **50 Hz**. Presents:
quantized to a clean **16.67 ms (60 Hz) grid**, ~80%/20% split between the
16.7 and 33.3 buckets, `dropped=50` per 5 s window. That is exactly 50 fps
shown on a 60 Hz panel: every 5th frame holds two vsyncs → a 33 ms hitch
10×/sec (visible judder cadence).

Root cause: the **LG 4K main display was running at 3840×2160 @ 50 Hz**
(likely leftover from an earlier display scramble). MTKView's render loop
paces to the *main* display's refresh, not the glasses panel the window
sits on.

Side discovery while fixing it: while the app holds POC 4H exclusive
capture, **all display configuration is locked system-wide** — System
Settings' refresh-rate change silently failed, and programmatic
`CGCompleteDisplayConfiguration` returned `.cannotComplete` (1004), until
the app was quit. Product-phase note: any display-config work must happen
before capture or after releasing it (FIX-1 already runs pre-capture).

### Run 2 — main display set to 60 Hz, app relaunched

```
AV6[t= 70.089s][timing] presented: 298 intervals over 5.00s — mean=16.78ms median=16.67ms p95=16.67ms | ~16.7ms:297 ~33ms:0 other:1 | dropped=2 skipped=0 overflow=0
AV6[t= 70.090s][timing] callback:  299 frames over 5.00s — mean=16.74ms p99=18.16ms min=13.61ms max=46.73ms (CPU cadence; cannot see late presents)
AV6[t= 85.106s][timing] presented: 292 intervals over 5.00s — mean=17.12ms median=16.67ms p95=16.67ms | ~16.7ms:285 ~33ms:6 other:1 | dropped=8 skipped=0 overflow=0
AV6[t= 85.107s][timing] callback:  293 frames over 5.00s — mean=17.06ms p99=32.21ms min=10.82ms max=44.42ms (CPU cadence; cannot see late presents)
```

Presented: median/p95 = 16.67 ms, ~99% in the 16.7 ms bucket, dropped
0–8 per 5 s window (~0–1.6%, worst case under load; was a constant 20%).

### Verdict for this machine (macOS 26.3.x, M2 Max)

- **Tahoe presentation-timing bug: NOT present.** Presented intervals sit
  on the 16.7 ms grid with no 60→30 halving under load. Big relief for 4I.
- **New finding for the planning session:** the render loop paces to the
  main display's refresh rate, not the glasses'. Any main-display /
  glasses refresh mismatch (50 Hz LG, 72 Hz Samsung as main, ProMotion,
  TV plugged in…) reintroduces judder. Candidate fixes to evaluate later
  (NOT attempted this session, per scope): pace explicitly to the glasses
  display (CVDisplayLink bound to the glasses' CGDirectDisplayID), or
  detect and warn on refresh mismatch at launch.
- The LG main display was switched to 3840×2160 @ 60 Hz and persisted
  (`kCGConfigurePermanently`); it must stay there for smooth glass output
  until the pacing fix lands.

## Prediction-horizon ride-along (audit improvement 3)

**Skipped, deliberately.** The measurement is stable and trustworthy, but
it *validates* the hardcoded assumption rather than contradicting it: the
measured presented interval is ~16.7 ms, which is what the 20 ms
`predictionAheadMs` budget in `Renderer.swift` already assumes. An
adaptive horizon buys nothing today, and the run-1 discovery (render loop
paced by the main display, not the glasses) means the presented interval
can change for reasons an adaptive horizon should probably react to as a
*pacing fix*, not a prediction tweak. Revisit together with the pacing
plan item. A wrong prediction horizon is worse than a fixed one.
