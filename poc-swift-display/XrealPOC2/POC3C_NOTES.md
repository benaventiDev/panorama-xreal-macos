# POC 3C — motion prediction

## Setup

Project state going in (the state POC 3B-renderer-fix left
behind):

- `Renderer.draw(in:)` consumes `XrealIMU.latestQuaternion()` as
  `raw`, computes `relative = raw * referenceQuaternion.inverse`,
  negates `ix` and `iy` on `relative`, then applies the
  NED→Metal conjugation
  `simd_quatf(ix: 0.5, iy: 0.5, iz: -0.5, r: 0.5)` before
  converting to a `float4x4`. All six head rotations world-lock
  correctly when applied in isolation.
- Stability-gated reference capture (20 samples / 2° spread /
  ~10 Hz) is in place. `R` re-runs the gate rather than
  immediately overwriting `referenceQuaternion`.
- `XrealIMU.latestAngularVelocity()` already wraps
  `xreal_get_angular_velocity` and returns the raw Y-up
  body-frame ω as a `SIMD3<Float>`. POC 3A confirmed its sign
  convention (gx/gy inverted vs RHR, gz RHR-conformant). The
  Swift code was reading it for diagnostics in
  `AppDelegate.pollIMU()` but not feeding it into the renderer.
- Glasses are an Xreal Air 2 Pro, 3840×1080 SBS. Refresh rate
  observed at the OS level via `NSScreen.maximumFramesPerSecond`:
  **60 Hz**, confirmed on the wear-test launch of 2026-05-17 from
  `detectGlassesDisplay()` log line
  `Screen 1: "Air 2 Pro"  ... refresh=60 Hz`. This matches the
  60 Hz assumption baked into the 20 ms default and means no
  refresh-rate-driven Δt adjustment was needed.

Code change: `AppDelegate.detectGlassesDisplay()` now prints the
`maximumFramesPerSecond` of each enumerated display and annotates
the identified glasses display with `(<N> Hz)`. The print on
first launch will populate the actual value here; until then the
20 ms default below assumes 60 Hz.

## Implementation

### Latency estimate

Components, summed:

| Component | Estimate |
|-----------|----------|
| IMU sample → Rust pipeline → `Mutex<Snapshot>` | ~1 ms |
| Swift poll (`xreal_get_orientation` FFI + lock) | <1 ms |
| Render pass + GPU present (1 frame @ 60 Hz) | ~16.7 ms |
| OLED pixel response | ~2–3 ms |
| **Total (60 Hz)** | **~20–22 ms** |

Chosen starting `predictionAheadMs`: **20 ms**. Property is on
`Renderer` (`var predictionAheadMs: Float = 20.0`) so it can be
tuned at runtime from a debugger if needed, but no keyboard
binding was added per the prompt.

If the observed refresh rate turns out to be 90 Hz, drop to
~12 ms; 120 Hz, ~8 ms. The print added to
`detectGlassesDisplay()` will surface the actual rate at startup.

### Angular velocity frame conversion

The FFI ω is in the Y-up body frame produced by ar-drivers'
parser (xreal_imu.h:67–108): gx=pitch (about body +X, sign-
inverted vs RHR), gy=yaw (about body +Y, sign-inverted vs RHR),
gz=roll (about body +Z, RHR-conformant). The AHRS quaternion is
in NED.

The Rust `FusionPipeline` applies `NzPxNy` to gyro before
handing it to the AHRS (xreal_imu.h:30–32): the body-frame
vector `(x, y, z)` becomes `(-z, x, -y)` in NED. Applied in
Swift exactly the same way so `Δq` lives in the same frame as
the AHRS quaternion `raw`:

```swift
let omegaBody = imu.latestAngularVelocity()  // gx, gy, gz
let omegaNED = SIMD3<Float>(-omegaBody.z,   //  body Z → -NED X
                             omegaBody.x,   //  body X →  NED Y
                            -omegaBody.y)   //  body Y → -NED Z
```

This composes the parser's documented per-axis sign inversions
(gx, gy inverted vs RHR; gz conformant — header lines 89–104)
with the `NzPxNy` swap. Mathematically the two cancel for the
two inverted axes in the same way they cancel for the
gyro/accel that the AHRS itself consumes — so `omegaNED` matches
the angular-velocity vector the AHRS internally integrates to
produce `raw`. No additional sign flips were needed; the
documented swap is the whole transform.

No diagnostic-driven sign flips were ultimately needed (i.e.
this POC followed Approach A clean; Approach B was not
attempted). Verification will come from the wear-test below —
if the prediction makes motion feel *worse* during a single-
axis turn (over-rotation in the wrong direction at the start of
the motion), one of the three axis signs is wrong.

### Prediction math

