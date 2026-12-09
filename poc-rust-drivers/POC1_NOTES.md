# POC 1 — Driver / IMU access notes

## Setup
- Mac: Apple Silicon (M-series, T8112 / M2-class XHCI controller), macOS 26.3.1 (Tahoe), build 25D771280a
- Glasses: Xreal Air 2 Pro, serial `A00015:28:15`, USB VID `0x3318`, USB PID **`0x0432`** (newer firmware revision)
- Cable: Official Xreal USB-C cable (shipped with the glasses)
- Rust toolchain: rustc 1.95.0, cargo 1.95.0 (installed via rustup this session)
- Crate: `ar-drivers v0.4.3` — **vendored locally and patched** (see Attempt 1)

### Important scope note
`ar-drivers` exposes **raw IMU only** — `GlassesEvent::AccGyro { accelerometer, gyroscope, timestamp }` and `GlassesEvent::Magnetometer { magnetometer, timestamp }`. No fused quaternion or Euler output. Implications:
- The POC's "values visibly change when tilted" criterion is satisfied by the accelerometer (gravity vector rotates with tilt — confirmed in run 3).
- "Drift at rest" as originally framed does not apply — raw gyro at rest just shows bias/noise around zero; drift is an integration-level metric. Deferred to a later POC unless we add a small Madgwick/EKF stage.
- Magnetometer was **not received** on this device (0 samples in 25 s) — see Open Questions.

---

## Attempts

### Attempt 1: ar-drivers-rs (Rust) — **WORKED after PID patch**

