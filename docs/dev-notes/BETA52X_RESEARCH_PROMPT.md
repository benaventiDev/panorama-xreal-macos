# Beta 5.2x-R — Lean Parallax Deep-Research Investigation
## Prompt for a NEW Claude Code session — MODEL: OPUS
## Paste this whole file. Subagents do the reading; report is the deliverable.

You are running a DEEP RESEARCH session, not a coding session. Fan out
parallel subagents (Agent tool, with WebSearch + WebFetch) across the search
angles below, fetch and read primary sources, adversarially verify the
load-bearing claims, and synthesize a cited, decision-ready report. Write it
to `poc-swift-display/XrealPOC2/XrealPOC2/BETA52XR_RESEARCH_REPORT.md`.

---

## The research question (full brief)

Feasibility investigation: estimating transient head TRANSLATION (seated
lean, ±10–30 cm forward/back, 1–3 second maneuvers) using ONLY a
head-mounted IMU, for a "lean parallax" feature on 3DoF AR glasses (XREAL
Air 2 Pro — no camera on the glasses, no lighthouse/base station). Goal:
virtual monitors rendered ~2 m away should appear fixed in space when the
user leans in/out; the illusion may be bounded (±30 cm) and decaying
(re-zeroes when still) — this is NOT full 6DoF or walking-scale tracking.

Available signals: 3-axis accelerometer + 3-axis gyroscope at ~1 kHz (fused
by a Madgwick-style AHRS giving orientation + gravity-removed earth-frame
linear acceleration; at-rest residual bias ~0.1–0.3 m/s² from ~1° attitude
error), an unused magnetometer, and — separate host device — the Mac the
glasses are plugged into, which has a webcam (user sits in front of it; may
sometimes be in clamshell mode). Compute is not a constraint (desktop Mac,
Apple Silicon).

What we already tried (2026-07-16 session, ~15 iteration rounds; naive
double integration + damage control — see branch `beta-5.2x-lean-parallax`,
`BETA52X_NOTES.md`, `LeanEstimator.swift`): bias EMA learned at rest,
per-axis accel deadband, ZUPT (zero-velocity update, 0.35 s dwell), velocity
expiry when accel is silent, rotation gating, neck model (eye = R·arm),
spring-to-neutral while still. Result: fast/brisk leans track recognizably
(integrated position readout matches user's real movement, noise ±2 cm at
rest — user-validated in-glasses), but gentle decelerations fall below
usable thresholds causing phantom glide, slow leans are invisible by design,
and distance under-reports due to damping. The user experience "monitor
feels fixed in space" was not achieved yet.

## Research questions — one parallel subagent per numbered angle

1. Prior art for EXACTLY this: IMU-only translational head tracking /
   positional parallax on 3DoF HMDs. Did any shipped product do more than a
   neck model (Oculus DK1/Go, Gear VR, Daydream, Cardboard)? Any published
   attempt at accelerometer-based lean/parallax on 3DoF glasses (XREAL
   Nebula, Rokid, Viture ecosystems, open-source drivers like Breezy
   Desktop / XRLinuxDriver community, ar-drivers-rs)?

2. State of the art in short-horizon inertial odometry: classical
   (ZUPT/ZUPH pedestrian dead reckoning, Kalman/EKF error-state formulations
   with stillness updates) AND learned (RoNIN, TLIO, IDOL, IMUNet and
   successors — what positional error do they achieve over 1–3 second
   windows, and do any target head-mounted IMUs or seated/lean motion rather
   than walking?). Key number we need: achievable RMS position error over a
   1–3 s, 20–30 cm maneuver with consumer-grade MEMS IMU — is "feels
   anchored" (roughly <3–5 cm error during the maneuver) plausible?

3. Domain-constrained approaches: seated head motion is heavily constrained
   (torso pivot + neck pivot, mostly sagittal plane). Any literature on
   exploiting biomechanical motion models / motion priors for head
   translation from IMU (e.g., inverted-pendulum torso models, learned
   seated-motion priors)? This could beat generic inertial odometry for our
   case.

4. Hybrid with the Mac webcam: state of webcam head-tracking (e.g.,
   opentrack/AITrack-style 6DoF face tracking, Apple's Vision framework
   face/head pose, MediaPipe) — latency, depth (z-axis) accuracy at desk
   distance (50–90 cm), robustness while wearing chunky AR glasses that
   occlude the eyes, and IMU+webcam fusion precedent (camera for
   low-frequency position, IMU for high-frequency). Is this the
   pragmatically superior architecture? Note the clamshell caveat (lid
   closed = no webcam).

5. Verdict and recommendation: rank the 2–4 most promising concrete
   approaches by expected quality and implementation effort for our stack
   (Rust driver with 1 kHz IMU access + Swift/Metal renderer at 60 Hz on
   macOS; currently integrating at 60 Hz in Swift — moving to 1 kHz
   integration in Rust is easy if it matters). For each: expected accuracy
   over our specific maneuver, failure modes, and a one-paragraph
   implementation sketch. Finally, answer plainly: is IMU-only worth further
   effort, or is it a known dead end below research-lab quality — and if so,
   what is the best-known alternative for our exact setup? Note the fallback
   position: the exit rule for this experiment says "documented
   infeasibility" is an acceptable outcome; the investigation should be
   honest, not optimistic.

(Consider a 6th angle if capacity allows — the perceptual bar: detection
thresholds for virtual-scene instability during head translation; whether
under-responding (gain < 1) is less objectionable than lag or wrong
direction; comfort implications of imperfect parallax vs none. This decides
how good is "good enough".)

## Method requirements (the "deep research" discipline)

- Decompose → parallel search: one subagent per angle, each using multiple
  query phrasings (academic terms, product names, GitHub/forum language).
- Fetch: subagents must FETCH and read the top sources (papers, GitHub
  issues/code, official docs) — no reporting from search snippets alone.
  Prefer primary sources over blog rehashes.
- Extract falsifiable claims with URL + quote + importance rating.
- Adversarial verification: for each load-bearing claim (SOTA accuracy
  numbers, "product X did/didn't ship lean parallax", webcam z-accuracy
  figures), spawn verifier subagents that try to REFUTE the claim from the
  cited source and independent searching before it may appear in the
  verdict. Report which claims died in verification.
- Negative results ("nobody has done this") are findings — state how
  thoroughly the absence was searched before concluding it.

## Deliverable — BETA52XR_RESEARCH_REPORT.md

1. EXECUTIVE VERDICT — the plain answer to question 5, first.
2. What the field knows — findings per angle, verified vs hedged clearly
   distinguished, URLs cited inline.
3. RANKED APPROACHES — as specified in question 5.
4. RECOMMENDATION — what to do next session; what to abandon; what the
   verdict means for the existing `beta-5.2x-lean-parallax` branch (merge
   toggle-off, keep behind build flag, or discard — the plan's exit rule is
   binding: a documented "not worth it" is a PASSING outcome).

When done: add a one-line pointer to the report in
`planning/xreal-mac-app-pocs.md` §5.2-experimental. Do NOT modify feature
code in this session. User approval before any commit, as always.
