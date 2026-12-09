# A Native macOS App for Xreal Glasses — Design Document

A replacement for Xreal's Nebula on Mac, targeting daily use with Xreal Air-class glasses (Air, Air 2, Air 2 Pro). Built in Swift on top of Metal, with the driver layer sourced from existing community work.

**Status:** POC 1, POC 1 mag sub-investigation, Fusion-library lookup, POC 1.5, POC 2, POC 3A-Rust (dylib + C API + gyro fix + axis labels), POC 3A-Swift (FFI + debug print), and POC 3A sign closure (C header now documents per-axis sign convention) all complete and passed. POC 1.5 hit its 2° target with significant margin (0.15–0.39° peak drift). POC 3A-Rust resolved gyro unit mismatch, dylib install_name, body-frame axis labels (gx=pitch, gy=yaw, gz=roll), and per-axis sign convention relative to right-hand rule (X and Y inverted, Z conformant — empirical, from a sign-handedness experiment). The C header `xreal_imu.h` is now a complete contract — anyone reading it knows everything POC 3B and the real app need about the body frame. Sections below reflect what was measured on hardware (Xreal Air 2 Pro, Apple Silicon, macOS 26.3.1 Tahoe). See `POC1_HANDOFF.md`, `POC1_NOTES.md`, `POC1_MAG_BYTES.md`, `POC1_MAG_FOLLOWUP.md`, `POC1_FUSION_LOOKUP.md`, `POC1_5_NOTES.md`, `POC2_NOTES.md`, `POC3A_NOTES.md`, and `POC3A_SWIFT_NOTES.md` for full POC results (in the user's projects under `~/Documents/Projects/Personal/xreal-glass/`).

**Confirmed:** IMU rate ~999.9 Hz on Air 2 Pro for both accgyro and mag streams; sensor calibration clean out of the box; no macOS permission prompts on dev machine; `ar-drivers-rs` is the working driver layer (with PID + mag-emit patches); magnetometer bytes flow in every IMU packet at offsets 42–53 with the "bizarre `i16`" decode; the rotation work the upstream author punted on is solved in the Linux reference driver; fusion via `fusion-ahrs` v0.4.0 (pure-Rust port of `xioTechnologies/Fusion`, MIT-licensed); **`fusion-ahrs` includes online gyro-bias estimation that fully compensates the ~0.005 rad/s bias we measured in POC 1** — no separate bias work needed. **Reframed since previous revision:** iron calibration drops from "mandatory for production" to "optional for at-rest use, deferred to post-MVP" — POC 1.5 showed mag-on-uncalibrated drift (0.29° peak over 5 min) is indistinguishable from mag-on-calibrated for stationary use cases. The wave-the-glasses calibration UX is therefore not on the MVP critical path. Nebula coexistence is not a goal — this app replaces Nebula; if Nebula holds the device, we surface an error.

---

## 1. Why this project exists

Nebula on Mac has three concrete problems that make it unusable for work:

1. **The mandatory mirror display.** Adding any extension display also forces one of the slots to mirror your main screen, so the effective extension capacity is N-1.
2. **Forced horizontal layout.** Extension displays are stacked in a row with no gap and no rearrangement. There is no equivalent of the free window placement the Beam Pro / Nebula Android app supports.
3. **Image instability.** The view is shaky in a way the Android stack is not, which makes reading text at length physically uncomfortable. The Android version proves the IMU and optics are fine — the smoothing and prediction logic on Mac is the problem.

Xreal has publicly indicated that Nebula for Mac is being deprecated and that future development is focused on a new app for X1-chip glasses (the One/One Pro line). For Air-class hardware, no first-party path is coming. This makes a third-party Mac app both achievable and durable: the hardware target is frozen and well-understood.

## 2. Goals and non-goals

### Goals

- Stable, low-latency head tracking comparable to commercial VR runtimes (no perceptible shake at rest, smooth tracking under fast head motion).
- Capture and place an arbitrary number of macOS windows in 3D space, with free positioning (X/Y/Z, yaw/pitch, depth).
- World-locked, head-locked, and follow-with-smoothing modes per window.
- Persistent layouts that survive app restart.
- Native Apple-silicon app, no Rosetta, ideally one binary with no kexts and minimal entitlements.
- Detect when another process is holding the glasses' HID interface and show a clear, actionable error in the UI.

### Non-goals

- **Coexisting with Nebula.** This app replaces Nebula. If Nebula is running and holding the device, we surface an error asking the user to quit it. We do not attempt to share the device.
- Creating virtual macOS displays. We do window capture instead — every floated screen is a real window, not a fake monitor. This sidesteps the mirror problem and avoids DriverKit entirely.
- Supporting non-Air Xreal glasses (One, One Pro, X1-based). Different sensor stack and different protocol; can be added later.
- 6DoF positional tracking. The Air glasses' IMU is gyro + accel + mag — 3DoF orientation only. Positional movement would require external SLAM, which is out of scope.
- A standalone fused-orientation driver. We get raw IMU from an existing driver layer (`ar-drivers-rs`, patched) and do fusion ourselves (see §5.2).
- Mac-as-compute for the glasses' onboard apps. We're not replicating the Beam Pro experience; we're replacing the Mac desktop overlay.

### Product requirements added post-MVP wear-testing

Captured during the recalibration discussion after POC 4D-polish, refining what the real app must provide. These are not new POCs by themselves; they are requirements the real app must satisfy. POCs are spun off as needed to validate that each one is achievable.

- **Monitors render as flat vertical rectangles in space (billboarded around all axes for now; possibly Y-axis-only after a follow-up wear-test), not as foreshortened rigid 3D objects.** Confirmed working in POC 4D for yaw and pitch; roll behavior is the open Y-axis-only-vs-full-billboard decision.
- **Monitor position is adjustable in X and Y in world space (lateral and vertical placement on a virtual "wall" at a fixed comfortable depth).** Z-axis (depth) movement may exist for debug / setup but is not part of the production UX — all monitors live at the same apparent distance, partly so the user's eyes don't have to refocus between them (this matches Apple Vision Pro's Mac Mirror behavior and is good ergonomics for an extended-desktop AR workspace).
- **Monitor size is adjustable, including to sizes larger than the lens field of view.** When a monitor is larger than the user's visual field through the glasses, only the portion in view is visible at any moment; the user moves their head to see the rest. This is fine — it's the AR equivalent of a screen wider than what fits in one glance.
- **Per-monitor recenter.** The existing single-monitor `R`-key recenter (POC 3B) is the single-monitor case of a more general "set current view direction as the new center for this monitor" action. In the multi-monitor app, this becomes a per-monitor action — e.g., `Cmd+K+N` where `N` is the monitor index, or any similar shortcut. The mechanism is the same as the single-monitor recenter; only the targeting changes.
- **Calibration on launch is acceptable as long as it stays in the 2–3 s range.** The current stability-gated reference capture is already at the threshold (2°) where loosening further would compromise reference quality. Faster-than-typical sessions are the upper bound on what's achievable without architectural change. Recenter (`R`) is the user-controlled fast-path for whenever the auto-captured reference is stale or wrong.
- **Automatic SBS + extended-display setup on glasses connect.** Replicating Nebula's "plug in, AR starts" UX. Two pieces working together: (1) programmatic SBS mode toggle via the Rust dylib (`ar-drivers`' `NrealAir::set_display_mode` already exposes this; we just need a C API function to surface it through the FFI), and (2) macOS-side display configuration to set the new 3840×1080 display as Extended rather than Mirror (`CGConfigureDisplayMirrorOfDisplay` with `kCGNullDirectDisplay` as the source). The auto-setup is triggered either on app launch (if glasses already plugged in), via a "set up" shortcut, or on detected USB plug event. The reason this isn't sticky between sessions is that switching from 2D to SBS mode looks to macOS like a different display, which resets the per-display Mirror/Extend memory.

## 3. Hardware model

When connected to the Mac directly via USB-C (DP Alt Mode), an Xreal Air-class glasses unit presents three things on the same cable:

1. **A DisplayPort sink** that the Mac sees as a 3840×1080 external display. The glasses split this image down the middle — left 1920×1080 → left eye OLED, right 1920×1080 → right eye OLED. This is the "Full SBS 3D" mode.
2. **A USB HID device** at VID `0x3318`. On the Air 2 Pro unit POC 1 ran against (current firmware), PID is `0x0432`. Four HID interfaces are visible to userspace:
   - Interfaces 3, 4, 5 — vendor-sensor / control, usage page `0x41`.
   - Interface 6 — consumer-control, usage page `0x0c`.
   - `ar-drivers` claims interface 3 (IMU) and interface 4 (MCU / control commands).
3. **An `UltraSemi USB3 Video` interface** for the DisplayPort tunnel. DP alt-mode is handled by macOS as an ordinary external display; the app does not open this interface itself.

**IMU packet structure (128 bytes, interface 3, observed at ~1 kHz):**

| Offset | Field | Width | Decode notes |
|---|---|---|---|
| 0..1 | Header | 2 B | Fixed `[1, 2]` |
| 2..3 | Temperature (?) | 2 B | Skipped by `ar-drivers`; not yet decoded |
| 4..11 | Timestamp | 8 B | Used by `ar-drivers` |
| 12..26 | Gyroscope | 15 B | `u16` mul + `u32` div + 3 × `i24` LE axes |
| 27..41 | Accelerometer | 15 B | Same layout as gyro |
| 42..53 | Magnetometer | 12 B | `u16` mul + `u32` div + 3 × **"bizarre `i16`" LE axes** (XOR high byte with `0x80` before reading as signed; offset-binary encoding with zero at `0x8000`) |
| 54..127 | Undecoded | 74 B | Likely temperature / status / checksum; not currently parsed by any reference driver we've checked. Future work. |

**Sensor suite** (per Xreal's published specs, confirmed by direct observation in POC 1): accelerometer, gyroscope, magnetometer, and proximity / wear sensor. Mag scale factor observed constant at `mul/div = 32768/1024 = 32.0` across a 30-second run; per-axis raw values stayed comfortably within `i16` range. The three mag axes move independently and correlated with magnetic stimulus — confirmed real, present, and responsive.

**Body-frame definition (POC 3A characterization, fully documented in `include/xreal_imu.h`):**

- **+X** = across the temples, user-left → user-right (when worn)
- **+Y** = vertical, floor → ceiling (when worn)
- **+Z** = lens-normal, user-back → user-front (when worn)

**Gyro index → physical axis mapping:**

| Gyro index | Physical axis | Body axis | Dominance ratio | Sign vs right-hand rule |
|---|---|---|---|---|
| `gx` (gyro[0]) | Pitch | About +X | 5.4× | **Inverted** (positive gx = pitch nose-DOWN) |
| `gy` (gyro[1]) | Yaw | About +Y | 2.9× | **Inverted** (positive gy = head turning LEFT when worn) |
| `gz` (gyro[2]) | Roll | About +Z | 2.1× | **Conformant** (positive gz = right temple lifting, left temple dropping — "head tilts onto LEFT shoulder" when worn) |

The mixed sign pattern (X and Y inverted, Z conformant) is a property of the `ar-drivers` `nreal_air` parser's raw-to-body remap, not of the body frame definition itself. The AHRS output quaternion (WXYZ scalar-first) lives in the same body frame and inherits the same per-axis sign convention from the gyro integration — any sign inversion on a gyro axis carries through to the corresponding quaternion vector component. **For renderer code applying the quaternion as a rotation in a right-handed coordinate system, the i and j components (X and Y) of the quaternion need to be negated; the k component (Z) is correct as-is.**

**Mag values are in the device frame, not the body (world-aligned) frame.** The Linux reference driver applies an axis swap `(x, y, z) → (-x, -z, -y)` (the `NXNZNY` "pre-bias" alignment) before passing the values into calibration / fusion. This is the rotation the upstream `ar-drivers` author meant when they marked mag as "non-trivially rotated" — combined with the calibration step, finishing it properly meant pulling in a fusion library, not just emitting three numbers.

**Operational constraints observed in POC 1, important to the app:**

- The glasses must be **physically unfolded** for the HID stream to come up. Folded, the device still enumerates but the IMU interface stays asleep. The app must handle "device present, stream quiet" as a connection state.
- The HID interface is **single-process-claim**. Whoever opens the device first holds it. If Nebula is running, our app cannot open it. We do not negotiate — see §5.8.
- On the dev machine (macOS 26.3.1) hidapi opened the interfaces with **zero permission prompts**. This may not hold on a fresh user machine, but the dev-loop worry is gone.

**The Beam Pro 2.** The glasses have a single USB-C port, so they are either plugged into the Mac or into the Beam — not both. For this project the Mac path is glasses-direct. The Beam is out of scope.

## 4. System overview

```
+-------------------------------+         +----------------------------+
| macOS host (your app)         |  USB-C  | Xreal Air glasses          |
|                               | ------> |                            |
|  ar-drivers (patched: PID +   |---HID---|  IMU interface (iface 3)   |
|              mag parse)       |         |  Control interface (4)     |
|        |                      |         |                            |
|        v                      |         |                            |
|  fusion-ahrs (pure Rust) +    |         |                            |
|  MagCalibrator (our port)     |         |                            |
|   axis swap + iron calib +    |         |                            |
|   Madgwick -> quaternion      |         |                            |
|        |                      |         |                            |
|        v                      |         |                            |
|  Metal renderer  --DP-out---- |---DP--->|  3840x1080 SBS display     |
|  ScreenCaptureKit             |         |                            |
|  AppKit UI                    |         |                            |
+-------------------------------+         +----------------------------+
```

The app has eight subsystems: driver (§5.1), fusion (§5.2), capture (§5.3), rendering (§5.4), output (§5.5), window management (§5.6), persistence (§5.7), and conflict handling (§5.8).

## 5. Component design

### 5.1 IMU driver

POC 1 validated **`badicsalex/ar-drivers-rs`** as the working driver layer. With two local fixes (below), the crate opens the Air 2 Pro, streams raw accel + gyro + mag at ~1000 Hz, exposes the device's command surface (`set_display_mode`, `set_brightness`, etc.), and ran cleanly through a 5-minute exit-criterion test.

**Two patches needed on `ar-drivers` v0.4.3:**

1. **PID widening.** The crate hardcodes `PID = 0x0424` for the Nreal/Xreal Air variants with strict equality matching. This Air 2 Pro reports `PID = 0x0432`. Wire format is identical between the two; the fix is genuinely one line in `nreal_air.rs`. The right long-term form is an allowlist or product-string match. We'll submit an upstream PR; in the meantime we run our vendored fork.
2. **Magnetometer parse.** The crate has a `GlassesEvent::Magnetometer` variant defined but never emits it for Air-family devices — `parse_report` reads the accel block and stops. POC 1.5 patched this to also read the 12-byte mag block at offset 42 (using the "bizarre `i16`" decode from §3), scale by `mul/div`, and emit `GlassesEvent::Magnetometer` in raw device-frame values. **The axis swap is intentionally not applied in the driver** — it belongs to the fusion stage so we can debug axis-swap order without re-patching the driver. POC 1.5 confirmed this works at ~999.9 Hz.

**What the patched driver layer exposes:**

- `GlassesEvent::AccGyro { accelerometer, gyroscope, timestamp }` at ~1000 Hz on Air 2 Pro. Accel in m/s², gyro in rad/s.
- `GlassesEvent::Magnetometer { magnetometer, timestamp }` at the same rate after our patch. Raw device-frame values; any axis swap or calibration happens in the fusion stage (§5.2). POC 1.5 verified ~999.9 Hz, matching accgyro.
- `NrealAir::set_display_mode()` / `get_display_mode()` — toggles SBS 3D mode. This is how we drive the glasses without making the user press the side button.
- `NrealAir::set_brightness()` / `get_brightness()` — display brightness control.

**What the driver layer does NOT expose:**

- **No fused orientation quaternion.** Fusion is our problem (§5.2).
- No usable firmware version (the USB `bcdDevice` reads `1`, not meaningful versioning). If the UI wants to display "Firmware: x.y.z," we add it ourselves via a vendor HID command.
- **Bytes 54–127 of each IMU packet remain undecoded.** Probably temperature / status / checksum. Not blocking; future work if we ever need thermal compensation or checksum verification.

**Driver integration into the Swift app — decision made: Rust dylib + Swift FFI.** The driver, fusion, and angular-velocity getters are exposed through a four-function C API in `libxreal_imu.dylib` (built from the same `poc-rust-drivers` project that runs the CLI and helper binaries). Swift consumes it via a bridging header and links against the dylib bundled inside the `.app`. The C API:

```c
int xreal_init(void);                            // 0 ok, -1 already init, -2 glasses not found, -3 other
int xreal_get_orientation(float* out);           // 4 floats, WXYZ scalar-first
int xreal_get_angular_velocity(float* out);      // 3 floats, body-frame X/Y/Z in rad/s
int xreal_shutdown(void);                        // idempotent
```

POC 3A-Rust validated the API end-to-end in a Rust-side test bin. The Swift integration is POC 3A-Swift. Three implementation details worth preserving:

- **Gyro unit conversion at the fusion boundary.** `ar-drivers` emits gyro in rad/s; `fusion-ahrs` expects deg/s. The pipeline converts via `.to_degrees()` immediately before `Ahrs::update`. The FFI `xreal_get_angular_velocity` still returns rad/s (the conversion is internal to fusion only).
- **Dylib install_name is `@rpath/libxreal_imu.dylib`** (set via `build.rs` emitting a linker arg). Lets Xcode embed it relocatably inside the `.app` bundle's Frameworks directory.
- **One pipeline, two drivers.** The CLI (`xreal-imu-poc`) drives `FusionPipeline` synchronously on the main thread for its interactive UX (mag-span readout, adaptive settle, drift measurement). The library wraps the same `FusionPipeline` in a `Runner` that pumps it on a background thread and exposes only the latest quaternion / angular velocity through atomic state. Both paths compile the same fusion source.

Alternative shapes considered and rejected for now: XPC service (real Apple-style XPC needs an Objective-C glue layer to be callable from Rust; deferred to potential post-MVP refactor if process isolation is ever needed); Swift port of the driver (throws away the most-validated code in the project and we'd own the protocol parsing forever).

### 5.2 Sensor fusion, calibration, and prediction

Since the driver gives us raw IMU only, fusion is mandatory and on the critical path before any head-locked or world-locked rendering can work. POC 1.5 established the fusion stack end-to-end: `fusion-ahrs` v0.4.0 plus a small `MagCalibrator` port from the Linux reference driver, validated against measured drift on the actual hardware.

**Library: `fusion-ahrs` v0.4.0 (pure-Rust port of `xioTechnologies/Fusion`).** Validated against the hardware in POC 1.5. Provides axis remapping (`axes_swap(v, AxesAlignment::NxNzNy)` etc.), a Madgwick AHRS implementation with online gyro-bias estimation, and a batch-only magnetic calibration estimator. `cargo add fusion-ahrs` — no FFI, no C toolchain. MIT-licensed.

Empirical fallback ladder if `fusion-ahrs` ever breaks: `imu-fusion` → C-FFI crates (`fusion-imu`, `fusion-imu-sys`) → roll our own `bindgen` against `xioTechnologies/Fusion`. None of these have been needed.

**`fusion-ahrs` handles gyro bias internally — this is the load-bearing POC 1.5 finding.** The ~0.005 rad/s gyro bias measured in POC 1 naively integrates to ~1.5 rad of orientation error over 5 minutes. With the AHRS's online bias estimator running, measured peak drift over 5 minutes in the *worst* configuration (mag-off, no heading reference at all) is **0.29°**. The "manually-implemented bias compensator" line item earlier drafts had as a future task is dropped — `fusion-ahrs` already does it.

**Iron calibration is on us, but is post-MVP.** Fusion provides math to *apply* hard-iron offset and soft-iron matrix but doesn't estimate them online — the library's `calibrate_magnetic` is a batch *estimator* that takes a slice of samples, different shape from what we want at runtime. The Linux reference driver fills the runtime gap with a ~23-line C function (`iterate_iron_offset_estimation`) that maintains per-axis running min/max and derives parameters from them. POC 1.5 has a working Rust port as `MagCalibrator` that does both the online estimation and the trivial apply (center + per-axis divide) itself, never calling into `fusion-ahrs::calibrate_magnetic`.

Why post-MVP rather than mandatory: POC 1.5 measured drift in three configurations (mag-on-calibrated, mag-on-uncalibrated, mag-off) at rest. All three sit between 0.15° and 0.39° peak drift. Calibration doesn't measurably improve at-rest behavior on this hardware. Where it *may* matter — and POC 3 will tell us — is under sustained head rotation, where the AHRS uses mag for heading *recovery* rather than maintenance. Until POC 3 surfaces a concrete need, the app ships with `MagCalibrator` available in the codebase but no first-run "wave the glasses" calibration UX. Default behavior is mag-on-uncalibrated, which settles in ~3 seconds with no user interaction.

**Adaptive settle after warmup — POC 1.5 lesson worth preserving.** If the calibrator is warmed up with vigorous rotation, the AHRS doesn't immediately settle — its bias estimator and quaternion are still converging from the motion. Capturing a reference orientation before convergence produces meaningless drift numbers (POC 1.5's first run showed 178° peak drift and a 43° steady offset purely from this mistake). Wait until the quaternion is stable to within 0.1° over a 3-second window before treating its output as authoritative. ~28 seconds typical after vigorous warmup; ~3 seconds when nothing dramatic happened first. Relevant to any future calibration UI or measurement code, not to runtime steady-state behavior.

**Pipeline order, expressed in `fusion-ahrs` API names (validated end-to-end in POC 1.5):**

```
raw mag (i16-bizarre × 3, scaled by mul/div)
    -> axes_swap(NxNzNy)                  (pre-bias axis swap, see §3)
    -> MagCalibrator.update_and_apply()   (online min/max tracking + center/divide apply,
                                           bypassed in mag-on-uncalibrated mode)
    -> axes_swap(PzPxPy)                  (post-bias axis swap into body frame)
raw accel + gyro (i24 × 3, scaled by mul/div, already in body frame)
    -> Ahrs::update(gyro, accel, calibrated_mag, dt)
                                          (Madgwick AHRS + online gyro-bias estimation)
    -> orientation quaternion
```

The two axis swaps sandwich the calibration step because the iron model is estimated in the sensor's native frame, not the body frame. `dt` is derived from the IMU packet's device-time timestamp, not host wall clock.

**Calibration bypass for default operation.** Per the POC 1.5 finding, the default path drops `MagCalibrator.update_and_apply()` and passes axes-swapped raw mag straight to `axes_swap(PzPxPy)` → `Ahrs::update`. The `MagCalibrator` and pipeline support running with it enabled, but no MVP code path requires it.

**Why fusion matters (historical context for the architecture).** POC 1 measured a gyro bias of ~0.005 rad/s on the worst axis at rest. Naively integrated, that produces ~17° of orientation drift in 1 minute and ~86° in 5 minutes — visibly broken without correction. POC 1.5 confirmed that `fusion-ahrs`'s Madgwick implementation, with its built-in online bias estimator, brings 5-minute peak drift down to **0.29°** in the mag-off configuration. Accel provides the gravity reference for pitch/roll. Mag is available for yaw heading if we want it; at-rest measurements suggest the bias estimator on its own is enough for typical desktop-replacement use. POC 3 will tell us whether sustained head rotation changes that.

**Motion prediction.** The piece Nebula appears to skip. Between when an IMU sample is read and when the corresponding frame lights up the OLED is ~20–30 ms. At realistic head-turn rates that's several degrees of error, which reads as "the screen is sliding under me." Extrapolate orientation forward by the measured pipeline latency before rendering. Standard VR practice.

**Threading.** A 1 kHz IMU stream on the Swift main thread is the wrong shape. Architecture:

- **IMU thread**: dedicated, high QoS (`.userInteractive`), drains events from the driver layer at 1 kHz, runs Fusion's AHRS update, maintains the latest smoothed quaternion and angular velocity. Also runs the iron-calibration loop periodically (cheap; samples min/max).
- **Shared state**: atomic snapshot of the current orientation (single-producer, single-consumer; the render thread always wants the most recent value, not history).
- **Render thread**: runs at display refresh (60–120 Hz), snapshots the latest predicted orientation per frame, never touches the raw event stream.
- The main thread does UI only.

### 5.3 Display / window capture

(Unchanged — no POC has touched this yet.)

Use **ScreenCaptureKit** (macOS 12.3+). The relevant types:

- `SCShareableContent` — enumerates current displays, windows, applications.
- `SCContentFilter` — picks what to capture (per-window, per-app, per-display).
- `SCStream` + `SCStreamConfiguration` — streams `CMSampleBuffer`s into the renderer.
- `SCStreamOutput` callback — frames arrive here.

Architecture: each "floating screen" is backed by one `SCStream` configured with a per-window filter. Frames arrive as `IOSurface`-backed `CVPixelBuffer`s and become Metal textures directly without a CPU copy.

`SCStream` requests Screen Recording permission the first time it runs (`TCC` prompt). Plan for this in onboarding.

### 5.4 Metal rendering and stereo

The render scene is simple: textured quads in a 3D world, viewed from two virtual cameras.

- Scene graph: each captured window is a `WindowSurface { worldTransform, sizeInMeters, texture }`. Optional background environment.
- Two cameras: left and right, offset along the X axis by the user-configurable IPD (default ~63 mm).
- Camera orientation comes from the predicted head quaternion from §5.2.
- FOV / projection matches the Air's optical FOV (~46° diagonal, vendor-published; also calibratable against a known-size target).
- Render target: a single offscreen 3840×1080 texture. Left camera renders to the left half, right camera to the right half.
- Present that texture fullscreen on the external display that corresponds to the glasses.

Plain Metal with one render pass and two viewport rectangles is more direct than RealityKit and gives tight control over present-after-IMU-poll timing, which matters for §5.2's prediction.

### 5.5 Output to the glasses

The glasses appear to macOS as an external display. Detection logic:

- Query `NSScreen.screens` and `CGDisplayCopyDisplayMode`.
- Identify the glasses display by its EDID monitor name / vendor (via `IODisplay` ioregistry properties — `ar-drivers` already knows the right strings) or by a resolution heuristic (3840×1080 at 60–120 Hz). Resolution alone is unique enough in practice.
- Open a borderless `NSWindow` on that screen at its full bounds.
- Host a `CAMetalLayer` in it and present the stereo render target there.

**Enabling SBS 3D mode programmatically.** POC 1 confirmed `ar-drivers` exposes `set_display_mode()` on `NrealAir`. On app launch, we set the glasses to SBS 3D; on quit (or pause), we revert. The user never has to press the side button.

### 5.6 Window management and UI

This is the feature that fixes the second Nebula problem — the stacked horizontal layout.

- Every floating screen has a world-space pose (position + orientation) and a scale.
- "Place" gesture: hotkey grabs the screen, it follows your head until released.
- Lock modes:
  - **World-lock**: stays at its world pose. Default — most stable for reading.
  - **Head-lock**: fixed offset from the head. Useful for control panels.
  - **Smooth-follow**: head-lock with a low-pass filter, so the screen trails the head. For media that you want in front but not glued.
- "Recenter" hotkey: rebases the world frame to the current head yaw. With mag-corrected fusion this is a UX convenience, not a drift workaround — but users will still want it as a reset.
- "Layout": named set of screen placements, saved and reloaded.

The control UI is a regular AppKit/SwiftUI panel on the Mac's normal display — not in the glasses. Users configure layouts on their laptop screen and look through the glasses.

### 5.7 Persistence

Plist or JSON file in `~/Library/Application Support/<app>/layouts/`. Each layout stores window identity (app bundle ID + window title pattern), pose, scale, lock mode. On load, re-acquire windows via ScreenCaptureKit (matching on bundle ID + title) and re-position.

### 5.8 Conflict handling

Because the glasses' HID interface is single-process-claim, the app must handle the case where something else (typically Nebula) is already holding it.

- **On launch.** Try to open the device once. If it fails with "device busy" / "in use" / generic open error and the OS reports the device is present, surface an error UI: *"The glasses are in use by another app. Quit Xreal Nebula and try again."* Provide a retry button.
- **During runtime.** If `read_event()` errors with device-gone (Nebula started, lid closed, glasses folded), don't retry in a tight loop. Pause the renderer, show the same error UI, wait for user action.
- **We do not negotiate.** We never try to share the device or interrupt another holder. The user's mental model is "this app replaces Nebula," and the UX should reinforce that.

## 6. macOS APIs and frameworks (cheat sheet)

| Concern | API | Min macOS |
|---|---|---|
| USB HID I/O (if we port driver to Swift) | `IOHIDManager` (IOKit) | 10.5+ |
| USB HID I/O (if we keep Rust) | `ar-drivers-rs` via XPC | — |
| Sensor fusion + mag calibration | `fusion-ahrs` crate (pure-Rust port of `xioTechnologies/Fusion`) | — |
| Screen/window capture | `ScreenCaptureKit` | 12.3 |
| GPU rendering | `Metal` + `MetalKit` | 10.11+ |
| Display enumeration | `CoreGraphics` display services, `NSScreen` | 10.x |
| Window hosting | `AppKit` (`NSWindow`, `CAMetalLayer`) | 10.x |
| Permissions | Screen Recording (TCC) | 10.15+ |
| Async streams | Swift Concurrency / Combine | 12.0+ |

Target macOS 13.0 minimum (stable ScreenCaptureKit, modern Swift concurrency). Dev machine is macOS 26.3.1; that's the test target for the foreseeable future.

## 7. Phased roadmap

### Phase 0 — IMU bring-up — DONE (POC 1)

Validated. `ar-drivers-rs` with a one-line PID patch reads ~1000 Hz raw accel + gyro from Air 2 Pro on macOS 26. Exit criterion met. Full results in `POC1_HANDOFF.md`.

### Phase 0.5 — Mag parse + fusion + calibration + drift measurement (POC 1.5) — DONE

Validated. `ar-drivers` patched to emit mag events at ~999.9 Hz; `fusion-ahrs` v0.4.0 integrated; `MagCalibrator` ported from Linux reference into ~30 lines of Rust; end-to-end pipeline runs cleanly. Exit criterion met across all measured configurations with peak drift between 0.15° and 0.39° over 1- and 5-minute windows (target was < 2°).

Key empirical findings that changed the architecture:

- **`fusion-ahrs` handles gyro-bias estimation internally.** The "manual bias compensator" that earlier roadmap drafts had as future work is dropped — measured 5-minute drift in the worst configuration (mag-off, zero heading reference) is 0.29° peak. The AHRS already does what we'd need.
- **Iron calibration drops from MVP-required to post-MVP optional.** All three mag configurations (calibrated, uncalibrated, off) produce equivalent at-rest drift on this hardware. Default to mag-on-uncalibrated; revisit only if POC 3 surfaces sustained-rotation problems.
- **Wave-the-glasses calibration UX is therefore not on the MVP path.** Drops from Phase 5 scope.

Full results in `POC1_5_NOTES.md` (in the user's project, not in this outputs folder).

### Phase 1 — Stereo rendering on the glasses — DONE (POC 2)

Validated. Swift+Metal app (Xcode Game template, Metal Game Technology) opens a borderless fullscreen `NSWindow` on the glasses display, hosts an `MTKView`, and renders two white quads at IPD offset = 0 (each centered in its 1920-wide half of the 3840×1080 SBS framebuffer). Wearing the glasses with SBS engaged, the two quads fuse into a single floating white square, no double vision, no jitter. Exit criterion met.

**Findings worth carrying forward:**
- **SBS mode is engaged via the `+` button on the glasses.** Earlier notes assumed there was no SBS toggle on the Air 2 Pro hardware; that was wrong — the button just isn't labelled as such. For the real app we'll still want to call `set_display_mode(SBS)` via `ar-drivers` on launch (so users don't press buttons), but it's no longer blocking.
- **Default IPD offset = 0 produces clean fusion** at convergence-at-infinity for this user. The perceived square floats in space at a "far" apparent distance. The real app may want a slightly inward offset to bring the perceived screen closer (1–2 m apparent distance) for comfortable reading; tunable in Phase 4 / Phase 5.
- **Mild vergence-accommodation conflict** at infinity convergence — normal for all stereoscopic displays, brain adapts. Worth a wearing-it-for-an-hour comfort check in Phase 4.
- **macOS menu bar shows on the glasses display** by default. Hide via `NSApplication.shared.presentationOptions = .hideMenuBar` for the real app. Not blocking for POC 3.

Full details in `POC2_NOTES.md` (in the Swift project at `~/Documents/Projects/Personal/xreal-glass/poc-swift-display/XrealPOC2/`).

### Phase 2 — Head tracking integrated (POC 3)

Wire the Phase 0.5 fused quaternion into the Phase 1 cameras. Add motion prediction. Recenter hotkey.

Staged into four sub-POCs:

- **POC 3A — Integration plumbing — DONE.** Rust dylib + C API built and tested end-to-end. Xcode build phase, bridging header, Swift wrapper class, debug print all working — live quaternions stream to the console at 10 Hz and change visibly when the glasses move (POC 3A-Swift exit criterion met). Body-frame axes characterized (gx=pitch, gy=yaw, gz=roll) and per-axis sign convention documented in the C header (X and Y sign-inverted relative to RHR, Z conformant). The C header is a complete contract — POC 3B can rely on it without reading any notes file.
- **POC 3B — World-locked square — NEXT.** Replace POC 2's static two-quad SBS scene with a 3D scene: a square at fixed world position (~2 m forward), two cameras separated by IPD distance, both rotated by the head quaternion (with the documented X/Y sign inversions applied at the renderer). Exit when, wearing the glasses, the square stays put in space when the user turns their head. **This is the project's make-or-break test.** Also where the gyro unit fix actually matters (POC 1.5 numbers were at rest; sustained rotation is new territory). The renderer-side sign sanity check verifies that the documented inversions translate into correct visual behavior — if a head turn moves the square the wrong way around any axis, flip the corresponding component at the renderer.
- **POC 3C — Latency + motion prediction.** Measure end-to-end IMU-sample to frame-on-screen latency, add forward-extrapolation of the quaternion by that amount. Compare feel.
- **POC 3D — Sub-tests.** Sustained-rotation drift (mag-on-uncal vs re-enabled mag-on-cal — does it matter under motion?), and wearing-vs-desk drift (does body heat affect AHRS bias estimation noticeably?).

**Exit criterion (overall Phase 2):** rotate your head freely and the test rectangle stays world-locked with no perceptible shake at rest and no perceptible lag during fast motion. Comparison against Nebula should already feel clearly better.

### Phase 3 — Single live window

Replace the static test image with one live captured window via ScreenCaptureKit.

**Exit criterion:** Terminal scrolling appears as a floating, world-locked screen. Text at normal terminal size is readable without strain.

### Phase 4 — Multiple windows + management

Multiple `SCStream`s, multiple window surfaces. Implement place / lock / smooth-follow, hotkeys, recentering, layouts.

**Exit criterion:** ≥4 windows freely placed in space, layout saved, restart restores it. Usable for an hour of work.

### Phase 5 — Polish

Onboarding, permission handling, conflict-with-Nebula UI, brightness via HID command, fold/unfold handling, Apple-silicon build, signing, notarization.

**Removed from this phase per POC 1.5:** the first-run guided iron-calibration UI. Iron calibration is no longer on the MVP path (mag-on-uncalibrated gives equivalent at-rest drift). If POC 3 surfaces a sustained-rotation problem that calibration solves, this comes back as a Phase 5 item; otherwise it moves to Phase 6 as optional.

### Phase 6 — Optional / advanced

Curved screens (cylindrical UV grid), variable per-window depth, 3DoF cursor projection, true world anchoring (we already have mag-stable yaw; this would extend to anchoring layouts to specific physical orientations like "facing my desk").

## 8. Risk register

| Risk | Likelihood | Mitigation |
|---|---|---|
| Xreal firmware update changes the HID protocol | Low — Air line is mature | Track upstream `ar-drivers-rs`; community drivers catch it first |
| New Air 2 Pro firmware ships a different PID (e.g. 0x0433) | Medium | Move from constant PID match to allowlist / product-string match; file upstream PR |
| Drift under sustained head rotation is worse than at-rest drift | Unknown until POC 3 | POC 3 will measure; if real, re-enable `MagCalibrator` and revisit the warmup UX |
| 1 kHz IMU stream via FFI adds visible latency | Low | FFI dispatch is ~µs; measure end-to-end in POC 3C and revisit only if the perceptible-lag budget is exceeded |
| Renderer applies the documented sign convention incorrectly | Low | POC 3A sign closure fully documented per-axis RHR sign behavior in the C header. POC 3B's renderer code negates i and j (X, Y) of the quaternion before applying it as a Metal rotation, leaves k (Z) as-is. Visual sanity check confirms or refutes this per axis. |
| ScreenCaptureKit changes / restrictions | Very Low | Fall back to deprecated `CGWindowListCreateImage` |
| User has Nebula installed and it auto-launches | High (users come from Nebula) | Clear error UI on conflict; instructions to quit Nebula; offer to disable Nebula's launch agent (advanced) |
| macOS permission prompts on fresh user machines we didn't see on dev | Medium | Plan for Input Monitoring / Accessibility prompts in onboarding even though dev didn't hit them |
| App Store rejects HID device access | Possible if we tried | Distribute outside the App Store, signed and notarized, like BetterDisplay |
| `xioTechnologies/Fusion` license or maintenance changes | Very Low | MIT license is permissive; the library is small enough to vendor permanently if upstream goes quiet |
| Bytes 54–127 in IMU packet turn out to contain something we should be checking (e.g. checksum) | Low | Future work; the Linux driver runs fine without parsing them, so probably benign |

POC 1 + the mag investigation + POC 1.5 + POC 3A-Rust resolved these earlier risks:
- ~~Glasses' USB descriptors differ between models~~ — resolved: PID issue is firmware-revision-driven on this model alone, fixed with a one-line patch.
- ~~Latency too high to predict around~~ — IMU rate is ~999.9 Hz, way more than enough budget.
- ~~Sensor calibration requires user step~~ — accel/gyro factory cal measures 0.2% off gravity. Mag iron calibration is post-MVP (POC 1.5 showed at-rest doesn't need it).
- ~~Magnetic sensor drift causes permanent yaw wander~~ — resolved: AHRS bias estimator + optional mag give 0.29° peak drift over 5 minutes even with mag off.
- ~~Mag may be missing from hardware~~ — confirmed present, responsive, and parseable.
- ~~Gyro bias requires manual compensation~~ — resolved: `fusion-ahrs` does it internally.
- ~~Iron calibration warmup is a critical UX problem~~ — resolved by dropping it from the MVP path. May come back if POC 3 needs it.
- ~~Gyro unit mismatch (rad/s vs deg/s)~~ — resolved in POC 3A-Rust: `.to_degrees()` conversion before `Ahrs::update`. At-rest sanity verified; motion-sensitive validation happens in POC 3B.
- ~~Don't know which gyro index is which physical axis~~ — resolved in POC 3A: gx=pitch, gy=yaw, gz=roll, with strong dominance ratios (5.4× / 2.9× / 2.1×).
- ~~Sign handedness of the body-frame axes is unverified~~ — resolved in POC 3A sign closure: gx and gy are sign-inverted relative to RHR; gz is RHR-conformant. Documented in the C header with concrete motion examples.
- ~~Dylib install_name embeds absolute build path~~ — resolved in POC 3A: `build.rs` sets `@rpath/libxreal_imu.dylib`.

## 9. What to read first, in order

1. **`POC1_HANDOFF.md`, `POC1_NOTES.md`, `POC1_MAG_BYTES.md`, `POC1_MAG_FOLLOWUP.md`, `POC1_FUSION_LOOKUP.md`** in this folder, and **`POC1_5_NOTES.md`** in the user's project at `~/Documents/Projects/Personal/xreal-glass/poc-rust-drivers/` — measured behavior on our hardware end-to-end through fusion. ~50 min.
2. [`badicsalex/ar-drivers-rs`](https://github.com/badicsalex/ar-drivers-rs), especially `src/nreal_air.rs` — the working driver. ~45 min.
3. [`aubreyrjones/nrealAirLinuxDriver`](https://github.com/aubreyrjones/nrealAirLinuxDriver), specifically `interface_lib/src/device3.c` — the mag-rotation + calibration reference. ~1 hour. (Note: GitHub mirror of the GitLab original; raw URLs work, GitLab's renderer doesn't.)
4. [`fusion-ahrs` crate on crates.io](https://crates.io/crates/fusion-ahrs) and its source — the Rust port we'll actually use. ~30 min.
5. [`xioTechnologies/Fusion`](https://github.com/xioTechnologies/Fusion) — the upstream C library. Read README and `FusionRemap.h` to confirm semantics. ~30 min.
6. Sebastian Madgwick's original AHRS paper (10 pages, PDF) — algorithmic background. ~30 min.
7. [`shiptomorrow/bevy-xreal-ar-demo`](https://github.com/shiptomorrow/bevy-xreal-ar-demo) — minimal working renderer on Mac. ~30 min.
8. [`wheaney/breezy-desktop`](https://github.com/wheaney/breezy-desktop) — prior art for window placement UX. ~1 hour.
9. Apple's [ScreenCaptureKit sample](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos) — boilerplate. ~30 min.

## 10. Open questions

Carried into POC 3C / 3D and resolved-but-flagged-upstream:

- ~~**Body-frame to Metal camera-frame mapping.**~~ Resolved in POC 3B-renderer-fix: NED→Metal conjugation `simd_quatf(ix: 0.5, iy: 0.5, iz: -0.5, r: 0.5)` plus `ix` and `iy` negation on the relative quaternion produces correct visual behavior on all six rotations.
- **Upstream AHRS quaternion drift under motion.** `POC3B_RENDERER_FIX_NOTES.md` documents that the FFI quaternion drifts slowly (~0.05–0.10 in `ix`/`iy`/`iz` over a few seconds) even with the sensor reportedly motionless, contradicting the C header's "converges to identity" / stability claim. This is upstream of the renderer. POC 3C (motion prediction) is the first attempt to mitigate; POC 3-RE (Mac Nebula reverse-engineering) is the conditional fallback if 3C doesn't address it.
- **Mac Nebula reverse-engineering as a research path.** The deprecated `Nebula.app` on macOS is Xreal's only Mac-native reference implementation — same platform, same APIs, same hardware. Reverse-engineering it (read-only static analysis: `otool`, `strings`, `class-dump`, possibly Hopper/Ghidra) could reveal fusion parameters, filter choices, motion prediction, calibration approach, and other engineering decisions we'd otherwise have to guess at. Tracked as POC 3-RE, conditional on whether POC 3C resolves the perceived-drift issue.
- **Drift under sustained head rotation.** POC 1.5 measured at-rest drift only. POC 3D scenario: head turning, then settling, over several minutes. Mag-on-uncal vs mag-on-cal may diverge once the AHRS uses mag for heading *recovery* rather than maintenance. If diverges, iron calibration comes back onto the MVP path.
- **Drift while wearing the glasses.** Body heat changes gyro bias drift over time and the AHRS bias estimator may need longer to track it. POC 3D measures.
- **Unmeasured 5-min mag-on-calibrated baseline.** Extrapolating from POC 1.5's 60-second result (0.15° peak), it would pass the 2° target comfortably. Re-run if POC 3D's results make the comparison meaningful.
- **Folded-state and hot-plug behavior.** Test fold-while-running, sleep/wake, disconnect/reconnect during POC 3 or Phase 5.
- **Permission prompts on fresh machines.** May appear on a non-dev user's Mac even though they didn't on this one. Test on a clean install.
- **Approach B / C as a hedge.** We haven't tested `punk-kaos/xrealmacdriver` or `adidoes/xrealair-sdk-macos`. No reason to revisit unless Approach A breaks on a future firmware.
- **Bytes 54–127 of the IMU packet.** Defer until we have a reason to care (thermal compensation, integrity checks).
- **`nalgebra` version split.** `ar-drivers` is on 0.32, `fusion-ahrs` requires 0.34. POC 1.5 bridged manually with a `.x/.y/.z` cross-construct. Harmless for now; if we add more `nalgebra`-using crates, prefer 0.34 to keep one canonical type.
- **Upstream contributions still pending.** PID widening in `badicsalex/ar-drivers-rs` and mag-emit patch. Both are small, both are useful for the ecosystem.
