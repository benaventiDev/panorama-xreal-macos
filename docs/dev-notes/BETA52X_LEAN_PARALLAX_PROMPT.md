# Beta 5.2-experimental — Lean parallax (pseudo-6DoF from the accelerometer)
# Prompt for Xcode Claude Code Extension
# MODEL: FABLE — genuine research unknown (algorithm experimentation with a
# real possibility of failure), per the model-selection ground rule. This is
# an EXPERIMENT: "discard with documented reasons" is a fully successful
# outcome.
# PRECONDITION (relaxed 2026-07-13, user reordered): 4J-4 committed+merged
# (the distance session's gate 0 does this) and Beta 5.2a (distance control)
# merged — lean composes on top of per-monitor depth. Beta 5.0's logging is
# NOT available yet; use the existing pocLog family for tuning telemetry.

Paste into the Claude Code extension in Xcode (NOT the desktop app).
Project root: `<repo-root>/`
(folder names may be panorama-app / panorama-drivers after 5.0's renames —
adapt paths).

READ FIRST: `planning/xreal-mac-app-pocs.md` §5.2-experimental (the design
box + exit rule), `poc-rust-drivers`(or renamed)`/src/fusion.rs` (AHRS
setup), the FFI header, and `BETA50_NOTES.md` (new logging scheme — use it
for all tuning telemetry).

## Goal (user's words)

"If I set the distance to 15 and I move my head backward the distance
increases maybe 16, or move my face forward maybe 14 — like a monitor fixed
in a place in space that doesn't move with me."

Hardware truth: Air 2 Pro is 3DoF. True position is impossible; the target
is a bounded, decaying LEAN illusion for transient forward/back (and small
lateral) head translation. Not walking, not sustained displacement.

## Phase 1 — Rust: expose linear acceleration

fusion-ahrs (xioTechnologies port) can provide earth-frame linear/earth
acceleration (gravity removed). Expose it: extend the snapshot and add a
combined getter (`xreal_get_pose` — quat + angular velocity + linear accel
+ device timestamp in ONE lock acquisition; this also finally implements
audit M2's atomic-pair recommendation). Keep the old getters for
compatibility. Frame conventions documented in the header — follow the
existing NzPxNy notes exactly; a frame mistake here will masquerade as
tuning failure forever.

## Phase 2 — Swift: lean estimator

- Leaky double integration in world frame: accel → velocity (with strong
  damping) → position offset (with spring-to-neutral). Clamp offset (start
  ±0.3 m). All constants tunable at runtime (debug keys or Settings sliders
  — tuning IS the experiment).
- **The two artifacts that will actually decide this experiment:**
  1. **Rotation-induced acceleration.** The IMU sits ~8–10 cm off the neck's
     rotation axis; every head TURN produces real accelerations
     (tangential + centripetal) that are NOT translation. Untreated, pure
     rotation reads as lean → the swim that would kill the feature.
     Mitigations to try in order: (a) suppress/attenuate integration while
     |angular velocity| exceeds a threshold; (b) subtract the predicted
     rotational component using ω, ω̇ and an estimated lever arm (make the
     arm length a tunable); (c) both.
  2. **Bias residual.** Any small gravity-removal error integrates
     quadratically. The spring-to-neutral bounds it; log the raw
     accel bias at rest so tuning is informed, not blind.
- Apply the offset as an eye/view translation in the renderer (monitors are
  world-anchored; the head moves relative to them). Compose with the
  existing prediction pipeline; do NOT feed position into the AHRS.
- Off by default; toggle in menu-bar + Settings (Tracking tab); instantly
  revertible mid-wear (this matters for A/B judgment).

## Wear-test protocol (user is the instrument, A/B against off)

1. Lean in ~20 cm toward a monitor, hold 2 s, lean back. Expect: text gets
   closer/larger, settles without drifting, returns cleanly.
2. Pure head rotations (yaw sweeps, pitch nods) with NO translation. Expect:
   ZERO apparent monitor movement. This is the kill criterion — any visible
   swim during pure rotation and the current mitigation isn't enough.
3. Sit-back-and-work for 5+ min normal use. Expect: no slow position creep
   (spring handles residuals invisibly).
4. Deliberate abuse: chair scoot, stand up. Expect: clamps + decay keep the
   world from breaking; recovery within a couple of seconds.
5. User verdict: KEEP (default off, toggle exposed) / KEEP-TUNING (another
   session) / DISCARD.

## Exit rule (from the plan — binding)

If it swims and tuning within this session can't fix it: set the toggle
permanently off (or remove the UI, keep the code behind a build flag),
write down exactly what was tried, which artifact dominated, and what
hardware would be needed to do it right. That outcome is a PASS for this
session — the question was "is it worth it," and "no, and here's why" is
an answer. Do not burn more than the session fighting physics.

## Wrap-up

`BETA52X_NOTES.md`: FFI additions, estimator design + final constants,
per-protocol-step results with user quotes, verdict, and (if discarded)
the definitive why-not. Merge only what the verdict justifies (an FFI
pose getter is worth keeping regardless — audit M2). User approval as
always.
