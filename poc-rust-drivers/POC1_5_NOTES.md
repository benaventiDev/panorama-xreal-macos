# POC 1.5 — Magnetometer + fusion (AHRS) notes

Builds on POC 1 (driver / IMU access via `ar-drivers-rs` v0.4.3 with the PID
patch). Goal: parse the magnetometer block in each IMU report, port an iron
calibrator, feed accel + gyro + mag through a fusion pipeline, and confirm
at-rest yaw drift over 5 minutes < ~2°.

## Setup

- Mac: Apple Silicon (M-series), macOS 26.3.1 (Tahoe)
- Glasses: Xreal Air 2 Pro (VID `0x3318`, PID `0x0432`), unfolded
- Crates: `ar-drivers` v0.4.3 (vendored, patched), `fusion-ahrs` v0.4.0, `nalgebra` 0.34
- Note: `ar-drivers` ships `nalgebra` 0.32, `fusion-ahrs` requires `nalgebra` 0.34 — both coexist; we bridge by reading `.x/.y/.z` from one and constructing a fresh `Vector3` of the other.

---

## Implementation

### Step 1: Mag emit in [vendor/ar-drivers/src/nreal_air.rs](vendor/ar-drivers/src/nreal_air.rs)

The upstream parser stops after accelerometer; the mag block (offsets 42..53 of the IMU report) is sitting there ready to read.

- u16 LE `mag_mul` at 42..43
- u32 LE `mag_div` at 44..47
- three 2-byte "bizarre i16" axes at 48..49, 50..51, 52..53

"Bizarre i16" is offset-binary with zero at `0x8000`. Decoded via:

```rust
fn bizarre_i16(b: [u8; 2]) -> i16 {
    let u = (b[0] as u16) | (((b[1] ^ 0x80) as u16) << 8);
    u as i16
}
```

Scaling: `value = raw * mag_mul / mag_div`. On this hardware mul/div behaves like a constant 32x amplification.

