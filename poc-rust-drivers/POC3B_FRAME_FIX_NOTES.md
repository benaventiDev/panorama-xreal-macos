# POC 3B — frame fix (NED alignment)

## Context

The POC 3B axis investigation (`POC3B_AXIS_INVESTIGATION.md`) concluded the
Swift renderer's empirical `(i,j,k) → (j,k,i)` permutation was a workaround
for a frame mismatch in the Rust pipeline, not for an internal AHRS bug.
Specifically:

- The AHRS (`fusion-ahrs 0.4.0`) was running in NWU convention (its default),
  which expects accel-at-rest = `(0, 0, +g)`.
- ar-drivers' nreal_air parser delivers accel-at-rest = `(0, +g, 0)` in a
  Y-up body frame.
- Mismatch → AHRS converges to a non-identity rest quaternion (~90° about
  AHRS world +X), forcing renderer-side workarounds.
- Mag was in a different frame than gyro/accel at the AHRS input, which
  also broke mag-assisted yaw correction.

User chose **option A — match the Linux reference driver and run in NED
convention**. From ar-drivers' output `(-rx, +rz, +ry)`, the additional swap
needed to land NED-aligned is `axes_swap(v, AxesAlignment::NzPxNy)`. Per the
investigation, the existing mag pipeline already composes to `(-my,-mx,-mz)`
(the same net transform Linux applies to mag), so mag is coincidentally in
the correct NED-aligned frame and does not need to change.

This notes file records the pipeline-side fix; the Swift renderer's
permutation removal is a separate prompt.

## Changes applied

### 1. AhrsSettings: NWU → NED with Linux-matching parameters

File: `src/fusion.rs`. `FusionPipeline::new` now calls `Ahrs::with_settings`
with Linux-matching values (`interface_lib/src/device3.c:593-599`):

```rust
let settings = AhrsSettings {
    convention: Convention::Ned,
    gain: 0.5,
    acceleration_rejection: 10.0,
    magnetic_rejection: 20.0,
    recovery_trigger_period: 5 * SAMPLE_RATE_HZ,  // 5 * 1000 = 5000
    ..AhrsSettings::default()
};
```

Previously the code called `Ahrs::new()`, which uses `Convention::Nwu`,
90° rejection on both accel and mag, and `recovery_trigger_period: 0` (no
recovery). The new values are the proven Linux configuration, which is the
best-available reference for "tracks Air 2 Pro well in real use".

Added a `SAMPLE_RATE_HZ: u32 = 1000` constant at module top so the recovery
period expression reads as "5 seconds at the Air 2 Pro's ~1 kHz IMU rate".

### 2. NzPxNy swap on gyro and accel before Ahrs::update

File: `src/fusion.rs::update_acc_gyro`. After converting gyro to deg/s and
constructing the accel `Vector3`, both vectors are passed through
`axes_swap(_, AxesAlignment::NzPxNy)` before any of the four `ahrs.update*`
call sites:

```rust
let gyro_ned = axes_swap(gyro_deg, AxesAlignment::NzPxNy);
let accel_ned = axes_swap(accel_v, AxesAlignment::NzPxNy);
```

`NzPxNy` maps `(x, y, z) → (-z, x, -y)`. Composed with ar-drivers' own
remap `(rx, ry, rz) → (-rx, +rz, +ry)`, the net raw→AHRS transform is
`(rx, ry, rz) → (-ry, -rx, -rz)` — identical to the Linux reference
driver's pre/post pair (`NxNzNy → PzPxPy`). At rest the AHRS therefore
sees accel = `(0, 0, -g)`, which is exactly what NED expects, so the
quaternion converges to identity for pitch/roll.

Confirmation that **mag pipeline is unchanged and still correct**: trace
through `apply_mag`. Raw mag `(mx, my, mz)` goes through
`NxNzNy` → optional calibrator → `PzPxPy`:

- `NxNzNy` of `(mx, my, mz)` = `(-mx, -mz, -my)`
- `PzPxPy` of that = `(z-of-input, x-of-input, y-of-input)` =
  `(-my, -mx, -mz)`

Net: `(mx, my, mz) → (-my, -mx, -mz)` — identical to Linux's mag net
pattern and consistent with the gyro/accel NED-aligned frame. So gyro,
accel, and mag all reach the AHRS in one common NED-aligned body frame.

### 3. No change to FFI angular velocity getter

`src/lib.rs::xreal_get_angular_velocity` and `src/runner.rs`'s snapshot of
`gyroscope.{x,y,z}` are unchanged. The FFI continues to report angular
velocity in the Y-up body frame produced by ar-drivers' parser, NOT in the
NED frame the AHRS sees. This preserves the per-axis pitch/yaw/roll
mapping (with its empirically-determined sign convention) that POC 3A
documented and that the renderer's gyro-rate consumers rely on.

