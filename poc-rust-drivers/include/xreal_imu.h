/*
 * xreal_imu.h — C API for libxreal_imu.dylib
 *
 * This library opens a connected Xreal Air 2 Pro (or compatible nreal_air
 * device), runs a background thread that pulls IMU samples at ~1 kHz and
 * feeds them through a fusion-ahrs AHRS, and exposes the most recent fused
 * orientation + raw gyroscope reading via the four functions below.
 *
 * The orientation and angular-velocity getters intentionally live in
 * DIFFERENT coordinate frames. Read the conventions section carefully —
 * this is documentation hazard that the previous header glossed over.
 *
 * Conventions
 * -----------
 *
 * Quaternion order: WXYZ (scalar-first). out[0]=w, out[1]=x, out[2]=y,
 * out[3]=z. This matches fusion-ahrs's documented native order — no
 * conversion happens between the AHRS output and this API.
 *
 * Quaternion frame: body-to-NED rotation.
 *
 *   The AHRS runs in NED (North-East-Down) convention, matching the
 *   Linux reference driver (aubreyrjones/nrealAirLinuxDriver,
 *   interface_lib/src/device3.c). The gyro/accel/mag samples handed to
 *   the AHRS go through a two-stage axis pipeline:
 *
 *     1. ar-drivers' nreal_air parser remaps raw chip axes to a Y-up
 *        body frame: (rx, ry, rz) → (-rx, +rz, +ry). See
 *        vendor/ar-drivers/src/nreal_air.rs:363-382.
 *     2. Our FusionPipeline applies an additional `NzPxNy` axis_swap
 *        on gyro and accel: (x, y, z) → (-z, x, -y). See
 *        src/fusion.rs::update_acc_gyro.
 *
 *   The composition of (1) + (2) is (rx, ry, rz) → (-ry, -rx, -rz),
 *   which is what the Linux driver also produces (via its pre/post
 *   swap pair). At rest the AHRS therefore sees accel = (0, 0, -g),
 *   which is exactly the NED convention's expectation, and the
 *   quaternion converges to identity (w≈1, x≈0, y≈0, z≈0).
 *
 *   The mag pipeline (src/fusion.rs::apply_mag) applies its own
 *   `NxNzNy → calibrate → PzPxPy` pair which composes to
 *   (mx, my, mz) → (-my, -mx, -mz) — equivalent to Linux's mag
 *   transform and consistent with the gyro/accel NED-aligned frame
 *   (so mag, gyro, and accel all reach the AHRS in one common frame).
 *
 *   So: the output quaternion is a body-to-NED rotation. Its vector
 *   components q.i / q.j / q.k correspond to the NED earth frame's
 *   axes — q.i ≈ North, q.j ≈ East, q.k ≈ Down — NOT the temple /
 *   vertical / lens-normal body axes the angular-velocity FFI uses.
 *
 *   Identity at rest means: the body's "as worn at AHRS convergence"
 *   orientation IS the NED world frame at that moment. After mag has
 *   converged, "North" is true magnetic north; before mag converges
 *   (or in mag-off mode) "North" is whatever direction the lenses
 *   pointed at AHRS startup.
 *
 *   Renderer math: a Y-up Z-forward renderer can either
 *     (a) apply a fixed rotation that remaps NED to its native frame
 *         when consuming the quaternion, or
 *     (b) consume the quaternion directly and treat the AHRS's
 *         "north" as whatever direction the user happened to be
 *         facing at convergence.
 *   Either is internally consistent — pick one. The previous POC's
 *   cyclic (i,j,k) → (j,k,i) permutation and 90°-rest-offset workaround
 *   are no longer needed and should be removed.
 *
 * Angular velocity frame (DIFFERENT from the quaternion frame):
 *
 *   Units: radians per second. Body-frame X/Y/Z as produced by the
 *   ar-drivers nreal_air parser — i.e., pre-NED-swap, in the Y-up
 *   body frame, NOT in the NED frame the quaternion lives in. This
 *   keeps the angular-velocity contract from POC 3A unchanged.
 *
 *   Body frame for angular velocity (as worn):
 *     +X = across the temples, user-left → user-right
 *     +Y = vertical, floor → ceiling
 *     +Z = lens-normal, user-back → user-front (out the front of the lenses)
 *
 *   Gyro index → physical rotation axis (from POC 3A axis
 *   characterisation, mean-|gyro| dominance over the rotation window):
 *     gyro[0] / gx = pitch axis (rotation about +X), dominance ratio 5.4×
 *     gyro[1] / gy = yaw   axis (rotation about +Y), dominance ratio 2.9×
 *     gyro[2] / gz = roll  axis (rotation about +Z), dominance ratio 2.1×
 *
 *   Per-axis sign convention relative to right-hand rule (empirical,
 *   from the POC 3A sign-handedness experiment):
 *
 *     gx (pitch):  a right-hand-rule positive rotation about body +X
 *                  (pitch nose-down if worn — top of frame tipping
 *                  forward, lenses rotating toward the floor) produces
 *                  gx < 0. gx is SIGN-INVERTED relative to RHR about +X.
 *
 *     gy (yaw):    a right-hand-rule positive rotation about body +Y
 *                  (head turning to the user's right when worn — lenses
 *                  rotating from forward toward the right temple)
 *                  produces gy < 0. gy is SIGN-INVERTED relative to RHR
 *                  about +Y.
 *
 *     gz (roll):   a right-hand-rule positive rotation about body +Z
 *                  (head tilting onto the user's LEFT shoulder when
 *                  worn — right temple lifting up, left temple dropping
 *                  down) produces gz > 0. gz IS RHR-CONFORMANT about +Z.
 *
 *   Summary: the angular velocity is RHR-conformant on Z only; X and Y
 *   are sign-inverted relative to RHR. This is a property of the
 *   ar-drivers nreal_air parser's raw-to-body remap (one axis negated,
 *   two swapped; see vendor/ar-drivers/src/nreal_air.rs:363-368), not
 *   of the body-frame definition itself.
 *
 * Why two frames? The AHRS quaternion is most useful to consumers when
 * it represents a physically meaningful rotation (body-to-NED, identity
 * at rest, matches the proven Linux reference driver's behaviour). The
 * angular velocity is most useful when it preserves a per-axis mapping
 * to lens-relative pitch / yaw / roll — i.e., gx is pitch-rate, gy is
 * yaw-rate, gz is roll-rate, in a frame whose orientation is well-defined
 * by "as the user wears them". Bridging the two in the FFI would erase
 * one of those properties. Callers that need both axes-aligned should
 * pick one frame and transform the other end client-side.
 *
 * Return codes
 * ------------
 *
 *    0  success
 *   -1  not initialised (or, for xreal_init, already initialised)
 *   -2  glasses not found (xreal_init only)
 *   -3  generic error, including null pointer args and panics caught at
 *       the FFI boundary
 *   -4  no samples received yet — call again in a few ms
 *
 * Thread-safety
 * -------------
 *
 * The two getters (xreal_get_orientation, xreal_get_angular_velocity) are
 * safe to call concurrently with each other and with each other from any
 * thread; they take a short internal lock.
 *
 * xreal_init and xreal_shutdown are NOT thread-safe with respect to each
 * other or to the getters: do not call init/shutdown from one thread while
 * another thread is reading. The intended usage is init once at startup,
 * poll the getters from your render loop, shutdown once at teardown.
 *
 * xreal_shutdown is idempotent — calling it more than once is harmless.
 */

