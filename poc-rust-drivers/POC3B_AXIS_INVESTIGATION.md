# POC 3B — axis-convention investigation

Read-only source-code investigation. No physical hardware was run.

## Question

POC 3A's `include/xreal_imu.h` claims the AHRS output quaternion's vector
components `(i, j, k)` are in the same body frame as the gyro input —
i.e. gyro index 0 (rotation about body +X) drives `q.i`, gyro index 1
(body +Y) drives `q.j`, gyro index 2 (body +Z) drives `q.k`, and any
sign inversion on a gyro axis carries through to the matching
quaternion component. The Swift renderer (POC 3B / XrealPOC2) needed an
empirical `(i, j, k) → (j, k, i)` cyclic permutation to make pitch and
roll world-lock cleanly, contradicting that mapping. Either the header
is wrong (**A**) or the renderer has a bug masked by the permutation
(**B**), or some mix of the two (**C**). This investigation reads the
relevant sources to settle which.

## Evidence

### fusion-ahrs (Rust crate) source observations

Crate version in use: `fusion-ahrs 0.4.0` (per `src/fusion.rs:1` and
`Cargo.lock`). Local source at
`~/.cargo/registry/src/index.crates.io-1949cf8c6b5b557f/fusion-ahrs-0.4.0/`.

`Ahrs::update` lives at `src/ahrs.rs:267-395`. The relevant integration
tail at `src/ahrs.rs:386-394`:

```rust
// Convert gyroscope to half-radians per second
let half_gyroscope = gyroscope * (DEG_TO_RAD * 0.5);

// Apply feedback to gyroscope
let adjusted_half_gyroscope = half_gyroscope
    + (half_accelerometer_feedback + half_magnetometer_feedback) * self.ramped_gain;

// Integrate quaternion
self.integrate_quaternion(adjusted_half_gyroscope, delta_time);
```

`integrate_quaternion` at `src/ahrs.rs:861-873`:

```rust
fn integrate_quaternion(&mut self, half_gyroscope: Vector3<f32>, delta_time: f32) {
    let gyro_quat = Quaternion::from_parts(0.0, half_gyroscope);
    let quaternion_derivative = self.quaternion.as_ref() * gyro_quat;
    let new_quaternion = self.quaternion.as_ref() + quaternion_derivative * delta_time;
    self.quaternion = UnitQuaternion::from_quaternion(new_quaternion);
}
```

`Quaternion::from_parts(0.0, v)` produces `(w=0, i=v.x, j=v.y, k=v.z)`.
So **gyro.x feeds q.i, gyro.y feeds q.j, gyro.z feeds q.k by direct
component-wise integration** — there is no internal permutation, no
swizzle, no reshuffle. The accelerometer/magnetometer feedback added at
line 391 is also a `Vector3` in the same frame and is summed
component-wise into `half_gyroscope`, so the integration step is
strictly direct.

The output accessor `Ahrs::quaternion()` at `src/ahrs.rs:522-524`
returns `self.quaternion` unchanged. Our `FusionPipeline::quaternion()`
at `src/fusion.rs:167-169` passes it through, and the FFI layer
serialises WXYZ as `(q.w, q.i, q.j, q.k)` — the C header's claim about
WXYZ order matches the crate's native order.

Defaults at `src/types.rs:96-107`: `AhrsSettings::default()` sets
`convention: Convention::Nwu`, `gain: 0.5`, rejection 90°. Our
`FusionPipeline::new` at `src/fusion.rs:94` calls `Ahrs::new()` which
uses these defaults — **so our AHRS runs in NWU mode**.

NWU convention at `src/types.rs:23-31`:
```rust
/// North-West-Up coordinate system
///   X axis points North
///   Y axis points West
///   Z axis points Up
```

`calculate_half_gravity` for NWU at `src/ahrs.rs:803-807` returns
`(0, 0, 0.5)` at identity — i.e. the AHRS expects **accel-at-rest to
read `(0, 0, +1g)`** (sensor +Z aligned with earth +Z up).

### xioTechnologies/Fusion (C library) source observations

Upstream of fusion-ahrs is `xioTechnologies/Fusion` on GitHub.

`FusionConvention.h` documents the three earth-frame conventions, with
the comments verbatim:

- `FusionConventionNwu`: "North (X), West (Y), Up (Z)"
- `FusionConventionEnu`: "East (X), North (Y), Up (Z)"
- `FusionConventionNed`: "North (X), East (Y), Down (Z)"

The README states: *"The algorithm supports North-West-Up (NWU),
East-North-Up (ENU), and North-East-Down (NED) axes conventions."* and
*"Sensors are often mounted such that their axes are not aligned with
the body axes. The library provides the `FusionRemap` function to remap
sensor axes to the body frame using one of the 24 possible orthogonal
axis permutations defined by `FusionRemapAlignment`."*

The naming convention for `FusionRemapAlignment` / the Rust port's
`AxesAlignment` (per `axes.rs:30-39`): each three-letter pair spells
the **source in sensor coords for body X, Y, Z** in that order.
`PyNxPz` = body X is +sensor Y, body Y is −sensor X, body Z is +sensor Z.
Identical naming in the C original (e.g. `FusionAxesAlignmentPYNXPZ`).

There is no axis-convention documentation in `FusionAhrs.h` itself —
the library is convention-agnostic at the integration level. It
integrates whatever 3-vector you hand it and stores the result
component-wise into the quaternion's `(i, j, k)`. The "convention"
setting only affects how accel/mag feedback is interpreted (i.e. which
direction the AHRS expects "up" to be in the sensor frame at rest).

### Linux reference driver observations

`aubreyrjones/nrealAirLinuxDriver`, `interface_lib/src/device3.c`.

**Convention setting** (lines 593-599):
```c
const FusionAhrsSettings settings = {
    .convention = FusionConventionNed,
    .gain = 0.5f,
    .accelerationRejection = 10.0f,
    .magneticRejection = 20.0f,
    .recoveryTriggerPeriod = 5 * SAMPLE_RATE,
};
```

**Linux uses `FusionConventionNed` — not NWU.** NED expects
accel-at-rest = `(0, 0, −g)` (sensor +Z pointing down, accel measures
the upward reaction in the −Z direction).

**Pre/post axis-swap helpers** (lines 350-355):
```c
static void pre_biased_coordinate_system(FusionVector* v) {
    *v = FusionAxesSwap(*v, FusionAxesAlignmentNXNZNY);
}
static void post_biased_coordinate_system(const FusionVector* v, FusionVector* res) {
    *res = FusionAxesSwap(*v, FusionAxesAlignmentPZPXPY);
}
```

**`apply_calibration` pipeline** (lines 379+): for each of gyro, accel,
mag in sequence —
1. copy raw vector into a local
2. `pre_biased_coordinate_system(&g/&a/&m)` → `NxNzNy` swap
3. apply per-device misalignment matrix, sensitivity, bias offsets
   (mag also runs through iron-offset estimator)
4. `post_biased_coordinate_system(&g/&a/&m, ...)` → `PzPxPy` swap to
   write back into the output gyro/accel/mag

Crucially, **the same pair of swaps is applied to gyro, accel, AND
mag** — they end up in one consistent body frame.

**AHRS feed** (lines 519-545):
```c
readIMU_from_packet(&packet, &gyroscope, &accelerometer, &magnetometer);
apply_calibration(device, &gyroscope, &accelerometer, &magnetometer);
if (device->offset) {
    gyroscope = FusionOffsetUpdate((FusionOffset*) device->offset, gyroscope);
}
// ...
FusionAhrsUpdateNoMagnetometer((FusionAhrs*) device->ahrs,
                               gyroscope, accelerometer, deltaTime);
```

(The current Linux driver always calls the `NoMagnetometer` variant
even when mag is present, with a comment saying mag "seems to make
results generally worse" — but it still applies the same axis pipeline
to mag, so the convention reasoning is still observable.)

**Net effect on raw axes.** Compose `NxNzNy` then `PzPxPy` on a raw
sample `(rx, ry, rz)`:
- after `NxNzNy`: `(-rx, -rz, -ry)`
- after `PzPxPy` on that: body X = +sensor Z of input = `-ry`,
  body Y = +sensor X of input = `-rx`,
  body Z = +sensor Y of input = `-rz`