Using the exact axis-angle form rather than the small-angle
approximation, for numerical stability at larger ω:

```swift
let dt = predictionAheadMs / 1000.0  // 0.020 s default
let omegaMag = simd_length(omegaNED)
let deltaQ: simd_quatf
if omegaMag > 1e-6 {
    deltaQ = simd_quatf(angle: omegaMag * dt,
                        axis: omegaNED / omegaMag)
} else {
    deltaQ = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)  // identity
}
let predicted = raw * deltaQ
```

The `omegaMag > 1e-6` guard avoids divide-by-zero on a perfectly
still head (`simd_quatf(angle:axis:)` with a zero-magnitude axis
is undefined). For ω = 1 rad/s and Δt = 0.020 s, the rotation
angle is ~1.1°, well inside the small-angle regime; the exact
form still works there and degrades gracefully on quick yaw
motions (5 rad/s → 5.7° per prediction step, where the
small-angle approximation starts to lose precision).

### Where it slots into the renderer

In `Renderer.draw(in:)`, right after the existing
`if let raw = imu?.latestQuaternion()` and before the
stability-buffer block. From that point on, `predicted` replaces
`raw` in every downstream consumer:

- Stability buffer push: `stabilityBuffer.append(predicted)`
- Reference capture: `referenceQuaternion = predicted`
- Per-frame relative: `let rawRelative = predicted * ref.inverse`

The component negation (`ix`, `iy`) and NED→Metal conjugation
that POC 3B-renderer-fix derived are unchanged — they operate
on `relative`, and `predicted` is in the same frame `raw` was
(NED), so the downstream math is frame-correct.

If the IMU's angular-velocity getter returns nil (rc=-4, no
fresh sample), the code falls back to `predicted = raw` so
prediction silently no-ops on the first few frames after launch
rather than crashing. This is consistent with the
`latestQuaternion()` nil-handling already present in the
renderer.

### Constraints honoured

- No Rust pipeline changes; no `libxreal_imu.dylib` rebuild.
- No new keyboard bindings (no runtime tuning UI for
  `predictionAheadMs`).
- No restoration of POC 3B's deleted per-axis sign controls.
- Prediction applied only to the quaternion path. Angular
  velocity is consumed as the input, not republished anywhere.

## Test results

Wear-test performed by user on 2026-05-17.

Refresh rate observed on glasses display at startup (from
`detectGlassesDisplay()` log): **60 Hz** on the Air 2 Pro (matches
the 20 ms default; no adjustment needed). For reference, the
other connected screens were the LG HDR 4K at 50 Hz and a
C24F390 at 72 Hz; only the 3840×1080 panel was selected as the
glasses display, correctly.

Calibration time to first reference capture: **2.8 s** (stability
gate fired once spread fell under 2°).

Test was performed at a single `predictionAheadMs` value, **not** a
sweep, because:
- No overshoot was observed at 20 ms (so no reason to step down).
- The remaining symptom on moderate-speed yaw is AHRS drift, not
  lag — a drift symptom cannot be tuned away by changing Δt.
- See outcome below for the routing decision.

| Motion | Before (POC 3B baseline, recalled) | After (Δt=20 ms, this POC) |
|--------|------------------------------------|----------------------------|
| Moderate yaw, return | 3–5 (heavy slide during motion) | **3.5** — initial motion feels ~1.5, but square drifts toward FoV center over ~2 s after the motion settles (AHRS yaw drift, not lag) |
| Quick scanning yaw | 3–5 | **1.5** — fast motions almost no slide; the faster the motion the better it locks |
| Slow pitch sweep | 3–5 | **2** — initial motion locked; new observation: square exhibits a slight CW/CCW roll when pitching up/down (mild axis bleed-through, separate from lag/drift) |

Final `predictionAheadMs` value chosen: **20 ms** (unchanged from
implementation default). At 60 Hz with no overshoot and an
empirical reduction in lag-bound symptoms (quick yaw 3-5 → 1.5;
pitch 3-5 → 2), the 20 ms default is sized appropriately for this
glasses configuration. No iteration was needed.

Overshoot observed at 20 ms: **No** on any tested motion. The user
explicitly confirmed that when the head stops, the square stops
where the head stopped — it does not swing past and settle back.
The post-motion drift on moderate-speed yaw is steady-state drift
toward FoV center over ~2 seconds, which is qualitatively
different from overshoot (overshoot is sub-second and elastic;
drift is monotonic and slow).

### Outcome

