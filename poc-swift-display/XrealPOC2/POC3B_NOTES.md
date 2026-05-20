# POC 3B — World-locked square

## Setup
- macOS, Swift, Metal (Xcode project XrealPOC2)
- Project state before POC 3B: static SBS scene with two NDC-space white quads
  (POC 2) + XrealIMU Swift FFI wrapper with quaternion/angular-velocity polling
  at 10 Hz (POC 3A)

## Implementation

### Step 1: Static 3D scene
- **World setup**: Right-handed, +X right, +Y up, +Z toward viewer. 1 unit = 1 meter.
- **Quad**: 0.5 m × 0.5 m (±0.25 m) centered at (0, 0, -2) in world space.
  6 vertices (two triangles), counter-clockwise winding, stored as `SIMD4<Float>`
  (float4 in Metal with w=1).
- **Cameras**: Left eye at (-0.0315, 0, 0), right eye at (+0.0315, 0, 0).
  IPD = 63 mm (adjustable ±1 mm with arrow keys / `[` `]`).
- **FOV**: 22° vertical, aspect 1920/1080 ≈ 1.778. Near = 0.1 m, far = 100 m.
- **Perspective matrix**: Metal-convention with NDC z ∈ [0, 1].
  `zScale = far / (near - far)`, clip.w = -z.
- **Shader changes**: Vertex shader now takes `constant float4 *positions [[buffer(0)]]`
  and `constant float4x4 &mvp [[buffer(1)]]`. Outputs `mvp * position`.
  Fragment shader unchanged (constant white).
- **Render**: Single render pass, two viewports (left 0..1920, right 1920..3840),
  two draw calls with per-eye MVP via `setVertexBytes`.

### Step 2: Quaternion → camera rotation
- Each frame in `draw(in:)`, reads `imu?.latestQuaternion()`.
- **AHRS axis permutation**: The AHRS internal axis convention doesn't match
  body-frame labels in the C header. Empirically determined permutation:
  `simd_quatf(ix: q.imag.y, iy: q.imag.z, iz: q.imag.x, r: q.real)` — i.e.
  `(x,y,z) → (y,z,x)`.
- **AHRS warmup**: First ~2 seconds of quaternion readings are inaccurate
  (filter convergence). Solved with a warmup period that continuously updates
  the reference quaternion before tracking begins.
- Builds 4×4 rotation matrix via Euler angle decomposition (see Step 3).
- Per-eye view matrix: `inverse(headRotation) * translate(eyeOffset)`.
- MVP = projection × view (model is identity).
- IMU instance created in AppDelegate, passed to Renderer via
  `GameViewController.renderer.imu = imu` after both are initialized.

### Step 3: Euler angle decomposition for per-axis control
- Direct quaternion component manipulation (sign negation) doesn't cleanly
  isolate or flip individual axes — negating one component before the non-linear
  relative quaternion multiplication produces unexpected cross-axis effects.
- **Solution**: Decompose relative rotation into Euler angles (YXZ intrinsic order:
  R = Rz(roll) × Rx(pitch) × Ry(yaw)), apply per-axis signs and isolation in
  Euler space, then rebuild the rotation matrix.
- `extractEulerAngles()`: pitch = asin(m[1][2]), yaw = atan2(-m[0][2], m[2][2]),
  roll = atan2(-m[1][0], m[1][1]).
- `matrixFromEuler()`: Recomposes the full rotation from (pitch, yaw, roll).
- Keyboard controls: 0–3 select axis mode (all/pitch/yaw/roll), X/Y/Z flip
  per-axis sign.

### Step 4: Per-axis sign sanity check
- **Pitch** (mode 1, tilt head up/down): ✅ Works. Sign = +1.
- **Yaw** (mode 2, turn head left/right): ✅ Immediate tracking works. Sign = +1.
  Slow drift back toward center detected — see Surprises below.
- **Roll** (mode 3, tilt head to shoulder): ✅ Works perfectly. Sign = +1.
- **All confirmed signs**: pitch = +1, yaw = +1, roll = +1 (no flips needed).

### Step 5: Full world-lock test (mode 0, all axes)
- Square stays put for yaw? ✅ (immediate response correct, slow drift present)
- Square stays put for pitch? ✅
- Square stays put for roll? ✅
- Drift over 10 s at rest? Yaw drifts slowly — see Surprises.
- Perceptible lag during smooth turns? No noticeable lag.

### Step 6: Recenter
- Hotkey: `R` (keyCode 15)
- Stores the current corrected quaternion as `referenceQuaternion`.
- Each frame computes `corrected * inverse(reference)` to get relative rotation.
- Recenters the "zero" heading to whatever direction the user is looking.

## Surprises

### Yaw drift (CRITICAL — for main session)
- **Observation**: After a quick head turn left/right, the square initially stays
  locked correctly, but then slowly drifts back toward center over several seconds.
  Pitch and roll show no drift.
- **Root cause**: The Rust AHRS fusion code (`libxreal_imu.dylib`) appears to not
  properly integrate the magnetometer into the sensor fusion. Without magnetometer
  correction, gyroscope-only yaw has no absolute reference and drifts.
- **Key fact**: The Xreal Air 2 Pro glasses **DO have a magnetometer**. The sensor
  is present in hardware. The issue is in the Rust AHRS code — likely the
  magnetometer data is either not being read, not being passed to the AHRS filter,
  or the filter's magnetometer integration is misconfigured.
- **Impact**: POC 3B world-lock works for short durations but yaw drifts over time.
  This is acceptable for the POC but must be fixed in the Rust AHRS code for
  production use.
- **Action item for main session**: Investigate the Rust AHRS code to ensure the
  magnetometer is properly read from the USB HID reports and integrated into the
  AHRS filter (e.g., Madgwick or Mahony). The magnetometer provides the absolute
  heading reference that prevents yaw drift.

### AHRS axis convention mismatch
- The C header documents body frame as +X right, +Y up, +Z forward, but the AHRS
  internal quaternion components don't follow this labeling directly. The empirically
  determined permutation `(x,y,z) → (y,z,x)` was needed. This should be documented
  in the Rust AHRS code or corrected at the source.

### AHRS warmup period
- The AHRS filter takes ~2 seconds to converge from its initial state. During this
  time, quaternion readings change rapidly even when the glasses are stationary.
  The 2-second warmup window (continuously updating the reference quaternion) handles
  this cleanly.

## Keyboard controls reference
| Key | Action |
|-----|--------|
| 0 | All axes mode |
| 1 | Pitch only mode |
| 2 | Yaw only mode |
| 3 | Roll only mode |
| X | Flip pitch sign |
| Y | Flip yaw sign |
| Z | Flip roll sign |
| R | Recenter head tracking |
| ←/[ | Decrease IPD by 1 mm |
| →/] | Increase IPD by 1 mm |
| Esc | Quit |

## Open questions for POC 3C / 3D
- Fix yaw drift by integrating magnetometer in Rust AHRS code
- Determine if the axis permutation `(y,z,x)` should be fixed in the Rust AHRS
  code or kept as a Swift-side correction
- Consider increasing IMU polling rate beyond 10 Hz for smoother tracking
- Test with moving content (video, text) instead of static white square
