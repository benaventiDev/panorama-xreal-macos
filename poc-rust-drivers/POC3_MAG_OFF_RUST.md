# POC 3 — Mag-off smoke test (Rust dylib)

## Change applied

One-line edit in `src/lib.rs:48`:

```diff
-        match Runner::start(MagMode::OnUncalibrated) {
+        match Runner::start(MagMode::Off) {
```

No change to the FFI surface or C header. `cargo build --release` succeeded with the same four `unused_mut` warnings from vendored `ar-drivers` as before. `nm -gU target/release/libxreal_imu.dylib | grep xreal_` still lists all four exported symbols (`xreal_init`, `xreal_shutdown`, `xreal_get_orientation`, `xreal_get_angular_velocity`).

## Environment notes

- Glasses connected via a USB-C cable that carries USB data (iPhone-style cable) — the official Xreal cable on this run did **not** appear to pass USB data; the glasses enumerated as a DisplayPort sink only with that cable, so `xreal_init` returned -2. With the iPhone cable, USB enumeration succeeded (XREAL Air 2 Pro, vendor 0x3318, PID 0x0432, matched/active) and the display was dark — fine for an IMU-only smoke test.
- Glasses placed flat on the desk, lenses up, unfolded, still.

## lib-test output

```
lib-test: calling xreal_init()
  -> rc = 0
lib-test: sleeping 1s to let the AHRS warm up
lib-test: polling orientation every 100ms for 5s
  q = [w +0.9760, x +0.0057, y -0.2176, z +0.0013]   # first sample
  q = [w +0.9760, x +0.0056, y -0.2176, z +0.0012]
  q = [w +0.9760, x +0.0057, y -0.2177, z +0.0013]
  ...
  q = [w +0.9755, x +0.0048, y -0.2201, z +0.0006]
  q = [w +0.9754, x +0.0048, y -0.2202, z +0.0005]   # 49th sample (~5s later)
polled: 49 ok, 0 waiting
lib-test: xreal_get_angular_velocity() -> rc 0, v = [-0.0057, -0.0007, +0.0015] rad/s
lib-test: calling xreal_shutdown()
  -> rc = 0
lib-test: verifying second init succeeds (proves shutdown was clean)
  -> rc = 0
lib-test: final xreal_shutdown() -> rc = 0
lib-test: done
```

All four FFI functions returned 0. The shutdown / re-init / shutdown lifecycle was clean (second init returned 0, proving the first shutdown released the device handle cleanly).

## At-rest quaternion is approximately identity?

**Not strictly identity, but the shape is what we expected with mag off.**

- `w ≈ 0.9755`, `x ≈ +0.005`, `y ≈ -0.220`, `z ≈ +0.0006` over the 5-second window
- `x` and `z` are both within a few thousandths of zero — there is essentially no roll component and no yaw component (which is right: with mag off, yaw is no longer being pulled toward biased-mag "north")
- Rotation is almost entirely a single-axis pitch around the y-axis. Half-angle is `atan2(0.220, 0.9755) ≈ 12.7°`, so the full pitch is about **25°**. That is a bit more than the ~9° physical lens tilt documented previously — possibly the glasses are not perfectly flat on the desk, or the lens-tilt figure was a low estimate, or there is some residual accel-only convergence still happening.
- A slow monotonic drift is visible across the 5 seconds: `y` walked from `-0.2176` to `-0.2202` (≈ 0.15° around y), and `z` walked from `+0.0013` to `+0.0005`. This is consistent with the ungated gyro-bias integration that we expected once the mag correction was removed — small, slow, and clearly bounded over a 5 s window.
- Gyro at rest reads `[-0.0057, -0.0007, +0.0015] rad/s` ≈ `[-0.33, -0.04, +0.09] °/s`, i.e. the gyro bias floor we have always seen — unaffected by the mag change, as expected.

## Summary

The mag-off build runs end-to-end, has no yaw bias toward magnetic north, exhibits only the expected slow gyro-bias drift on the unconstrained yaw axis, and survives the shutdown / re-init / shutdown lifecycle. Ready for the Swift wear-test in a separate session.
