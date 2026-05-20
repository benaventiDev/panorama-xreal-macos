# POC 3 — mag-off wear-test

## Setup

- Mac, glasses, and project state are the same as the POC 3C
  wear-test session (see `POC3C_NOTES.md` "Setup"). Air 2 Pro at
  3840×1080 / 60 Hz; renderer unchanged from POC 3C.
- Rust dylib was rebuilt in the prior Rust session with
  `MagMode::Off` (no magnetometer fed to the AHRS). Xcode's Run
  Script build phase picked it up on Cmd+R and copied the new
  `libxreal_imu.dylib` into the .app's Frameworks dir.
- Calibration time to first reference capture: **2.4 s** (from the
  console line `Calibration complete after 2.4 s — reference
  captured`). For reference, POC 3C calibrated in 2.8 s; the small
  difference is well within run-to-run noise.
- Gyro residuals at rest were ~1e-3 rad/s (visible in the
  pre-calibration `ω=[…]` prints), i.e. the gyro stream looked
  identical to mag-on. So the change really is only in what the
  AHRS update step is consuming, not in the input pipeline.

### False start

The first Cmd+R appeared to panic in `ar-drivers/nreal_air.rs:281`
with `unwrap()` on `Err([0])`, surfacing to Swift as
`otherError(-3)` and leaving the renderer with `imu=nil` forever.
Root cause was operator error — a prior run of the app was still
holding the IMU device handle, so the new launch couldn't claim
it. Killing the stale process and re-running Cmd+R initialised
cleanly. Not a bug in the new dylib; flagging here only so a
future run with the same panic signature isn't mis-attributed to
`MagMode::Off`.

## POC 3C baseline ratings recalled

From `POC3C_NOTES.md` test-results table — the baseline this
session compares against:

| Motion | POC 3C rating |
|--------|---------------|
| Quick scanning yaw | 1.5 |
| Slow pitch sweep | 2 (initial motion locked; mild CW/CCW roll bleed) |
| Moderate yaw + return | 3.5 — initial ~1.5, **square drifts toward FoV center over ~2 s after settling** |

The 2-second drift-toward-center on moderate yaw hold was the
headline thing this mag-off run was designed to test.

## Moderate yaw + hold observation (the headline test)

User's verbatim response:

> "yes it remains locked and the drift problem is gone it works now."

i.e. with the head turned ~30° left and held for 10 s, the square
stayed where it was put. No drift back toward FoV center. The
symptom that made POC 3C "useless" on moderate yaw is **absent**
with mag off. This is the result the RE predicted: with no
magnetometer feeding the AHRS, the biased mag reading can no
longer pull the fused yaw back toward whatever heading the mag
field thinks is north.

## Pitch hold observation

User's verbatim response:

> "now if I look to the ceiling the square goes up it looks like
> its inverted cuz if I look to the floor it goes down."

This is a **new symptom not present in POC 3C**. The pitch axis
is now direction-inverted: when the head rotates up (chin lifts),
a world-locked square should fall lower in the FoV — instead it
rises with the head. Conversely on looking down. The square is
*following* head pitch rather than holding world position.

Drift was not separately observed because the inversion
dominates the visual — but importantly, the square does *not*
exhibit the POC 3C drift-back behaviour on pitch either; it just
tracks the wrong direction.

## Roll hold observation

User's verbatim response:

> "same with tilting if I tilt clockwise it does the same (it
> should do the opposite). They both look like they work but
> just the opposite direction."

Same as pitch: direction-inverted, no drift. Head roll CW →
square rolls CW (should roll CCW to stay world-locked).

## Yaw direction (sanity)

User additionally volunteered:

> "FYI yaw left or right does work as expected"

So yaw is **direction-correct AND drift-free**. Only the
gravity-driven axes (pitch, roll) are inverted. The asymmetry
between yaw and the other two is the most important diagnostic
clue this session produced — see Recommendation below.

## Subjective gyro-only drift rate