### 4. C header rewrite

File: `include/xreal_imu.h`. The conventions section was rewritten to be
honest about the two-frame split:

- New top-level note: orientation and angular-velocity getters live in
  DIFFERENT frames. Documentation hazard called out explicitly.
- New "Quaternion frame" subsection: describes the body-to-NED rotation
  semantics, the two-stage axis pipeline (ar-drivers parser → NzPxNy
  swap), why identity-at-rest is now achievable, and renderer options
  (fixed NED→Y-up rotation client-side, or accept that "north" is
  whatever the lenses pointed at AHRS convergence).
- "Angular velocity frame" subsection: preserved verbatim from POC 3A
  (body frame, gyro-index → axis mapping, per-axis sign convention vs
  RHR), now annotated as pre-NED-swap.
- New "Why two frames?" subsection: justifies the split — physically
  meaningful quaternion vs. lens-relative pitch/yaw/roll for angular
  velocity. Bridging them in the FFI would erase one of those
  properties.

## Smoke check results

After `cargo build --release` (4-warning baseline from vendored
ar-drivers, no new warnings introduced):

### lib-test (FFI lifecycle + 5 s polling)

`./target/release/lib-test` — full log at `/tmp/poc3b_lib_test.log`.

- `xreal_init` → rc = 0, `xreal_shutdown` → rc = 0, second `xreal_init`
  → rc = 0, final `xreal_shutdown` → rc = 0. Lifecycle clean.
- 49 of 49 quaternion polls returned rc = 0 (no `-4 waiting`). No NaN.
- At-rest quaternion samples (glasses flat on desk, mag-on by default
  via `MagMode::OnUncalibrated`):

  First sample: `q = [w +0.5759, x -0.0629, y -0.0425, z -0.8140]`
  Last sample:  `q = [w +0.5815, x -0.0639, y -0.0433, z -0.8099]`

  Pitch/roll components (x, y) are small (~0.06 magnitude) — consistent
  with gravity correctly aligned on NED's -Z. The large z (~-0.81) is
  pure yaw, ~109° about world -Z. This is **expected** in mag-on NED
  mode: the AHRS converges yaw to point at magnetic north, and the
  lenses on the desk happen to be ~109° from mag-north.

- `xreal_get_angular_velocity` at rest:
  `v = [+0.0002, +0.0003, +0.0007] rad/s` — noise floor, as expected.

### At-rest "is the swap correct?" verification (mag-off CLI)

`./target/release/xreal-imu-poc --mode fused --mag off --warmup 5 --measure 5`
— full log at `/tmp/poc3b_mag_off_check.log`.

This is the clean "swap-direction sanity" check: with mag off, the AHRS
has no external yaw reference and yaw integration starts at 0. If the
swap is correct, w should be near 1.0 at rest (all Euler angles
near zero modulo physical tilt).

- At end of 5 s warmup (glasses still): Euler = `[r -0.2°, p -8.8°, y -0.0°]`
- Reference (3 s settle): Euler = `[r -0.2°, p -8.9°, y -0.0°]`
- Roll ≈ 0 ✓, Yaw ≈ 0 ✓ (matches mag-off expectation), Pitch ≈ -9°
  reflects the physical tilt of how Air 2 Pro lenses sit on a flat desk
  (lens angle is non-zero by design).
- Drift over 5 s: final 0.04° axis-angle, peak 0.03°.

**Verdict: swap is correct.** The lib-test's non-identity z was the
mag-on heading offset, not a swap error.

### CLI fused-mode 20 s measurement

`./target/release/xreal-imu-poc --mode fused --measure 20` (defaults to
`--mag on-cal --warmup 45`) — full log at `/tmp/poc3b_cli_run.log`.

- 44,902 acc/gyro and 44,901 mag samples during warmup. Mag spans
  reached x=26976, y=28032, z=27200 (well above the 4000 "good" floor).
- Settle phase: 27 s (close to the 60 s hard cap; AHRS took its time
  after the vigorous rotation, but did reach the 0.1°-in-3s stability
  threshold cleanly).
- Reference quaternion: Euler = `[r -0.3°, p -7.6°, y +109.8°]`. The
  yaw of +109.8° matches the lib-test's z-dominated quaternion (~109°
  lens-to-magnetic-north) — independent confirmation that mag is
  feeding the AHRS in a consistent frame.
- 20 s drift: final 0.20° axis-angle, peak 0.39°. Final Euler drift
  `[Δr +0.03°, Δp -0.04°, Δy +0.19°]` — yaw drift is the dominant
  component, as expected for mag-on tracking with small heading
  perturbations from the magnetometer's slow update rate.
- No NaN observed.