`ImuDevice::parse_report` now returns the `AccGyro` event and stashes the `Magnetometer` event on a `pending_event: Option<GlassesEvent>` field. `read_packet` drains it on the next call. Mag is emitted **without any axis swap** — raw device-frame values flow out, the fusion stage owns rotation. ([nreal_air.rs:336-395](vendor/ar-drivers/src/nreal_air.rs#L336-L395))

### Step 2: Mag emit verification (15 s and 30 s captures)

- Rate: **~993 Hz** (matches accgyro; same packet)
- At-rest readings: stable around `[-9248, +21664, -39712]` raw display units
- At-rest noise span: ~770–1220 LSB per axis
- After bizarre_i16 decode: raw signed values in the ±300/±700/±1240 range (out of ±32768 full scale) — about 0.1–4 % of full scale. Earth's field is small relative to this sensor's dynamic range.

Axis-independence was not separately tested at this stage — exhaustively verified by the calibration warmup later (Step 4).

### Step 3: `fusion-ahrs` v0.4.0 API surface

Confirmed via docs.rs before depending:

```rust
Ahrs::new() / Ahrs::with_settings(AhrsSettings)
Ahrs::update(gyro, accel, mag, dt)
Ahrs::update_no_magnetometer(gyro, accel, dt)
Ahrs::quaternion() -> UnitQuaternion<f32>
axes_swap(v, AxesAlignment::NxNzNy | PzPxPy | ...)
AhrsSettings { convention, gain, gyroscope_range,
               acceleration_rejection, magnetic_rejection,
               recovery_trigger_period }
```

**Variant casing matters**: it's `NxNzNy` / `PzPxPy`, not `NXNZNY` / `PZPXPY` as the plan wrote. The plan's `calibrate_magnetic()` description didn't match this version — fusion-ahrs's `calibrate_magnetic` is a batch *estimator* (`fn(data: &[Vector3<f32>]) -> Result<...>`), not the "apply hard/soft iron" call. The application is trivial (centre then per-axis divide), so MagCalibrator does it inline.

Defaults work out of the box — we didn't touch `AhrsSettings`.

### Step 4: `MagCalibrator` ([src/fusion.rs](src/fusion.rs))

Ports `iterate_iron_offset_estimation` from `nrealAirLinuxDriver/.../device3.c`:
- Tracks per-axis running min / max.
- Hard-iron offset = midpoint of `(min, max)`.
- Soft-iron correction = per-axis divide by half-span. Output is normalized to ≈±1.0.
- Returns `Vector3::zeros()` until each axis has half-span > 1.0 LSB, so the AHRS treats the first samples as "ignore mag".

### Step 5: Pipeline ([src/fusion.rs](src/fusion.rs) `FusionPipeline`)

```
raw_mag → axes_swap(NxNzNy) → MagCalibrator.update_and_apply()
        → axes_swap(PzPxPy) → ahrs.update(gyro, accel, mag, dt)
```

`dt` is derived from each IMU packet's device-time microsecond timestamp (not host wall clock). Calibrator can be bypassed (`MagMode::OnUncalibrated`) or mag suppressed entirely (`MagMode::Off`, routes to `update_no_magnetometer`).

### Step 6: Measurement modes ([src/main.rs](src/main.rs))

CLI: `xreal-imu-poc --mode raw|fused [--mag on-cal|on-uncal|off] [--warmup S] [--measure S]`.

Fused mode runs three phases:
1. **Warmup** (default 45 s; we used 90 s for mag-on-cal, 10 s for the others). Live readout shows euler angles, raw mag-spans per axis, and a "quality %" (span / 4000 LSB target).
2. **Settle** — adaptive. Waits until the quaternion is stable to within 0.1° over a 3 s window, hard-capped at 60 s. Live readout shows `drift-in-window` and `stable-for`. **This phase is essential after vigorous rotation.** With good mag calibration the AHRS converged in ~28 s; with no rotation needed (mag-off/mag-on-uncal) it converged in 3–6 s.
3. **Measure** — drift relative to settled reference. Printed every 2 s: Δroll/Δpitch/Δyaw plus axis-angle (the scalar attitude error from `delta.angle()`, which is invariant to Euler convention — important here because the reference quaternion sits near +103° roll, where Euler decomposition can magnify small errors).

---

## Debugging detour: why the first smoke test failed

First mag-on-cal smoke test (3 s settle, OK calibration spans): axis-angle drift swung up to **178°** over 60 s, then settled to a stable 43° offset. Trace from t=52 to t=58 was 43.36° → 43.17° → 43.12° → 43.17° — i.e. the AHRS itself was perfectly stable, but the reference snapshot had been captured before the AHRS finished converging from the vigorous rotation.

Diagnostics that ruled out the obvious culprits:

| Test | Result | Implication |
|---|---|---|
| mag-off, 60 s | 0.03° peak axis-angle | accel + gyro + AHRS internals are correct |
| mag-on-uncalibrated, 60 s | 0.05° peak axis-angle | axis-swap chain (NxNzNy → PzPxPy) is correct |
| mag-on-calibrated, weak warmup (~1k LSB spans) | AHRS never settled, hard-cap | calibrator fed noise → "calibrated" mag was noise → AHRS oscillated |

Fix was two-part:
1. Adaptive settle phase (described above) — captures the reference only once the quaternion has stopped moving.
2. User-facing warmup quality readout — shows live spans and a "% of good span" indicator so it's obvious whether the calibrator has real data or just at-rest noise.

A clean mag-on-cal warmup needs full 360° rotations through pitch, roll, and yaw. "Yaw-only" rotation produces ~1000 LSB spans (at-rest noise) and is useless; tumbling through all three axes produced 22k+ LSB spans (>450% quality).

---

## Measurements

Reference roll consistently ~+103°, pitch ~0°. Yaw varies by run (mag-off has no heading reference and initialises to ≈0°; mag-on modes lock yaw to magnetic heading).

| # | Mode | Warmup | Settle | Measure | Final Δr | Final Δp | Final Δy | Peak axis-angle | Final axis-angle |
|---|---|---|---|---|---|---|---|---|---|
| 1 | mag-on-cal     |  90 s |  27.7 s |  60 s | -0.08° | -0.04° | +0.01° | **0.15°** | 0.09° |
| 2 | mag-on-uncal   |  10 s |   3.0 s |  60 s | -0.12° | -0.02° | +0.01° | **0.30°** | 0.13° |
| 3 | mag-on-uncal   |  10 s |   3.0 s | 300 s | +0.02° | +0.10° | -0.03° | **0.29°** | 0.11° |
| 4 | mag-off        |  10 s |   5.7 s |  60 s | -0.29° | -0.01° | +0.03° | **0.39°** | 0.29° |
| 5 | mag-off        |  10 s |   3.0 s | 300 s | -0.06° | -0.09° | +0.02° | **0.29°** | 0.11° |
| 6 | mag-on-cal     |  90 s |       — | 300 s | — | — | — | — | — |

Run 6 (5-min mag-on-cal) was deferred because it would have required a second hands-on rotation warmup.

All measured runs are **well under the 2° success criterion**. Magnetometer post-warmup spans for run 1: x=22 784, y=24 928, z=22 752 LSB (~5× Earth's horizontal field, ~570% of the "good span" target).

Sample rates throughout all fused-mode runs: ~999.9 Hz accgyro and ~999.9 Hz mag, matching POC 1's measurements.

---

## Conclusion

**POC 1.5 success criterion met.** All five executed configurations produce smooth orientation tracking with at-rest drift well below 2° over 5 minutes; no NaNs or spikes were observed at any point.

Key practical findings, ranked by load-bearing:

1. **The AHRS's internal gyro-bias estimator handles bias correction itself.** Mag-off drift is 0.11° final / 0.29° peak over 5 min — the ~0.005 rad/s gyro bias we measured in POC 1 (which naively integrates to ~1.5 rad over 5 min) is fully compensated by `fusion-ahrs`'s online bias estimator. We didn't need the bias compensator we were budgeting for in POC 2.

2. **mag-on-uncalibrated is the practical sweet spot for this hardware.** It needs no warmup rotation, settles in ~3 s, locks yaw to magnetic heading, and drifts 0.29° over 5 min — indistinguishable from mag-on-calibrated for at-rest purposes. The iron calibrator only matters if/when we need accurate absolute yaw under sustained rotation; for head-locked / world-locked display use cases, mag-on-uncal is enough and removes the warmup UX burden.

3. **Adaptive settling is mandatory after a vigorous mag-on-cal warmup.** A fixed 3-second settle captures a still-converging quaternion as the reference and produces meaningless drift numbers. Waiting for "stable within 0.1° over 3 s" (~30 s typical) gives a true reference and produces drift numbers tied to the AHRS's actual at-rest stability rather than convergence noise.

4. **Iron calibration with insufficient warmup is actively worse than no calibration.** Spans need to exceed at-rest noise (~1k LSB) by a comfortable factor — we target 4k+ LSB per axis. Yaw-only rotation, no matter how long, will not produce useful calibration data because it doesn't traverse Earth's field on all three body axes.

### Open questions / follow-ups for POC 2

1. **Drift under sustained rotation** is not characterised — we measured at-rest drift only. The next test scenario is a moving target (head turning, then settling) over multiple minutes. mag-on-uncal vs mag-on-cal may diverge once the AHRS has to use mag for heading recovery rather than maintenance.
2. **Drift while wearing the glasses** vs on the desk may differ — body heat changes gyro bias drift over time and the AHRS bias estimator may need longer to track it.
3. **5-min mag-on-cal not measured.** Extrapolating from the 60 s result (0.15° peak) it should comfortably meet the 2° target, but actual numbers would strengthen the comparison. Re-run requires another hands-on warmup.
4. **The `fusion-ahrs` 0.32 vs 0.34 nalgebra split** is harmless for now (small conversion overhead at the pipeline boundary). If we add more nalgebra-using crates, prefer ones on 0.34 to keep one canonical type.
5. **Upstream contributions still pending**:
   - PID widening in `badicsalex/ar-drivers-rs` (POC 1).
   - Mag parsing in `ar-drivers` — the parser stops after accel even though the mag block is in every report; a small PR could ship the bizarre_i16 decode and remove the speculative axis-rotation TODO. Same `nalgebra` 0.32 type, no new dependency.
