# POC 3 — Renderer Sign Experiment (mag off, no negation hack)

## Goal

Test the hypothesis that the `ix`/`iy` negation hack in `Renderer.swift`
(introduced in POC 3B-renderer-fix to fix pitch/roll inversion in the
mag-on configuration) is no longer needed once mag is off in the
Rust dylib. POC 3-mag-off testing had shown mag off eliminated the
drift, but inverted pitch and roll — exactly the axes the negation
was originally fixing. If mag off flips the sign of the gravity-
derived axes at the source, the negation in the renderer becomes a
double-negative.

## Code change

In `Renderer.swift`, `draw(in:)`, removed the per-component
quaternion rebuild from POC 3B-renderer-fix and used the relative
quaternion directly. NED→Metal conjugation remains.

**Before** (POC 3B-renderer-fix state):

```swift
if let ref = referenceQuaternion {
    let rawRelative = predicted * ref.inverse
    // Sign flips on ix and iy (Outcome C iterations 1 + 2):
    // post-conjugation, iy of `relative` maps to Metal +X (pitch)
    // and ix maps to Metal +Z (roll). Wear-test iterations
    // showed pitch and roll were both inverted (square moved
    // WITH head instead of against it); yaw (iz → Metal +Y) was
    // already correct so we leave iz alone.
    let relative = simd_quatf(
        ix: -rawRelative.imag.x,
        iy: -rawRelative.imag.y,
        iz: rawRelative.imag.z,
        r: rawRelative.real
    )
    let nedToMetalQuat = simd_quatf(ix: 0.5, iy: 0.5, iz: -0.5, r: 0.5)
    let renderRot = nedToMetalQuat * relative * nedToMetalQuat.inverse
    headRotation = float4x4(renderRot)
}
```

**After** (this experiment, Outcome A):

```swift
if let ref = referenceQuaternion {
    let relative = predicted * ref.inverse
    let nedToMetalQuat = simd_quatf(ix: 0.5, iy: 0.5, iz: -0.5, r: 0.5)
    let renderRot = nedToMetalQuat * relative * nedToMetalQuat.inverse
    headRotation = float4x4(renderRot)
}
```

Net diff: removed the 6-line `simd_quatf(ix:, iy:, iz:, r:)` rebuild
and its multi-line explanatory comment. Renamed `rawRelative` →
`relative`. NED→Metal conjugation and downstream logic unchanged.

## Calibration

Console output:

```
[stability] spread=2.99° (need <2.00°)
Calibration complete after 2.5 s — reference captured
```

Reference captured at t = 2.5 s. Stability gate converged on the
first sub-2° window.

## Test results

Single floating white square confirmed visible after calibration.

| # | Motion (slow, ~3 s)                       | Expected (in view)        | Observed                                                                                                                | Correct? |
|---|-------------------------------------------|---------------------------|-------------------------------------------------------------------------------------------------------------------------|----------|
| 1 | Turn head LEFT ~30°, hold 5 s             | shift RIGHT, hold         | "I turn to the left and the square remains locked in space (meaning it moves to the right to counteract my movement)"  | ✓        |
| 2 | Turn head RIGHT ~30°, hold 5 s            | shift LEFT, hold          | "yes that is what happens"                                                                                              | ✓        |
| 3 | Look UP at ceiling, hold 5 s              | shift DOWN, hold          | works as expected (user batch-reported)                                                                                 | ✓        |
| 4 | Look DOWN at floor, hold 5 s              | shift UP, hold            | works as expected (user batch-reported)                                                                                 | ✓        |
| 5 | Tilt head onto RIGHT shoulder, hold 5 s   | rotate CCW                | works as expected (user batch-reported)                                                                                 | ✓        |
| 6 | Tilt head onto LEFT shoulder, hold 5 s    | rotate CW                 | works as expected (user batch-reported)                                                                                 | ✓        |

The square appears world-locked in all three rotation axes.

## Drift follow-up

> "no it doesnt drift anymore, the drift is completely gone."

The drift-toward-center symptom that made POC 3C unusable is gone.
Removing the renderer negation did not re-introduce it (as expected
— mag is still off in the Rust dylib, so there is no magnetometer-
driven correction term to drive that drift).

## Outcome

**Outcome A — MVP achieved.**

Mag off + clean renderer (no per-component negation hack) is the
correct combination. All three rotation axes render with correct
direction, square is world-locked, no drift.

## Diagnosis confirmation

The POC 3-mag-off result (pitch and roll inverted, yaw correct,
drift gone) had pointed at this exact conclusion: the
`ix`/`iy` negation introduced in POC 3B-renderer-fix was tuned
against the mag-on quaternion convention. With mag on, the
gravity-derived axes came out with one sign; with mag off, they
come out with the opposite sign. The renderer's negation, fixed at
build time, can only be right for one of the two configurations.

The clean math is:

1. AHRS produces a quaternion in NED (north, east, down).
2. `relative = predicted * ref.inverse` gives the rotation in NED
   from the calibration pose to the current pose.
3. `nedToMetal * relative * nedToMetal.inverse` re-expresses that
   rotation in Metal camera space (+X right, +Y up, +Z out).
4. No additional per-component sign flips are needed.

This now works as long as the AHRS itself produces NED quaternions
in a consistent convention with the user's actual head motion —
which the mag-off Mahony configuration does, and (as we now know)
the mag-on configuration did not.

## Recommendation for the planning session

POC 3 mag-off + no negation hack is ready to call done as an MVP
deliverable. The world-locked square renders correctly across all
three rotation axes with no drift after a single short calibration
window (~2.5 s).

Next-session work probably wants to focus on:

- Translating "MVP works in our hands" into a repeatable test
  harness or written acceptance criteria, so we can catch
  regressions deterministically rather than wear-testing every
  change.
- Deciding whether to revisit mag-on at all. Mag off costs us
  absolute yaw reference (the square's yaw is anchored only to
  the calibration pose, not to magnetic north), but that is a fine
  tradeoff for a world-locked AR overlay. Mag on would only matter
  for use cases that need absolute heading.
- The POC 3C prediction/extrapolation path is still active. We did
  not isolate whether it materially helps in this mag-off
  configuration — wear-testing felt smooth, but the prediction
  could plausibly be removed with no perceptible change. Worth a
  toggle-off A/B if motion-to-photon latency ever becomes a
  concern.
- POC 3B's deleted per-axis keyboard sign-flip controls stay
  deleted — the math is now pinned down without needing runtime
  tuning.

## Files touched

- `XrealPOC2/Renderer.swift` — removed per-component negation in
  the relative-quaternion construction inside `draw(in:)`.

No Rust changes. No new keyboard bindings. `MagMode::Off` in the
dylib remains as set by the POC 3-mag-off experiment.