### axis-probe (gyro FFI unchanged check)

`./target/release/axis-probe 10` — full log at `/tmp/poc3b_axis_probe.log`.

97 samples over 10 s, glasses at rest. Gyro values noise-floor
(`gx ≈ -0.001..-0.007 rad/s`, `gy ≈ ±0.002 rad/s`, `gz ≈ ±0.002 rad/s`) —
unchanged from pre-fix baseline. Confirms the FFI angular-velocity
getter is unaffected by the AHRS-side swap.

## Surprises

- **The prompt predicted "approximately identity at rest" for the FFI's
  `xreal_get_orientation`.** That's only correct for mag-off operation.
  The FFI uses `MagMode::OnUncalibrated` by default, which means mag is
  active and yaw converges to magnetic north. At rest the quaternion's
  vector part is therefore dominated by the lens-to-mag-north yaw
  offset, not noise around identity. The prompt also instructed me to
  stop and check the swap direction if rest wasn't near-identity.
  Surfacing this to the user revealed the implicit mag-off assumption,
  and a quick mag-off CLI run confirmed roll ≈ yaw ≈ 0 (pitch ≈ -9°
  from physical tilt), which is the clean "swap is correct" signal the
  prompt was looking for. Documenting here so future-me doesn't repeat
  the mismatch between "expected" and "observed" without remembering
  why.

- **Settle phase took 27 s.** With the new NED + Linux-matching
  rejection values, the AHRS is much pickier about post-rotation
  recovery than it was with the default 90° rejection thresholds. This
  is intended — Linux's `recoveryTriggerPeriod = 5 * SAMPLE_RATE`
  explicitly trades recovery speed for stability. The settle phase did
  complete (didn't hit the 60 s hard cap), so this is acceptable for
  the CLI's drift-measurement use case. Worth flagging for the
  renderer side: the 2-second warmup it uses currently may be too
  short to capture a stable reference quaternion right after init.

- **Pitch reads as `-7°..-9°` with glasses flat on the desk.** Air 2
  Pro lenses are mechanically angled (designed to project downward
  when worn). When the temples lie flat on a desk surface, the lens
  housing — where the IMU lives — tilts ~8° relative to horizontal.
  This is hardware geometry, not a frame error. Useful to know for
  future "at-rest" baseline expectations: pitch is not exactly zero
  when the glasses are "flat".

## Open items for the Swift side

The Swift renderer (XrealPOC2 / POC 3B) currently does two things to
work around the old frame mismatch:

1. **Cyclic `(i, j, k) → (j, k, i)` permutation** on the FFI quaternion's
   vector part before constructing the rotation matrix.
2. **2-second warmup + reference quaternion capture**, then renders
   `(corrected * ref.inverse)` so the rest-pose 90° offset is absorbed.

With this pipeline-side fix, neither workaround is needed:

- The quaternion's vector components now correspond to NED earth-frame
  axes (i=North, j=East, k=Down). The renderer should consume
  `(q.i, q.j, q.k)` directly. For a Y-up Z-forward render frame, the
  canonical NED → Y-up conversion is a fixed rotation that swaps and
  negates axes (e.g., render-up = -NED-Down = +Z of NED's negative-Z;
  pick the convention based on which way render-forward should align
  with NED-North vs NED-East).
- The reference quaternion machinery can be simplified to "user-initiated
  recenter only" — rest pose is now identity (pitch/roll) plus a
  yaw-to-magnetic-north heading offset. If the renderer prefers
  "heading aligned with where the user was looking at startup" rather
  than "heading aligned with magnetic north", a one-shot reference
  capture at AHRS convergence still makes sense, but it's a UX choice,
  not a correctness requirement.

The 27 s settle observation suggests **wait for AHRS convergence
before capturing the reference**, not a fixed 2 s. A simple criterion:
poll `xreal_get_orientation` and capture once successive samples have
been within ~0.5° axis-angle for a 2-second window. Or just rely on
mag stability (yaw stops drifting once mag has converged).

## File diffs

- `src/fusion.rs`: +SAMPLE_RATE_HZ constant, +AhrsSettings construction
  with Linux-matching values, +NzPxNy swap on gyro_deg/accel_v, +inline
  comment block explaining the NED alignment math and mag-pipe
  invariance.
- `include/xreal_imu.h`: conventions section restructured into
  "Quaternion frame" / "Angular velocity frame" / "Why two frames?"
  subsections; per-axis sign convention preserved verbatim for the
  angular-velocity FFI.
- `src/runner.rs`, `src/lib.rs`, `src/main.rs`, `src/bin/*.rs`: unchanged.
- `vendor/ar-drivers/**`: unchanged (per constraint — Y-up body frame
  stays as is; the swap happens downstream in our pipeline).