So `(rx, ry, rz) → (-ry, -rx, -rz)`. At rest with the Air 2 Pro chip's
raw +Z aligned with gravity-up (i.e. raw accel = `(0, 0, +g)`), the
Linux body-frame accel = `(0, 0, -g)` — **exactly the `(0, 0, -g)`
that NED expects**. Linux's body frame at rest therefore matches its
chosen AHRS convention, and the quaternion at rest is identity.

### Our FusionPipeline observations

`src/fusion.rs:122-126` feeds gyro:
```rust
let gyro_deg = Vector3::new(
    gyro[0].to_degrees(),
    gyro[1].to_degrees(),
    gyro[2].to_degrees(),
);
```

The `gyro` slice comes from `ar-drivers`' `nreal_air.rs` parser. At
`vendor/ar-drivers/src/nreal_air.rs:363-369` the parser builds:
```rust
let gyroscope = Vector3::new(
    -(gyro_x * gyro_mul / gyro_div).to_radians() - self.gyro_bias.x,
    (gyro_z * gyro_mul / gyro_div).to_radians() + self.gyro_bias.y,
    (gyro_y * gyro_mul / gyro_div).to_radians() + self.gyro_bias.z,
);
```
i.e. body X = −raw X, body Y = +raw Z, body Z = +raw Y. Identical
pattern for accel at lines 376-382. **In `AxesAlignment` notation this
is `NxPzPy`** — different from the Linux pipeline's effective
`(rx,ry,rz) → (-ry,-rx,-rz)` (which would be `NyNxNz` in alignment
notation).

At rest with raw accel = `(0, 0, +g)` (Air 2 Pro chip +Z is the gravity
axis at rest), ar-drivers' parser yields accel-body = `(0, +g, 0)` —
**vertical on +Y, not on +Z**. This is the "Y-up, Z-forward, X-right"
body frame documented in `include/xreal_imu.h:21-24`.

We feed this to a NWU AHRS that expects accel-at-rest = `(0, 0, +g)`.
**The frame doesn't match the convention.** The AHRS will still
converge, but to a non-identity quaternion at rest — the steady-state
`q` will represent whatever rotation maps NWU's "world +Z up" onto our
body's "+Y up". Solving `calculate_half_gravity` for sensor-frame
gravity `(0, 1, 0)` (using the NWU formula at `ahrs.rs:803-807`) yields
`q ≈ (1/√2, 1/√2, 0, 0)` — a +90° rotation about the AHRS's world +X
axis.

We make no other axis manipulation on gyro/accel between parser and
AHRS. Crucially, **we do not apply the Linux driver's pre/post swap
pair to gyro/accel** — ar-drivers already did its own (different)
swap, and we trust it.

### Magnetometer frame question

`src/fusion.rs:153-165`:
```rust
fn apply_mag(&mut self, raw: [f32; 3], calibrate: bool) -> Vector3<f32> {
    let v = Vector3::new(raw[0], raw[1], raw[2]);
    let swapped_in = axes_swap(v, AxesAlignment::NxNzNy);
    let cal = if calibrate { self.calibrator.update_and_apply(swapped_in) }
              else { swapped_in };
    if cal == Vector3::zeros() { return Vector3::zeros(); }
    axes_swap(cal, AxesAlignment::PzPxPy)
}
```