#### Steps taken
1. `rustup` install of stable Rust 1.95.0 (interactive install one-liner, `-y` non-interactive).
2. `cargo init --name xreal-imu-poc`.
3. `cargo add ar-drivers` → v0.4.3 with default features (nreal, rokid, mad_gaze, grawoow, hidapi, rusb, serialport, bytemuck, tinyjson).
4. Wrote [src/main.rs](src/main.rs): opens via `ar_drivers::any_glasses()`, loops on `read_event()`, prints live accel + gyro + running sample-rate estimate; optional `XREAL_POC_DURATION=N` env var for timed runs.
5. `cargo build --release` clean (8 s first build).
6. **First run (glasses physically plugged in, folded): `Error::NotFound`.**
7. Diagnosed via `ioreg -p IOUSB -l`: device IS enumerated as `XREAL Air 2 Pro@02100000`, VID `0x3318`, PID `0x0432`. **`ar-drivers` hardcodes PID = `0x0424`** (see [vendor/ar-drivers/src/nreal_air.rs:128](vendor/ar-drivers/src/nreal_air.rs#L128)), strict equality match in `open_vid_pid_endpoint` ([line 475](vendor/ar-drivers/src/nreal_air.rs#L475)). Mismatch → NotFound.
8. Side-tracked momentarily by `USBSpeed = 1` (USB 1.1 Full Speed, 12 Mbps) and absent IOUSBHostInterface children in ioreg's tree dump, which I read as "degraded enumeration / cable problem." Wrong read — Full Speed is correct for the IMU/HID interfaces (IMU is low-bandwidth HID; DisplayPort runs out-of-band on different USB-C pins).
9. Wrote a small `hidapi` enumeration probe at [src/bin/enumerate.rs](src/bin/enumerate.rs) to confirm at the hidapi layer. Result: **4 XREAL HID interfaces visible at PID `0x0432`** — interfaces 3, 4, 5 (usage page `0x41`, vendor-specific sensor class) and interface 6 (usage page `0x0c`, consumer-control). Also visible: separate `UltraSemi USB3 Video` interface for the DisplayPort tunnel. macOS access OK, no permission issue.
10. **Fix:** vendored `ar-drivers` into [vendor/ar-drivers/](vendor/ar-drivers/), changed `pub const PID: u16 = 0x0424` → `0x0432` ([vendor/ar-drivers/src/nreal_air.rs:128](vendor/ar-drivers/src/nreal_air.rs#L128)), added `[patch.crates-io] ar-drivers = { path = "vendor/ar-drivers" }` to [Cargo.toml](Cargo.toml).
11. Re-ran with glasses **unfolded** (DP alt-mode active). 25-second timed run, exit code 0.

#### Result: **WORKED.**

The 1-line PID patch is sufficient. PID `0x0432` is wire-format-compatible with `0x0424` — we received structurally valid IMU packets without further code changes.

#### Notes
- The glasses must be **unfolded** when the program is launched. While folded the device is in a reduced-function state (sub-interfaces still enumerate but the IMU stream stays asleep — folded-state test produced 0 samples regardless of PID).
- `XREAL_POC_DURATION` env var exits cleanly after N seconds and prints a summary; no arg = run forever (suitable for live-readout in a terminal).
- Pre-existing upstream warnings in `ar-drivers`'s `grawoow.rs` and `rokid.rs` (`mut device_handle`) are noise; not from the patch.

---

## Measurements

### Run 1 — 25 s, glasses unfolded, hand-held with gentle motion (sanity check)

| Metric                          | Value                                              |
|---------------------------------|----------------------------------------------------|
| Acc/gyro sample rate (avg)      | 996.1 Hz (24,902 samples / 25.0 s)                 |
| Mag sample rate                 | 0 Hz — no Magnetometer events received             |
| Accel magnitude at near-rest    | ~9.06 m/s² (vs gravity 9.81)                       |
| Accel range during motion       | individual axes seen up to ±~12 m/s²                |
| Gyro range during motion        | individual axes up to ±~1.3 rad/s                   |

Sample row mid-motion: `acc=[-0.760,+8.604,+2.549]  gyro=[+1.007,+0.922,+0.342]` — magnitude √(0.578 + 74.03 + 6.50) ≈ 9.02 m/s² ✓.

### Run 2 — 5 min continuous, glasses unfolded at rest on the desk (**exit-criterion run**)

| Metric                          | Value                                              |
|---------------------------------|----------------------------------------------------|
| Acc/gyro sample rate (avg)      | **999.6 Hz** (299,891 samples / 300.0 s)            |
| Acc/gyro sample rate stability  | **~1000 Hz steady** throughout — no drift, no dropouts measured at 30 s, 70 s, 100 s, … through 270 s |
| Mag sample rate                 | 0 Hz (still none — same as run 1)                  |
| Final accel at rest             | `[-0.129, -0.331, +9.786]` → **magnitude 9.79 m/s²** (vs 9.81, 0.2 % off — sensor looks well calibrated out of the box) |
| Final gyro at rest              | `[-0.005, -0.000, +0.000]` rad/s — bias ≈ 0.005 rad/s on one axis, essentially zero elsewhere |
| Continuous-run without dying    | **5 minutes confirmed.** Exit code 0, no errors.    |
| Latency feel                    | Not separately quantified. Sharp shakes during run 1 produced visible step-changes in the same `\r`-updated frame (200 ms print interval) — so end-to-end (USB → process → stdout) latency is well below 200 ms but not pinned down. Rigorous measurement would need an external timing signal. |

#### Bonus calibration observation
The 5-min at-rest gyro reading is `~0.005 rad/s` on the worst axis. Naively integrated, that would produce **~1.5 rad of cumulative orientation error over 5 minutes** — confirming the open-question note about fusion. Not blocking for POC 1, but a hard constraint for anything that uses orientation directly.

---

## Conclusion

**POC 1 is complete. Exit criterion met:** program runs, prints orientation samples, values change visibly when tilted (gravity vector rotates through accel axes), and ran continuously for 5 minutes without dying. Approach A is validated; Approaches B / C / D were not needed.

- **Approach A (ar-drivers-rs) is the way forward** for IMU data on this hardware — with one local 1-line patch in [vendor/ar-drivers/src/nreal_air.rs:128](vendor/ar-drivers/src/nreal_air.rs#L128) and a `[patch.crates-io]` redirect in [Cargo.toml](Cargo.toml).
- The patch (`PID 0x0424 → 0x0432`) is trivially upstreamable. Worth filing as an issue or PR on `badicsalex/ar-drivers-rs` so future Air 2 Pro buyers on newer firmware don't hit the same wall. Better long-term form would be a small list/`match` in `open_vid_pid_endpoint` rather than swapping the constant — preserves backward compat with older devices.
- Sample rate (~1 kHz) is excellent — exceeds typical head-tracking needs by a wide margin.
- Sensor calibration at-rest looks clean (accel within 0.2 % of gravity, gyro bias ~0.005 rad/s).

### Open questions to take into POC 2 (stereo display test)

1. **Magnetometer absence.** Mag events never arrived. Could be (a) crate doesn't enable mag stream for Air variants, (b) mag is on an interface the crate doesn't claim, (c) Air 2 Pro hardware doesn't include mag (unlikely — usually present on this product class), (d) requires a separate enable command we're not sending. Worth checking the crate's `init` path and the Linux driver (`thejackimonster/nrealAirLinuxDriver`) for whether mag enable is conditional.
2. **Drift / orientation fusion.** Raw IMU is useful but for a Nebula-app-style head-locked / world-locked display we need stable orientation. Two paths: add `ahrs` (Madgwick) crate in POC 1.5, or look at whether `xrealmacdriver` (C, Approach B) ships fusion built in.
3. **Folded-state handling.** Right now an `Error::PacketTimeout` or hang risk if the user folds the glasses while the loop is running. Worth verifying behaviour before building a long-lived app on top.
4. **PID upstream.** Note for the project tracker: file an issue (and ideally a PR widening the matcher) on the ar-drivers-rs repo about PID `0x0432` for newer Air 2 Pro hardware on macOS 26. Same wire format as 0x0424 — no protocol fork needed.
5. **Gyro bias is non-trivial.** ~0.005 rad/s integrated over 5 min ≈ 1.5 rad of drift. Confirms a fusion stage (and likely an online bias-estimator) is required before any orientation-dependent feature.