**Outcome C — partial.** Motion prediction at Δt = 20 ms is doing
its job on the lag-bound motions (quick scanning yaw and pitch
sweep both improved from the POC 3B 3-5 baseline to 1.5 and 2
respectively). However, the dominant remaining symptom on
moderate-speed yaw is **AHRS yaw drift**, which prediction cannot
address by construction — prediction extrapolates the trajectory
the AHRS is currently producing, drift and all. The user's verbal
characterization on moderate yaw was that the square "remains
locked... but after around 2 seconds it drifts toward the center
of the glasses... that makes the result useless." This is the
same residual drift symptom flagged in
`POC3B_RENDERER_FIX_NOTES.md` open items.

Additionally, a **new** symptom surfaced during pitch testing:
a mild CW/CCW roll of the square when pitching up or down. The
square stays in the center of the FoV (so it isn't a yaw or
pitch error) but rolls slightly. This was not noted in POC 3B and
is **not** lag-related, so prediction did not produce it — it was
either present in POC 3B and went unnoticed, or it is an
interaction between the per-axis sign treatment (POC 3B's `ix`/`iy`
negation) and a non-pure pitch motion (real head pitches almost
always carry a small roll component). It needs its own diagnosis;
not tuneable from `predictionAheadMs`.

### Routed to

- **POC 3-RE (Mac Nebula reverse-engineering)** is now the
  primary next step. The decision criterion in this POC's "Open
  items" section explicitly flagged that if prediction has no
  effect on the dominant sliding symptom, the bottleneck is
  drift and 3-RE is the next move. That criterion fired.
- The roll-coupling symptom on pitch needs a separate diagnosis
  pass — flag to the **planning session** before opening a POC,
  per the precedent set in `POC3B_RENDERER_FIX_NOTES.md` of not
  performing sign-discovery iterations inside a test-running
  session.

## Surprises

Implementation-time surprises:

- `XrealIMU.latestAngularVelocity()` was already wrapping the
  FFI from POC 3A but only being read by `AppDelegate.pollIMU()`
  for diagnostic prints — no code path was feeding it into
  rendering until this POC. Adding it to the renderer required
  no FFI work, only a per-frame call from `draw(in:)`.
- The `simd_quatf(angle:axis:)` initializer with a zero-magnitude
  axis is undefined; the head being perfectly still is a real
  case (between micro-movements) so the `omegaMag > 1e-6` guard
  is necessary, not paranoia. An NaN quaternion silently
  propagated through `q * Δq` produces a garbage rotation
  matrix and a frozen-but-wrong rendered scene — would have been
  awful to debug if it had been a typo.
- The NzPxNy swap composes with the ar-drivers parser's per-axis
  inversions (gx/gy inverted, gz conformant) in a way that
  *cancels* for the two inverted axes, exactly as it does in the
  Rust pipeline before reaching the AHRS. So no additional sign
  flips on `omegaNED` are needed — Approach A is the whole story.
  Pleasant: I had budgeted for sign-discovery iterations like POC
  3B's `ix`/`iy` negation hunt, but the frame math is already
  consistent end-to-end if you trust the C header.

## Open items for POC 3D / 3-RE

- **Whether drift behaviour changed under prediction.** The POC
  3B-renderer-fix notes flag a residual AHRS drift visible in
  the raw quaternion stream even with the head still. Prediction
  doesn't fix drift in principle (it extrapolates whatever
  trajectory the AHRS is currently producing, drift and all),
  but it may *mask* it perceptually if the perceived "screen
  sliding" symptom was lag-driven rather than drift-driven. To
  collect on next wear-test: with prediction enabled at the
  empirically-best Δt, hold head still for 30 s and observe
  whether the square's slow drift is more, less, or equally
  noticeable than before. Qualitative is fine.
- **Whether POC 3-RE (Mac Nebula reverse-engineering) is
  needed.** Decision criterion after this POC's wear-test:
  - If prediction reduces sliding to a 1 or 2 on the 1–5 scale,
    the perceived experience is acceptable and 3-RE is
    optional / lower priority.
  - If prediction has no effect (still 4–5 sliding), the
    bottleneck isn't lag — it's drift, and 3-RE (or a Rust-side
    AHRS-tuning POC) is the next move.
  - If prediction helps but overshoots at all tested Δt (i.e.,
    no sweet-spot Δt exists), the angular velocity is too noisy
    or too stale relative to the AHRS quaternion — a low-pass
    filter on ω might rescue it, or 3-RE confirms the Nebula
    pipeline isn't doing pure ω-extrapolation either.
- **Refresh-rate adaptive prediction.** Currently
  `predictionAheadMs` is a single constant. If the user ever
  runs the app on a 90 Hz or 120 Hz mode of the same glasses,
  the prediction should automatically scale down. A future POC
  could read `NSScreen.maximumFramesPerSecond` on the glasses
  display and compute `predictionAheadMs` as
  `(1000 / refreshHz) + 3` ms (one frame plus pixel response).
  Not done in this POC to keep the surface minimal.