Not separately measurable from this run. The yaw hold for 10 s
showed no perceptible drift (a few degrees over 10 s would have
been visible against the chosen target distance, and the user
reported "remains locked"). Pitch and roll could not be assessed
for drift because the inversion dominates the visual signal.

If a clean number is needed, the next session can hold neutral
for 30 s and read the q-component prints — the per-frame
quaternion is logged at 10 Hz in `AppDelegate.pollIMU()`.

## Outcome

**Outcome A on the headline test, with a new Outcome-C symptom
on the secondary axes.**

- The 2-second drift-toward-center on moderate yaw hold is
  **gone**. Hypothesis confirmed: mag was the cause. Without mag
  corrections, the AHRS produces a yaw quaternion stable enough
  over 10 s of static hold that the user perceives it as locked.
- However, **pitch and roll are now direction-inverted**. This
  was not present in POC 3C and is therefore a side effect of
  turning the magnetometer off. Yaw is unaffected.

The MVP-acceptability bar (drift gone + recenter hotkey
sufficient) is **not** met yet because two of three rotational
axes render in the wrong direction. But the underlying drift
hypothesis is validated, which is the science we wanted.

## Recommendation

Two parallel follow-ups, in priority order:

1. **Diagnose the pitch/roll inversion.** This is the next
   blocking thing; without it, mag-off isn't usable. Hypotheses
   to investigate, ordered by likelihood:

   a. **AHRS attitude-convention shift.** With mag off, the
      Madgwick (or whichever AHRS the Rust pipeline uses) may be
      producing quaternions in a convention where the
      accelerometer-derived gravity vector contributes with a
      different sign to the roll/pitch components than it does
      when mag is enabled — e.g. the mag-corrected update step
      previously masked a sign error in the accel-only update
      path. Yaw is unaffected because yaw isn't accel-derivable
      and was being held by the mag's (now-removed) absolute
      reference; with mag off, yaw is just gyro-integrated from
      the calibration reference, which has no sign ambiguity.

   b. **`MagMode::Off` accidentally negates an axis somewhere
      in the Rust pipeline.** Worth a quick re-read of the Rust
      diff that introduced `MagMode::Off`: if the off path
      reorders or sign-flips an axis in the gyro/accel
      transformation before handing it to the AHRS, this is
      where the inversion would come from.

   c. **The Swift renderer's `ix`/`iy` negation (POC 3B's fix)
      was tuned against the mag-on quaternion convention** and
      the mag-off AHRS produces a different one. This is the
      least likely because yaw works — if the renderer's
      conjugation were wrong, yaw would also be off — but worth
      eliminating after (a) and (b).

   This diagnosis is a **planning session followed by a Rust or
   renderer session**, per the precedent from POC 3B where sign-
   discovery work was kept out of test-running sessions.

2. **Decide where mag-off lives long-term.** Even before the
   inversion is fixed, the broader product question now has an
   empirical answer: the AHRS's mag contribution is doing more
   harm than good on this hardware in this environment. Options:

   a. Keep `MagMode::Off` as the default and live without
      heading lock (acceptable for a head-locked AR overlay
      where short-term yaw stability matters more than absolute
      compass heading — which is exactly this product).
   b. Implement `MagMode::PassThrough` (collect mag samples for
      diagnostics but don't feed them to the AHRS update). Same
      runtime behaviour as `Off`, but logs let future sessions
      see whether the mag *would* have biased the fused output.
   c. Implement a less-aggressive `MagMode::Weighted` with a
      drastically reduced mag gain. Probably premature — only
      worth it if a future use case needs absolute heading.

   Recommend (a) for the MVP, with (b) as a low-cost
   diagnostic upgrade for the next round of tuning. Defer (c).

## Constraints honoured

- No code changes this session (Swift or Rust).
- No attempt to "fix" the pitch/roll inversion from Swift. The
  inversion was observed as-is and is being routed for
  diagnosis in a future planning session.
- One axis at a time; user returned to neutral between each
  rotation.
- No "done" declared before the user reported the 10-second
  hold observation, the pitch hold, and the roll hold.