`raw` here is whatever `ar-drivers` emits from
`nreal_air.rs:396-400`, which (unlike gyro/accel) applies **no axis
swap** to mag — see the comment at `nreal_air.rs:383-386` ("No axis
swap here — raw device-frame values flow out; the fusion stage owns
rotation"). So our `raw_mag = (raw_mx, raw_my, raw_mz)` is in raw chip
axes.

Composing `NxNzNy` then `PzPxPy` on `(mx, my, mz)` (raw):
- `NxNzNy`: `(-mx, -mz, -my)`
- `PzPxPy` on that: body X = z-of-input = `-my`,
  body Y = x-of-input = `-mx`,
  body Z = y-of-input = `-mz`

Net: **`(mx, my, mz) → (-my, -mx, -mz)`** at the AHRS input.

The associated rotation matrix is
```
[ 0  -1   0 ]
[-1   0   0 ]
[ 0   0  -1 ]
```
determinant +1 (so a proper rotation, not a reflection), trace −1, so a
180° rotation. Eigenvector for eigenvalue +1 solves to axis
`(1, -1, 0)/√2`. Geometrically: a 180° rotation about the body
diagonal that lies in the X−Y plane.

Compare to what gyro/accel see at the AHRS input. ar-drivers' parser
takes raw `(rx, ry, rz)` to `(-rx, +rz, +ry)`. If we assume raw mag axes
on the chip match raw gyro/accel axes (i.e. the mag and IMU dies share
orientation on the device — a reasonable default), then to put mag into
**the same body frame as gyro/accel**, raw mag should be transformed by
the same `NxPzPy` pattern: `(mx, my, mz) → (-mx, +mz, +my)`.

Our pipeline produces `(-my, -mx, -mz)` instead.

Difference between "should be" and "is" on mag at the AHRS input:
| component | gyro/accel-aligned | actual mag pipe |
|-----------|--------------------|-----------------|
| body X    | −mx                | −my             |
| body Y    | +mz                | −mx             |
| body Z    | +my                | −mz             |

These are **different body frames**. Mag and gyro/accel are not in the
same frame at the AHRS input.

The AHRS's mag-feedback math at `ahrs.rs:347-354` uses
`half_gravity.cross(&magnetometer)` as the horizontal reference
direction — that cross product is only meaningful if mag and gravity
(estimated from accel) live in the same coordinate system. They don't,
in our pipeline. So heading correction from mag is operating on a
vector field rotated 180° about a weird body diagonal relative to the
gravity-derived horizontal frame — the AHRS will never converge on a
stable heading, which would manifest as heading-drift even with
fully-calibrated mag samples.

This very likely explains the yaw drift the Xcode session observed —
not magnetometer calibration quality (POC 3D's planned A/B test
variable), but mag being in the wrong frame regardless of how it's
calibrated.

(Side note: this also helps explain why the Linux driver currently
chooses to ignore mag and run `FusionAhrsUpdateNoMagnetometer` — if
their early mag-on results were similarly broken by an axis-frame
mistake somewhere along the way, the symptom would have looked like
"mag makes things worse" and they would have given up on it. But Linux
*does* apply the same pre/post pair to mag as to gyro/accel, so mag
should at least be in a consistent frame in that driver. The reason
they disabled mag is probably different.)

## Verdict

**C — mixed.**

1. **At the integration level, the C header is correct.** The AHRS
   takes `gyro.x → q.i`, `gyro.y → q.j`, `gyro.z → q.k` by direct
   component-wise integration with no internal permutation
   (`fusion-ahrs/src/ahrs.rs:386-394, 861-873`). Sign inversions on
   gyro axes do carry through to the matching quaternion vector
   components. The strict claim in the header — that the AHRS doesn't
   reshuffle the gyro-to-quaternion-vector axis mapping — holds.

2. **But the AHRS quaternion lives in a different earth frame than our
   body frame, because our accel-at-rest doesn't match what NWU expects.**
   - Our body frame (from ar-drivers' parser): +X right, +Y up,
     +Z forward (lens-normal). Accel-at-rest = `(0, +g, 0)`.
   - NWU AHRS (`Ahrs::new()` default) expects accel-at-rest = `(0, 0, +g)`.
   - The AHRS converges to `q ≈ (1/√2, 1/√2, 0, 0)` at rest — a 90°
     rotation about its world +X — rather than identity.
   - Equivalently: the AHRS's notion of "world +Z up" is aligned with
     our body's "+Y up" once converged, so its world frame is rotated
     90° about X relative to our body frame.
   - This is a real misalignment, not an artifact. The quaternion
     vector components q.i / q.j / q.k *are* faithful to the gyro axes
     they were integrated from (per point 1), but those quaternion
     components are expressed in a frame that doesn't match what a
     Y-up Z-forward renderer would naively assume.

3. **The Swift renderer's `(i,j,k) → (j,k,i)` permutation is a
   workaround for that frame mismatch, not for an internal AHRS
   reshuffle.** The fact that the renderer also does
   `corrected * ref.inverse` (after a 2-second warmup —
   `Renderer.swift:170-181`) cancels the absolute 90° rest offset, so
   "rest" looks like identity downstream. But which gyro axis ends up
   driving the Euler-decomposed pitch / yaw / roll depends on the
   permutation choice; the cyclic shift happens to make the
   gravity-aligned X axis (pitch) and the lens-normal Z axis (roll)
   land on Euler components that the YXZ decomposition at
   `Renderer.swift:118-123` reads as pitch and roll. Yaw —
   accumulating about the body-vertical axis (= AHRS world-Z after
   convergence) — picks up the slowly-drifting integration noise the
   gyro-only filter cannot correct, because…

4. **Mag is in the wrong frame at the AHRS input.** The
   `NxNzNy → calibrate → PzPxPy` pair in `apply_mag` (composes to
   `(mx,my,mz) → (-my,-mx,-mz)`) does NOT put mag in the same body
   frame as gyro/accel (which the ar-drivers parser puts at
   `(-rx,+rz,+ry)`). So even with perfect calibration, the AHRS's
   mag-feedback cross product is meaningless and heading is never
   corrected. The "yaw drifts toward center over seconds" symptom the
   Xcode session observed is consistent with this — mag is present but
   useless. POC 3D's planned mag-on-uncal vs mag-on-cal comparison is
   testing the wrong variable; both modes feed mag in the wrong frame.

## Recommended next steps

(Decisions for the planning session, not for this prompt.)

1. **Pipeline fix — gyro/accel frame.** Decide whether to:
   (a) keep ar-drivers' Y-up Z-forward body frame and live with the
       90° rest offset (the renderer's `referenceQuaternion` already
       absorbs it; this is what works today for pitch+roll); or
   (b) insert a swap to put accel-at-rest on `(0, 0, +g)` (NWU-aligned)
       or `(0, 0, -g)` (NED-aligned, matching Linux), so the AHRS
       quaternion is identity at rest and the renderer needs no
       permutation. From ar-drivers' parser output `(-rx, +rz, +ry)`,
       the swap that lands NWU-aligned (gravity moves from +Y to +Z) is
       `axes_swap(v, AxesAlignment::PxNzPy)`; for NED-aligned the
       equivalent of Linux's net pattern is
       `axes_swap(v, AxesAlignment::NzPxNy)`.
   Either is internally consistent; the trade-off is "stay close to
   ar-drivers' published conventions and let the renderer adapt"
   (option a) vs. "match the Linux reference driver and have the
   quaternion be physically meaningful as `world ↔ head` rotation"
   (option b).

2. **Pipeline fix — mag frame (independent of #1).** Mag must reach the
   AHRS in the same body frame as gyro/accel. With the current "keep
   ar-drivers' frame" approach, the correct mag transform is the same
   `NxPzPy` pattern ar-drivers applies to gyro/accel:
   `(mx,my,mz) → (-mx, +mz, +my)`. The calibrator's input/output frame
   is a separate question — running the calibrator on raw chip-frame
   values is also reasonable, with a single swap on the output. This
   fix is a prerequisite for any meaningful POC 3D mag-on/mag-off
   comparison; without it both mag-on modes are broken in the same way.

3. **C header.** The strict integration-level claim in
   `xreal_imu.h:56-60` is technically correct and can stay. But it's
   incomplete — the header should also state which AHRS convention is
   in use (currently NWU by default) and what the implication is for
   the body-frame interpretation of the quaternion. Concretely: at
   rest the quaternion is not identity, because body +Y (vertical) is
   not aligned with the AHRS's world +Z (up). Consumers must either
   apply a constant compensating rotation or capture a reference
   quaternion at startup. The header should say so out loud — both
   because the current "quaternion is in the same body frame as gyro"
   wording invites the reading "quaternion ≈ identity at rest" (which
   is what the renderer assumed), and because fixing #1 above would
   change this behavior and the header should reflect whichever choice
   we land on.

4. **Swift renderer.** Don't revert the `(j, k, i)` permutation until
   the pipeline fix in #1 lands — it's the renderer's only line of
   defense against the rest-pose mismatch right now, and reverting in
   isolation would re-break pitch/roll. After a pipeline fix that
   makes the quaternion physically meaningful (option 1b), the
   permutation should be removed and the renderer should consume
   `(i,j,k)` directly. After a "keep ar-drivers' frame" choice (option
   1a), the permutation is the wrong workaround — the correct
   compensation is a fixed rotation quaternion, not a cyclic swizzle —
   and the renderer should be rewritten to multiply by an explicit
   rest-pose-compensation quaternion instead of permuting components.