#ifndef XREAL_IMU_H
#define XREAL_IMU_H

#ifdef __cplusplus
extern "C" {
#endif

/* Initialise: open glasses, start the IMU + fusion thread.
 * Returns 0 on success, -1 if already initialised, -2 if glasses not
 * found, -3 for any other error. */
int xreal_init(void);

/* Write the latest fused orientation quaternion as 4 floats to `out`,
 * in WXYZ order. Returns 0 on success, -1 if not initialised, -3 on
 * null pointer, -4 if no samples received yet. */
int xreal_get_orientation(float *out);

/* Write the latest angular velocity in rad/s as 3 floats (x, y, z) to
 * `out`. Returns 0 on success, -1 if not initialised, -3 on null
 * pointer, -4 if no samples received yet. */
int xreal_get_angular_velocity(float *out);

/* Set the glasses' display mode over the MCU control channel.
 *   mode = 0 → 2D    (1920x1080)
 *   mode = 1 → SBS 3D (3840x1080)
 * Returns 0 on success, -1 if not initialised, -3 on unknown mode,
 * hardware error, or panic. The call blocks until the IMU thread has
 * issued the command (worst case ~250 ms, the IMU read timeout). */
int xreal_set_display_mode(int mode);

/* Stop the IMU thread and close the glasses. Idempotent; always returns
 * 0 except on internal panic (-3). */
int xreal_shutdown(void);

#ifdef __cplusplus
}
#endif

#endif /* XREAL_IMU_H */
