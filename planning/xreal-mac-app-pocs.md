# Xreal Mac App — Proof of Concept Plan

Live document. Each POC resolves a specific unknown; results feed back into `xreal-mac-app-design.md` after the POC lands.

## Status

- **POC 1 (driver) — DONE, PASSED.** `ar-drivers-rs` with a one-line PID patch streams raw accel + gyro at ~1000 Hz from Air 2 Pro on macOS 26.3.1. Full results in `POC1_HANDOFF.md` and `POC1_NOTES.md`.
- **POC 1 mag sub-investigation — DONE.** Source-code analysis plus byte-level verification confirmed magnetometer is present, streaming in every IMU packet, with bytes at offsets 42–53 (12 bytes total, "bizarre `i16`" decode). The Linux reference driver (`aubreyrjones/nrealAirLinuxDriver`) has the working rotation + calibration code. Full details in `POC1_MAG_BYTES.md` and `POC1_MAG_FOLLOWUP.md`.
- **POC 1 Fusion-library lookup — DONE.** `fusion-ahrs` v0.4.0 is a maintained pure-Rust port of `xioTechnologies/Fusion` exposing the APIs we need. Iron calibration is *not* in Fusion — we ported a 23-line C function from the Linux driver. License is MIT. Full details in `POC1_FUSION_LOOKUP.md`.
- **POC 1.5 (mag parse + fusion + calibration + drift) — DONE, PASSED with margin.** Mag emits at ~999.9 Hz; `fusion-ahrs` integrated; `MagCalibrator` ported; peak drift across all measured configurations between 0.15° and 0.39° over 5 minutes (target was < 2°). **Two big findings:** (a) `fusion-ahrs` handles gyro-bias estimation internally, so the manual bias compensator we'd planned for Phase 2 is dropped; (b) at-rest mag-on-uncalibrated is indistinguishable from mag-on-calibrated, so the iron-calibration UX drops from the MVP path and becomes optional / POC-3-decides. Full details in `POC1_5_NOTES.md` (in the user's project, not in this outputs folder — at `~/Documents/Projects/Personal/xreal-glass/poc-rust-drivers/`).
- **POC 2 (steady stereo display) — DONE, PASSED.** Swift+Metal app on the glasses' 3840×1080 SBS display fuses two centered white quads into a single floating square at offset = 0 (no IPD adjustment needed for this user). SBS mode is engaged via the glasses' `+` button (not a missing feature as earlier diagnosed). Mild vergence-accommodation conflict ("kinda weird, far screen") noted as normal first-time stereo. Personal IPD calibration: **0 px**. Full details in `POC2_NOTES.md` (at `~/Documents/Projects/Personal/xreal-glass/poc-swift-display/XrealPOC2/`).
- **POC 2.5 (programmatic SBS toggle) — deferred.** No longer blocking POC 2 since the `+` button works. Still worth doing for the real app's launch flow; small Rust binary in `poc-rust-drivers/` to call `ar-drivers`'s `set_display_mode`. Roadmap as Phase 5 polish item.
- **POC 3A — DONE in full.** Three sub-results across two sessions plus a closure pass: (a) **POC 3A-Rust** built `libxreal_imu.dylib` with the four-function C API, fixed the gyro unit mismatch (`.to_degrees()` before `Ahrs::update`), set the dylib install_name (`@rpath/libxreal_imu.dylib`), characterized body-frame axes via physical rotation (gx=pitch, gy=yaw, gz=roll with dominance ratios 5.4× / 2.9× / 2.1×); (b) **POC 3A-Swift** wired the dylib into the XrealPOC2 Xcode project (Run Script build phase, embedding, rpath, bridging header, `XrealIMU` Swift wrapper, debug print of live quaternions at 10 Hz); (c) **POC 3A sign closure** ran a sign-handedness experiment and updated the C header — gx and gy are sign-inverted relative to RHR, gz is conformant. The C header is now a complete contract for POC 3B. Details in `POC3A_NOTES.md` and `POC3A_SWIFT_NOTES.md`.
- **POC 3B (world-locked square) — DONE on renderer + frame-fix; upstream drift flagged.** Replaced POC 2's static scene with a 3D scene driven by the live head quaternion. After several rounds of investigation (POC 3B axis investigation, POC 3B-frame-fix in Rust, POC 3B-renderer-fix with NED→Metal conjugation and iterative sign corrections), all six rotations now produce correct visual behavior. **Residual issue:** the raw FFI quaternion drifts slowly (~0.05–0.10 in `ix`/`iy`/`iz` over a few seconds with the sensor reportedly motionless) — this is upstream of the renderer and flagged with quaternion-stream evidence vs C-header contract in `POC3B_RENDERER_FIX_NOTES.md`'s "Flagged as out of scope" section.
- **POC 3C (latency + motion prediction) — DONE.** Implemented exact axis-angle prediction with `predictionAheadMs = 20` (for 60 Hz). Wear-test confirmed prediction works for lag-bound symptoms: quick scanning yaw 3-5 → 1.5, slow pitch sweep 3-5 → 2, no overshoot. **Did NOT fix the moderate-speed yaw drift symptom** — initial motion locks, then square drifts toward FoV center over ~2 s. That's AHRS upstream drift (as predicted), not lag. **New finding:** mild roll coupling during pitch motion, not seen in POC 3B and not lag-related — flagged for separate diagnosis. Full details in `POC3C_NOTES.md`.
- **POC 3-RE (Mac Nebula reverse-engineering) — DONE.** Static analysis of Mac Nebula 0.8.1.1110 (`Nebula for Mac.app`, Unity-based, IL2CPP-compiled). Findings in `POC3RE_NEBULA_NOTES.md`. Major insight: **Nebula uses a custom Extended Kalman Filter, not Madgwick.** Their state includes online mag-bias estimation, online global magnetic field vector estimation, gyro bias, and (for VIO devices) full state-cloning MSCKF VIO. Two-tier Mahalanobis outlier rejection on mag, three-tier adaptive accel/gyro covariance, low-pass filtering on every IMU channel before the filter, ZARU (Zero Angular Rate Update) when static, temperature-correlated bias correction, and — critically — a `FakeHeadingNoiseCovariance` soft yaw lock that constrains yaw drift when mag is rejected. Motion prediction is **not** in the fusion filter — it's done by a timewarp / late-stage reprojection pass in the compositor (`NRWarpDataSetDisplayMidPose` + `Xreal/Warp` shader). Numeric parameter defaults are in static initializers and would need Hopper/Ghidra to extract; not done in this RE.
- **Diagnosis of our drift symptom from RE findings:** our `fusion-ahrs` runs `MagMode::OnUncalibrated` which feeds **raw biased magnetometer** to a Madgwick-style filter with no mag-bias state and a fixed 20° angular rejection. The filter slowly converges yaw toward where the biased mag claims north is — that's the "drift toward center" symptom.
- **Mag-off experiment — DONE, hypothesis confirmed.** Changed `Runner::start(MagMode::OnUncalibrated)` → `MagMode::Off` in `src/lib.rs:48`, rebuilt dylib. Wear-test confirmed: **the 2-second drift-toward-center on moderate yaw is gone.** User's words: "it remains locked and the drift problem is gone it works now." Yaw is also drift-free over 10-second holds. **New symptom surfaced:** pitch and roll are now direction-inverted in mag-off mode (look up → square goes up instead of down; tilt right → square rolls CW instead of CCW). Yaw is unaffected. The asymmetry suggests the renderer's `ix`/`iy` negation hack from POC 3B-renderer-fix was tuned against the mag-on quaternion's specific output and doesn't apply in the mag-off case.
- **Cable observation (qualified — initial framing was overconfident).** During the mag-off experiment, the Rust session reported one USB-C cable in the lab failed USB enumeration on macOS. However, every IMU reading from POC 1 onward proves USB connectivity is working through the cable actually in use — so whatever cable the user has been using for testing clearly carries both DP-alt and USB data. We have NOT verified which specific Xreal-shipped cable is which. Documentation for end users should say "use a USB-C cable that supports both video and data" rather than asserting a specific cable is video-only. Verification is a quick test if it ever matters (try each cable, see which works).
- **Pitch-roll coupling diagnosis — separate small POC, parallel to 3-RE.** The roll-during-pitch symptom surfaced in POC 3C is likely an interaction between POC 3B-renderer-fix's `ix`/`iy` negation and the fact that real head pitches carry a small roll component. Needs its own investigation; not tuneable from prediction or AHRS params.
- **POC 3C (latency + motion prediction).** After 3B.
- **POC 3D (sub-tests: sustained rotation, wearing vs desk).** After 3C.
- **POC 4 (virtual displays) — deprioritized.** Not on the path to MVP. Kept as tracked option for a later "both modes" version.

## Ground rules

- One unknown per POC. If a POC is doing two things, split it. (POC 1.5 stretches this — it does three closely-related things — but the user explicitly chose to bundle them.)
- Every POC has an **exit criterion** that can be answered yes/no.
- Every POC has a **measurements log** — short notes on what was tried, what worked, what didn't, raw numbers. Log survives; code is throwaway.
- POCs may use any language; the final app is Swift unless something forces our hand. Driver-layer language (Rust vs Swift port) is an open decision tracked in the design doc.
- **Model selection per session (established 2026-07-07, user decision on
  cost/capability).** Every implementation prompt written by the planning
  session MUST state at the top which Claude model to run it with:
  **Opus** (default) for spec-driven implementation, housekeeping/AV
  batches, UI work, and anything where the plan + notes already contain the
  answers — i.e. most of the 4J/product phase. **Fable** (~5× token cost)
  only where the session must push into the unknown: research on
  undocumented behavior, architecture decisions, reverse engineering, or
  debugging that has already defeated an Opus session (escalation path:
  Opus gets stuck → capture its findings in a notes file → rerun with Fable
  and that file as context). The planning session states the choice and a
  one-line reason in each prompt header.
- **Git commit discipline (established 2026, applies to all future POCs).** Implementation sessions must commit successful changes to the project's git repository, but only with explicit user approval. Specifically: when a POC's exit criterion is met AND the user has confirmed the wear-test or other validation step, the session should *proactively ask* the user whether they want to commit, suggest a commit message that describes what landed and references the POC notes file, and only run `git commit` after the user says yes. On failure or partial completion, no commit — the work-in-progress stays uncommitted in the working tree. Sessions must NEVER commit autonomously. If a project doesn't yet have a git repo initialized, the session should propose `git init` + the first commit at the moment of the first successful POC in that project, again with explicit user approval.

## POC running order

```
POC 1:   Driver                ====== DONE ======
POC 1 mag sub-investigation:   ====== DONE ======
POC 1 Fusion lookup:           ====== DONE ======
POC 1.5: Mag + fusion + drift  ====== DONE ======
POC 2:   Steady stereo display ====== DONE ======
POC 3A-Rust: dylib + C API     ====== DONE ======
POC 3A-Swift: FFI + debug print ===== DONE ======
POC 3A sign closure (header)   ====== DONE ======
POC 3B-frame-fix (NED in Rust) ====== DONE ======
POC 3B-renderer-fix + axis investigation ===== DONE ======
                                                  \
POC 3C: Latency + motion prediction ====== DONE ======
POC 3-RE: Mac Nebula reverse-engineering ====== DONE ======
POC 3-mag-off-test ====== DONE (hypothesis confirmed; new pitch/roll inversion surfaced) ======
POC 3-renderer-sign ====== DONE — MVP achieved ======
POC 3 in aggregate: world-locked square, drift-free, all axes correct, ~2.5s calibration

POC 4A: textured movable rectangle ====== DONE ======
POC 4B: live screen capture (ScreenCaptureKit) ====== DONE ======
POC 4C-background: pure black clear color for see-through AR ====== DONE — AR illusion working ======

POC 4D-polish ====== DONE — menu-bar hidden, full billboard added, window level bumped to .statusBar ======
   Roll-axis behavior of full billboard: RESOLVED in POC 4E — yaw-only billboard is now the default.
POC 4E-monitor-size ====== DONE — uniform aspect-preserving resize + yaw-only billboard now default ======
   - `=` / `-` keys: 1.1× / 0.9× uniform scale, bounds 0.25×–10× (0.2 m – 8 m wide). Applied via S matrix in model; no vertex-buffer rebuild.
   - `B` key: toggles billboard mode (`yaw-only ↔ full`). Yaw-only is the new default after wear-test feedback.
   - User feedback verbatim: "it actually looks so much betetter even if I roll my head the screen stays locked horizontally I love to have this funciton". On resize: "I can make it as big as I want but too big becomes unusable though is good to have the option."
   - Yaw extraction worked first-try with the prompt's atan2 formula (post-NED→Metal frame, no sign/axis fix needed).
   - Open item: very-large quad is unusable past lens FoV (~46° horiz). Out of scope — would need head-tracking text reflow or pushing the quad further in Z to subtend same angular size with more pixels.
POC 4F-auto-setup ====== DONE — with one-time macOS configuration requirement ======
   - xreal_set_display_mode(int) added to FFI (Rust side, command channel refactor in Runner)
   - Swift side auto-engages SBS on launch, auto-attaches to glasses display
   - macOS Sequoia "How do you want to use Air 2 Pro?" dialog blocks programmatic configuration when visible
   - Workaround: user sets "Use as: Extended Display" as per-display default in System Settings → Displays, once.
     After this one-time setup, subsequent connects skip the dialog and auto-setup runs to AR-live in ~2 s.
   - Real-app implication: first-run setup wizard should guide the user through this configuration step.
   - Follow-up deferred: programmatic dismissal of macOS dialog via UI scripting + Accessibility permission (could eliminate the one-time setup).
   - Follow-up deferred: window-on-main flash at launch (cosmetic, fixable with orderOut/makeKeyAndOrderFront timing).
POC 4G-BetterDisplay-bundling ====== ABANDONED (tech worked; ~13-step first-run friction unacceptable; notes kept, code stashed) ======
POC 4H-exclusive-ownership (CGDisplayCapture) ====== IMPLEMENTED, NOT VERIFIED — verification wear-test in progress 2026-07-01 (POC4H_VERIFICATION_PROMPT.md) ======
   - Discovered 2026-07-01: an implementation session ran the 4H prompt but never wrote POC4H_NOTES.md; treat as incomplete until wear-test passes.
POC 4I-virtual-displays: own large virtual displays (5120×1440+) via private API, BetterDummy MIT pattern — blocked on 4H verification
POC 4J-full-integration + first-run UX — after 4I
POC 4I-floating-window (separate track): single-window capture via ScreenCaptureKit, floating independently of any monitor

Open design feedback from user (recalibration discussion after POC 4D-polish):
- Calibration time (2-3 s typical) is acceptable as long as the recenter (`R`) is available for refresh. Faster than this requires loosening the stability threshold below 2°, which would degrade reference quality.
- The single-monitor recenter (`R`) generalizes to per-monitor recenter in the multi-monitor app, suggested as `Cmd+K+N` where `N` is the monitor index. Same machinery, additional targeting parameter. Feature noted for the real app, not a separate POC.
- Monitor position should be X/Y adjustable in world space (fixed comfortable depth — all monitors on a virtual "wall" at the same apparent distance). Z control may exist for debug but isn't part of production UX.
- Monitor SIZE should be adjustable, including beyond the lens FoV. Larger monitors are usable as long as the user can move their head to see different portions. POC 4E validates this works.
- Multi-monitor goal: 2 minimum, 3 if practical. Currently captured under POC 4G.
- Floating windows distinct from monitors — separate mechanism (window capture instead of display capture). Both belong in final product. Captured under POC 4H.

POC 3-EKF (deferred, not needed for MVP): replace fusion-ahrs with custom 10-state EKF
POC 3D: Sub-tests (sustained rotation, wearing vs desk) — deferred, MVP is sufficient

POC 2.5: Programmatic SBS toggle (deferred — not blocking POC 3)
POC 4:   Virtual displays  (deprioritized — not blocking MVP)
```

**Current active work (2026-07-06, evening):**

- FIX-1 — DONE, committed (`046ef15`), verified. See `FIX1_NOTES.md`.
- Rust repo — POC 4F work now committed (`8d9556a`). Resolved.
- **POC 4H — CLOSED with verdict FAILED on headline criteria** (see
  `POC4H_NOTES.md`): on macOS 26, `CGDisplayCapture` grants exclusive
  *drawing* rights (works — every FIX-1 cycle rendered via it; stays in) but
  does NOT hide the display: glasses remain in System Settings, in every
  process's display enumeration, and in the cursor's travel space.
  **Consequence: system-hiding is now an open unknown, transferred to the
  4I arc** — candidate mechanisms: disabling the display from the arrangement
  while driving it directly (private API, BetterDisplay-style), or accepting
  parked-but-visible + FIX-1 guardian. Must be researched BEFORE or WITH 4I.
- **AV-1 — DONE, exit criterion PASSED, committed** (`5c2e507` docs,
  `db438c7` code; see `AV1_NOTES.md`). C1 was already fixed in `046ef15`
  (probe confirmed working); C2 not reproduced — folding does NOT stop the
  IMU stream; the `PacketTimeout` landmine in `runner.rs` remains documented
  as prime suspect if a silent tracking freeze is ever seen. C3: audit's
  fatalError fixed, AND the probe found a real unplug→wait→replug crash with
  a different root cause — hidapi pins its IOHIDManager to the run loop of
  the first-init thread, which was a recycled GCD worker; fixed with an
  immortal `FFIWorkThread` (`xreal-ffi`), re-verified. H1 deferred with
  reasoning (no consumer for the signal today). Side observation recorded:
  `findGlassesCGDisplay()` resolution-fallback can misidentify a mirror-slave
  monitor as the glasses — harden with vendor/model fingerprint (13895/12597)
  next time FIX-1 code is touched.

- **AV-6 — DONE, committed** (`31c1b46`, see `AV6_NOTES.md`). Presentation
  timing now measured at the glass (`addPresentedHandler`), not CPU cadence.
  **Tahoe presentation-timing bug: NOT PRESENT on this machine** (26.3.x,
  M2 Max) — presented intervals sit on the 16.7 ms grid under load.
  Prediction-horizon ride-along deliberately skipped (measurement validates
  the 20 ms constant; revisit with the pacing item below).
  Two discoveries for future work:
  1. **PACE-1 (new plan item):** MTKView's render loop paces to the MAIN
     display's refresh, not the glasses panel — LG at 50 Hz caused a 33 ms
     hitch 10×/s on the glasses until the LG was set to 60 Hz (persisted;
     must stay there until fixed). Candidate fix: CVDisplayLink bound to the
     glasses' CGDirectDisplayID, or launch-time mismatch warning. Evaluate
     during/after 4I (interacts with capture ownership).
  2. **Capture locks display config system-wide:** while 4H capture is held,
     System Settings and `CGCompleteDisplayConfiguration` both fail (1004).
     Product rule: all display-config work must run pre-capture or after
     release (FIX-1 guardian already complies). Recorded for 4J.

- **4I research — DONE 2026-07-07** (`POC4I_RESEARCH_NOTES.md`). Verdicts:
  (A) virtual displays via private `CGVirtualDisplay` — patterns verified in
  three open repos incl. one updated for Tahoe 26; expected to work here.
  (B) no clean "hidden yet directly drawable" mechanism exists in macOS;
  recommended path: glasses hardware-MIRROR a virtual display (public API
  `CGConfigureDisplayMirrorOfDisplay`) — enumeration/cursor collapse onto the
  source, and it would let us DROP CGDisplayCapture entirely (also solves the
  1004 config-lock). **Make-or-break: mirror inserts WindowServer composition
  into the render path — end-to-end latency must be wear-tested (probe 7).**
  Fallback if latency fails: parked-but-visible + FIX-1 guardian. Watch
  items: >1 virtual display breaks SCK routing (FB17797423, keep to one);
  5120×1440 HiDPI needs a 10240-px backing store — may silently downgrade.

- **4I-probe — DONE 2026-07-07, all 10 probes** (`POC4I_PROBE_NOTES.md`).
  **ARCHITECTURE DECIDED: mirror path; CGDisplayCapture is dropped.**
  (A) Virtual displays viable on macOS 26.5 / M2 Max — HiDPI honored to
  7680×4320@2x (132 MP backing; no DCP cap for composited displays), SCK
  captures them, FB17797423 did not reproduce, identity-keyed arrangement
  persists, teardown clean. (B) Mirror-hiding viable and preferred —
  glasses hardware-mirroring a virtual display vanish from
  CGGetActiveDisplayList, NSScreen, SCShareableContent, and the cursor's
  travel space (separate-process verified); probe-7 wear-test graded
  imperceptible (user: "difference small if even there is… I would keep
  B"). Probe 4 sharpened the capture rule: the 1004 lock blocks other
  processes only, but virtual-display creation under our own held capture
  fails SILENTLY and wedges the process — moot once capture is gone.
  macOS 26.5 traps recorded: scramble replay fires on every topology
  change (normalize after our own teardowns too); mirror-break needs
  same-transaction mode restore or the slave wedges (recovery: two-step
  mode kick); CG mode queries lie after mirror transactions (fingerprint
  displays by vendor/model); addPresentedHandler yields no samples on
  virtual displays (AV-6 telemetry needs rethinking in mirror mode).
  App carries a TEMPORARY `POC4I_MIRROR=1` path (AppDelegate) — the seed
  of the 4I implementation.

- **POC 4I implementation — DONE 2026-07-07, wear-test PASSED all six
  criteria** (`POC4I_NOTES.md`). Mirror architecture is the app's only
  display path; CGDisplayCapture DELETED. The product moment landed: user
  read a full-screen Chrome window on "Xreal Monitor 1" (5120×1440 HiDPI,
  native 10240×2880 capture) in the glasses — "It worked now. As expected."
  Unplug/replug and quit both restore cleanly. AV-4 (native-pixel capture)
  closed as part of this. ⚠️ COMMIT PENDING user approval as of the
  planning session's check (AppDelegate/Renderer/ScreenCapture +
  POC4I_NOTES.md uncommitted).
  **4J inputs collected from the wear-test:** (a) compositor/content
  virtuals visible in Settings — user wants them hidden or at least cursor-
  confined ("limit the mouse it can't go there"); (b) mirror pair renders as
  two stacked rectangles in the arrangement pane — surprising but not a bug;
  (c) keyboard controls (=/-/R/B) need app focus — with Chrome focused they
  go to Chrome; needs global hotkeys or an alternative input path.

- **4I commit landed** (`bd81f4a`, done from the Mac after a sandbox git
  limitation in the planning environment — planning sessions should not
  attempt git writes on the real repo; read-only inspection is fine).
- **4J-1 (usability: cursor confinement + global hotkeys) — DONE
  2026-07-07, wear-test PASSED all 4 criteria, merged to main** (`ffee793`,
  see `4J1_NOTES.md`). Single `CGEventTap` serves both features — one
  Accessibility grant, one lifecycle. Session correctly used a feature
  branch and held the merge until the user finished the wear-test; branch
  workflow endorsed for product-phase sessions.

**Product expectation added by user (2026-07-07, during 4J-2):** the end
goal is a UI-driven app — "I will manage most settings through that app so
I dont need to remember all those key combinations. I mean the keys can
stay but I will mainly handle the app through the UI." Design consequence:
hotkeys are shortcuts, not the primary interface. The app needs a real
control surface (likely a menu-bar app with a settings window: monitor
list, add/remove, visual arrangement editor, size/position controls,
billboard toggle, recenter buttons). Implementation detail for all 4J
sessions from now: route every user-facing action through a single command
layer that both hotkeys and future UI call — no logic buried in key
handlers.

4J roadmap (agreed with user 2026-07-07; model per ground rule, Opus unless
noted): **4J-2 multi-monitor** (2–3 virtual monitors positioned in space,
per-monitor recenter, SCK routing re-check with 3+ virtuals, arrangement
memory) → **4J-3 settings UI** (the control surface above — promoted in the
roadmap per the user's expectation; was implicitly 4J-4 territory) →
**4J-4 robustness** (AV-2 texture lifetime, AV-3 sleep/wake, AV-5
housekeeping batch, PACE-1) → **4J-5 first-run UX + packaging** (wizard
incl. Accessibility + Screen Recording grants, naming, signed
distribution). Floating-windows track slots after 4J-3.

- **4J-2 multi-monitor + arrangement memory — DONE 2026-07-07/08, merged**
  (`4cb02ba`, see `4J2_NOTES.md`). 3 content monitors, per-monitor
  select/nudge/resize/recenter via ⌘⌥ hotkeys, AR arrangement persisted in
  `arrangement.json` — memory test passed ("they are in the same place I
  put them with the arrows, that is good").
- **4J-2b (interrupt, user-reported):** macOS-side desktop arrangement is
  NOT remembered — the attach park step overwrites System Settings layout
  every launch (root cause already flagged in 4J2_NOTES follow-up). Fix:
  persist per-identity macOS origins in ArrangementStore; park only
  first-run identities; capture user rearrangement from reconfig events
  (after guardian settles, never during scramble replay). Prompt:
  `4J2B_MACOS_ARRANGEMENT_PROMPT.md`.

- **4J-2b — DONE 2026-07-07/08, merged** (`a7e19a1`, see `4J2B_NOTES.md`).
  macOS-side desktop arrangement now remembered per identity ("I cant
  belive it it worked the system settings is the same as I left it").
- **4J-3 UI design — decided 2026-07-08.** Research reference:
  `planning/4J3_UI_DESIGN_REFERENCE.md` (Immersed + Virtual Desktop
  patterns, VR-only features explicitly excluded per user). User decisions:
  Move Mode = mouse drag + arrows; main recenter = whole wall as rigid
  group (per-monitor via select+R); placement = position+size only (no
  pitch/curve yet); first connect auto-creates Monitor 1; tabbed native
  settings window (orchestrator call). 4J-3 split: **4J-3a** command layer
  + menu-bar app + Move Mode + group recenter
  (`4J3A_MENUBAR_UI_PROMPT.md`) → **4J-3b** settings window (4 tabs) +
  layout slots + first-run flow.

- **4J-3a — DONE, merged** (`a581131`). Command layer (`AppCommands.swift`),
  menu-bar app, Move Mode, wall recenter. User feedback (flash-and-fade
  selection, Identify Monitors action, slimmer Move Mode border) folded
  into 4J-3b as Task 0.
- **Packaging decisions (user, 2026-07-08):** target machine is the user's
  MacBook Air (daily driver; Mac Studio is the dev box). No paid Apple
  Developer account — **ad-hoc signing, personal use**: DMG + right-click→
  Open on first launch; keep a clean upgrade path to Developer ID/
  notarization if group distribution happens later. MANDATORY in the
  packaging session: fix audit M3 (dylib is likely loaded from the build
  tree — set `LC_ID_DYLIB` to `@rpath/libxreal_imu.dylib` in the build
  script, make pbxproj paths `$(SRCROOT)`-relative, verify with
  `otool -D/-L` and by running the app after moving/renaming the build
  folder). Verify the Air runs macOS 26.x before first install (private
  virtual-display API verified on 26.5 only).

- **4J-3b — DONE, wear-test PASSED all 6 criteria + 2 field bugs fixed**
  (see `XrealPOC2/4J3B_NOTES.md`). Settings window (4 tabs), layout slots,
  first-run flow, 4J-3a polish. Capture-quality toggle deferred to
  packaging-era work (needs stream restarts).
- **4J-3c (user request 2026-07-09):** two features in one session
  (`4J3C_CLAMSHELL_MIRROR_PROMPT.md`): (A) zero-real-display handling —
  guardian promotes content virtual 1 to main when the last real display
  leaves (clamshell prep; simulated on the Studio by unplugging both
  externals; real lid-close validated on the Air post-packaging), with
  IOPMAssertion sleep-hold and restore-on-return; (B) per-monitor capture
  SOURCE (own virtual vs mirror a real display) — capture retargeting, NOT
  macOS mirror sets (4J-3b's notes correctly showed those fight the
  guardian); auto-revert to own when a mirrored source vanishes.

- **4J-3c — DONE, merged** (`cee17fc`, see `XrealPOC2/4J3C_NOTES.md`). Both
  headline features passed ("it worked" / "this fix worked"). Clamshell
  needed an on-device redesign (compositor shoved to far corner in the same
  transaction so macOS cedes main — livelock analysis preserved in notes).
  Session extras: render-window front-guard (Mission Control z-order bug),
  recenter overhaul (stability timeout + toast + selected-monitor-dead-ahead),
  view refinements user called "beautiful" (gravity-vertical wall,
  gaze-centered recenter, face-the-eye pitch).
  **⚠️ Criteria 3–5 pending, folded into 4J-4's smoke test:** A+B combined
  (unplug mirrored source → auto-revert + toast), full regression sweep
  (layouts, memory, Move Mode, identify, glasses replug), user verdict;
  plus criterion-2 sub-checks (mirror persists across relaunch, explicit
  mirror→own).
  **Product note:** user tried mirroring via System Settings; guardian
  dissolved it by design and the failure read as a bug. Later touch: toast
  pointing at the Source control when the guardian dissolves a user-made
  mirror on our displays.

- **4J-3d (user request 2026-07-09):** monitor rotation
  (`4J3D_ROTATION_PROMPT.md`) — fine per-monitor roll (renderer-side tilt,
  composes after billboard/face-pitch) + true 90° portrait (recreate the
  virtual display with swapped dims, same identity; System Settings shows
  portrait; own-source monitors only). Opens by closing 4J-3c's pending
  criteria 3–5 + c2 sub-checks.

- **4J-3d/3e/3f/3g — DONE, merged** (`4b03806`, `efa2a09`; notes
  4J3D/4J3E/4J3F in `XrealPOC2/`). 3d: roll + 90° portrait ("the portrait
  works awesome and is what I like"). 3e: curved monitors ("Perfect it
  works") + resolution-on-reconnect + mirror-hijack guard + capture-scale
  cap. 3f: live resolution change via full mirror-path rebuild (mode A,
  FB17797423 workaround; "It worked now… I'm really [happy]"). 3g: recenter
  roll fix, gravity-level wall, FOV centering, progress border.
  **⚠️ Verification debt rolled through 3 sessions, still open:** 4J-3c
  criteria 3–5 + c2 sub-checks (mirror persists relaunch, explicit
  mirror→own, auto-revert on source unplug, regression sweep) AND 4J-3d
  criterion 1 (fine-roll persistence/composition). Settle ALL of it in
  4J-4's pre-flight sweep — nothing ships unverified.

- **4J-4 — Parts B+C done in working tree; app renamed Panorama; DMG built;
  Air field-tested 2026-07-11** (rich feedback backlog in `4J4_NOTES.md`
  items 1–10). ⚠️ Branch has ZERO commits — all packaging work uncommitted;
  Part A ledger (11 rows) still pending. Both are gate 0 of Beta 5.0.

## BETA 5 (renumbering decided with user 2026-07-12 — POC labels retired;
this is a functional product in beta)

- **5.0 Foundation** (`BETA50_FOUNDATION_PROMPT.md`): Part A ledger + 4J-4
  commit/merge (gate 0) → project renames (Xcode + Rust) → logging overhaul
  (levels, runtime toggle, wall-clock timestamps; verbose dev / quiet
  release — user's "Spring Boot" ask) → dev/prod build split → PID
  auto-detect (VID 0x3318 + HID signature fallback) → `REPRODUCING.md`
  (PID 0x0424→0x0432 story) → uninstall/factory-reset script.
- **5.1 Robustness:** first-run ordering + wrong-mode repair +
  permission-gated AR states; billboard as reliable global control; pitch
  head-follow bug diagnosis (gated on 5.0 logging); AV-2/3/5 + PACE-1;
  C2/H1 revisit if a silent freeze ever shows.
- **5.2 Features:** distance control; spectator/capture view; **4th monitor
  (decided 2026-07-12: here, not 5.0 — never mix features into a rename
  session)** incl. 5-virtual SCK routing check + 4-stream perf on the Air;
  mirror-monitor UX polish; guardian mirror-dissolve toast.
- **5.2-experimental — lean parallax / pseudo-6DoF — CLOSED / RETIRED
  (2026-07-25, user decision). Superseded by Beta 5.2y gaze zoom.** Do not
  queue this as next work. Rationale: the 07-16 deep research established
  accelerometer double-integration as a documented dead end, and the user then
  chose the zoom approach instead of the remaining pivot-estimator path.
  `BETA52Y_NOTES.md` states it directly — gaze zoom uses ONLY the orientation
  quaternion plus user input, *"no accelerometer integration, so it cannot swim
  / glide / drift (the failure modes that killed lean parallax, Beta 5.2x)."*
  User's position (2026-07-25): *"I don't see any point on 6DoF cuz we know
  that we won't achieve this."* The 3DoF hardware limit is accepted; user-driven
  zoom is the shipped answer to "monitors should feel like fixed objects."
  `BETA52X_LEAN_PARALLAX_PROMPT.md` is retired — do not run it.
  **Kept from the 5.2x arc:** the Rust `xreal_get_pose` FFI (atomic pose +
  earth linear accel, unit/frame fixes) — merged to Rust `master` at `791fa15`
  and a keeper regardless. **Loose end:** the Swift branch
  `beta-5.2x-lean-parallax` is still unmerged off `main` and holds the dead-end
  integrator; needs a disposition decision (archive/tag then delete, or leave
  parked). Original scope, for the record only: Glasses are 3DoF (rotation only, hardware fact) so true
  positional tracking is impossible; user wants monitors to behave like
  fixed objects when leaning in/out. Approach: high-pass-filtered
  double-integrated accelerometer for TRANSIENT lean only — capped
  (~±30 cm), decaying to neutral, behind an off-by-default toggle. Genuine
  research unknown → **Fable candidate** per model policy; needs its own
  investigation + wear-test with an explicit "if it swims, ship it off and
  document why" exit. Requires exposing linear accel through the FFI
  (currently only quat + angular velocity).
  - **Deep-research verdict (2026-07-16, Opus 8-agent fan-out + adversarial
    verify):** `XrealPOC2/XrealPOC2/BETA52XR_RESEARCH_REPORT.md`. Naive accel
    double-integration is a documented dead end (½·b·t² → 20–60 cm error over
    2 s; no product/paper does IMU-only lean) — a PASSING "infeasibility"
    exit outcome. Two untried better paths: (Rank 2, cheap, IMU-only)
    orientation-driven pivot model `x≈L·sin(pitch)` — drift-free, self-zeroing,
    cannot swim; (Rank 1, best quality) Mac-webcam ⨉ IMU hybrid, as every
    shipping competitor uses. Recommendation: keep the branch behind its
    toggle, REPLACE the integrator with the pivot estimator, retire double-
    integration; scope an in-house webcam-depth-through-tinted-lenses test.
- **5.3 Public release:** About + sponsor link (GitHub Sponsors set up
  2026-07-12); open-source readiness (license, README, FUNDING.yml);
  notarization if a paid dev account ever exists.

**Reorder (user decision 2026-07-13):** features first — Beta 5.0 prompt
was written but NEVER RUN (user deferred; too much testing at once). New
order: **5.2a distance control** (`BETA52A_DISTANCE_PROMPT.md`, Opus; its
gate 0 commits+merges the still-uncommitted 4J-4 branch with the Part A
ledger explicitly deferred, field use as informal validation) → **5.2x
lean parallax** (`BETA52X_LEAN_PARALLAX_PROMPT.md`, Fable; precondition
relaxed to 5.2a) → then Beta 5.0 foundation (still pending, prompt ready).

**NEW BUG (user-reported 2026-07-13, for 5.1):** app unresponsive to
glasses connect after running idle ~1 day (Mac presumably slept) —
suspected AV-3/H6 sleep/wake territory (SCK stream death / reconfig
listener / timers not surviving wake). User asked to preserve
/tmp/XrealPOC2.log if the machine hasn't rebooted. Diagnosis properly
needs 5.0's timestamped logging — yet another reason 5.0 shouldn't slip
far.

**PITCH HEAD-FOLLOW — RE-REPORTED 2026-08-08 with a new, load-bearing detail.**
Already tracked as `4J4_NOTES.md` item #8 ("root cause UNCONFIRMED") and as the
"pitch head-follow bug diagnosis" line in 5.1. **Not yet fixed.** New report:
everything world-locks correctly for **roughly 30 minutes of use**, then
**pitch** breaks — looking up/down drags the monitors with the head as if they
were bolted to the glasses — while **yaw stays correctly world-locked**. An app
restart clears it. Consistent with the original Air sighting.

**Caveat on provenance:** observed on the **MacBook Air running an OLD build**,
not on the Studio with current `main`. So it is **unverified whether recent work
already fixed it** — do not assume it is still live, and do not assume it is
gone. Reproduce on current `main` before spending diagnosis effort.

**Why the ~30-minute onset changes the analysis:** item #8's leading hypothesis
was "stuck in full billboard mode." A mode flag does not spontaneously flip
after half an hour of correct behaviour, so a *time-dependent* onset points
instead at something that **accumulates or transitions** — a decaying/tilted
head-tracking reference, pitch drift in the AHRS, or a state change triggered by
elapsed time or an event (screen sleep? a reconfig? a long-running timer?). Both
of #8's candidate causes should be re-examined against that constraint rather
than assumed.

**Two zero-cost discriminators to run the NEXT time it happens — before any code
work.** These need no build and should settle the cause cheaply:
1. **Toggle billboard mode** (`B` / the global toggle). If that restores correct
   pitch behaviour, the cause **is** billboard mode, and the fix is preventing
   the flip plus making the toggle a reliable global control (already a sub-TODO
   in #8). If it changes nothing, billboard mode is exonerated.
2. **Press recenter (⌘⌥R).** If a recenter fully restores world-locking, the
   cause is the **head-tracking reference**, not billboard mode — and it likely
   shares a root with the 07-25 reference-capture observation above.

Also note the **wall-clock time** when it happens: that is precisely what Beta
5.0a's timestamped logging was built for. Relevant categories once 5.0a merges:
`tracking/reference` (which capture path fired), `tracking/draw`,
`tracking/stability`. **Cheap addition worth folding into the 5.1 diagnosis:**
log `billboardMode` on every change *and* periodically, since right now nothing
records it — without that, discriminator 1 can only be run by hand.

**Beta 5.0a (logging slice) — CODE COMPLETE 2026-07-25, NOT FINISHED.**
Branch `beta-5.0a-logging` off `main` @ `704bebf`; notes at
`poc-swift-display/XrealPOC2/XrealPOC2/BETA50A_NOTES.md`. **Still open two
weeks later (checked 2026-08-08): the working tree is UNCOMMITTED and the
wear-test was never run.** Implementation done and verified statically: new
`Log.swift` (`os.Logger` + async serial-queue file sink, chosen over swift-log
for zero dependencies and free Console.app support), 4 levels × 7 categories
(the 6 required + `system`), wall-clock `HH:MM:SS.mmm` on every line with a
dated header, a documented 1:1 migration table (§2 — **5.1's pitch-bug hunt
depends on it**; everything relevant is under `tracking`), `Log.filePath` as the
single path constant so the later rename is one line, Debug→debug /
Release→info defaults, persisted runtime verbosity toggle in both the menu bar
and Settings ▸ About, and Task W instrumentation (sleep/wake + screen
sleep/wake with an app-state snapshot; reference-quaternion capture logging the
quaternion and **whether the stability gate or the 2.5 s timeout fired**).
Build clean, `xcodebuild test` 7/7 green.
**To close it:** run the 4-step wear-test in §10 of the notes (behaviour
unchanged → verbosity flips live from both controls → sleep/wake lines appear
after a real sleep → glasses face-down on a table produce a
`tracking/reference` line), fill in exit criteria 3 and 7, then commit + merge
with approval.

**NEW — pending, surfaced by Beta 5.0a (both pre-existing, neither caused by
the logging work):**
1. **Release universal build is broken.** `Release` builds universal
   (x86_64 + arm64) but the vendored `libxreal_imu.dylib` is **arm64-only** →
   `Undefined symbols for architecture x86_64`. Debug is fine
   (`ONLY_ACTIVE_ARCH = YES`), and Release-arm64-only builds clean. **This will
   block the Beta 5.0 DMG rebuild** — either build the Rust dylib universal or
   pin the app to arm64. Fix as part of step 5 (rest of Beta 5.0) at the
   latest.
2. **~33 bare `print()` calls remain**, mostly in `Renderer.swift`. They were
   never part of the `poc*Log` family so the slice left them alone, but a bare
   `print` on the render thread is exactly the **FIX-1 stdout-hang risk** — it
   can block if Xcode's stdout pipe stalls. Cheap follow-up: fold them into
   `Log.debug(.tracking, …)` to finish the "Spring Boot" migration and remove
   the last blocking path.

**FIX-2 — RESOLVED 2026-07-25.** Committed + merged to `main` (`59cbfbd`,
merge `704bebf`); tree clean; notes in
`poc-swift-display/XrealPOC2/FIX2_NOTES.md`. Wear-test step 1 passed — user:
*"It worked."* **Root cause was NOT the planning session's hypothesis.** The
held-zoom sort/draw mismatch (`worldPosition.z` vs `effPos.z`) is a real latent
bug and was closed, but the user confirmed zoom was idle and fine; the actual
cause of the reported symptom was the **float-equality tie-break** —
`a.worldPosition.z != b.worldPosition.z` almost never ties, so for monitors at
equal/near-equal depth the intended `lastSelectedTick` tie-break never fired and
order fell to float noise. Fix: effective depth computed once per frame and
reused for both sort and draw, plus a `depthEqualEpsilon = 1e-3` m tie-break.
Comparator extracted as pure `Renderer.occlusionSorted`, shared by the draw loop
and the tests. **Guard: 6 unit tests (all pass) + an `[occlusion]` draw-order
debug log.** Lesson recorded: the session was right to reproduce with the user
instead of implementing the handed-down hypothesis.

*Caveat — wear-test only partially exercised:* step 1 (the repro) passed, but
steps 2–4 (held-zoom ordering, equal-distance selection, and the
no-regression sweep for off-centre dolly / pure-depth / curve-pitch-roll) were
"folded into ongoing use" rather than formally run. Re-verify opportunistically;
the notes file still carries an unfilled results placeholder.

*Two side-effects of this session worth carrying forward:*
1. **The `XrealPOC2Tests` target had been orphaned by the 4J-4 Panorama
   rename** — stale `TEST_HOST`/`BUNDLE_LOADER`, `@testable import XrealPOC2`
   (module is now `Panorama`), and a missing Rust FFI header path meant **no
   unit test could build or run**. All three fixed, plus a shared scheme so ⌘U /
   `xcodebuild test` actually run the guard. Relevant to the rename work still
   pending in step 5 — check for other rename fallout there.
2. **Scope addition (user-requested mid-session, wear-tested OK):** a new
   **head-locked centre notice** drawn dead-centre in the lenses, because the
   world-billboarded `showToast` lands **outside the glasses' FoV**. Now used
   for the distance readout (`N:X.Xm`, user: *"It works perfectly"*) and for the
   ⌘⌥R recenter status, now two-line (*"Perfect now it works"*). **This
   satisfies the 5.2a rider "head-locked recenter overlay" below — treat that
   rider as DONE.** `showToast` retained for other callers.

~~**NEW BUG — REGRESSION (user-reported 2026-07-25): depth-ordering ignores
distance again.**~~ (Resolved — see above. Original report retained for the
record:) With two monitors overlapping, pulling one CLOSER (e.g. 2 m →
1 m) does not bring it in front — it stays behind the farther monitor. Expected
(user's words): *"the one with the closest distance should be the one to remain
visible like in real life"*; for exactly-equal distance the user is happy with
"most-recently-active in front" (the current tie-break).

This is a **regression of Beta 5.2a post-merge wear-test fix #2**
(`XrealPOC2/XrealPOC2/BETA52A_NOTES.md` §"Post-merge wear-test fixes",
2026-07-16), which fixed exactly this by drawing back-to-front — sort by z
ascending, ties broken by `VirtualMonitor.lastSelectedTick` /
`Renderer.selectionTick` — and which the user then confirmed: *"the overlap is
fixed."* The renderer has **no depth buffer**, so paint order IS the layering;
any sort-key error shows up directly as wrong occlusion.

**Regression window: 2026-07-16 → 2026-07-25**, i.e. Beta 5.2y gaze-zoom
(`BETA52Y_NOTES.md`, 2026-07-21) is the prime suspect — it introduced
`zoomDepthFactor` and an effective draw position (`effPos`) in the draw loop
(`zoomMinDepthFactor = 0.45`, so zoom can pull a monitor to 45 % of its stored
depth). **Candidate hypothesis to verify, NOT a conclusion:** the `drawOrder`
sort may still key off the *stored* `position.z` while the monitor is actually
rendered at `effPos.z`, so visual depth and sort key have diverged. A wrong or
stale sort key would also explain manual distance changes being ignored.
Needs a Swift session to confirm against the code before fixing.

Fix must satisfy: nearer monitor always occludes farther (sort on the SAME
depth actually used to render), equal-depth ties keep the
most-recently-selected on top, and the 5.2a behaviours in that notes file
(dolly-on-distance-change, pure-depth default) must not regress. A regression
guard is worth considering, since this is the second time this surfaced.

**NEW OBSERVATION — not yet reproduced, DO NOT schedule yet (user-reported
2026-07-25, for 5.1 / the sleep-wake family).** After leaving the glasses
alone for a long time, the world orientation came back wrong. **The user's own
hypothesis, recorded verbatim in substance:** they had put the Mac to sleep
while wearing/holding the glasses, then set the glasses face-down on a table;
on wake, the app may have captured the *table* orientation (lenses pointing
down) as the reference/recenter baseline, so everything afterwards was
referenced to a head pose that never existed. User is explicit this is a
hypothesis, not a diagnosis: *"I'm not sure about this is just a hypothesis
and I'm not telling you this to test it now."* **Logged only — the agreed plan
order stands.**

Why the hypothesis is plausible (planning-session note, also unverified):
`Renderer.swift` holds a `referenceQuaternion` and captures it behind a
**stability gate** — the POC 1.5 / 4J-3c pattern of "wait until the quaternion
stops moving before taking the reference," with a `recenterTimeout` (2.5 s)
escape hatch precisely because a worn HMD may never hold still enough. Glasses
lying motionless on a table are the *most* stable input possible, so the gate
would pass instantly and latch that orientation. This mechanism is consistent
with the report, but nothing has been measured.

Cheap diagnostic to run when this IS scheduled — **distinguishes "bad
reference capture" from "tracking/drift failure"**: after the symptom appears,
press recenter (⌘⌥R). If a single recenter fully restores correct behaviour,
it's a reference-capture problem (this hypothesis) and not a tracking
regression. Also worth capturing: whether the glasses were worn or on a
surface at wake, and the reference quaternion at capture time (needs the
step-2 logging).

Likely the same **wake-path family** as the 07-13 sleep/wake unresponsiveness
bug — both should be looked at together in 5.1, after step 2's timestamped
logging lands, rather than as separate investigations.

**Riders added to 5.2a (user, 2026-07-13):** state-aware no-frame
placeholder (permission-required / adjusting / connecting — replaces the
POC 4A test image; root cause of user's sighting was missing Screen
Recording grant) + head-locked recenter overlay ("Hold still — adjusting…",
view-anchored on top of all monitors; the world-anchored 4J-3c toast is
missable during the one moment the world moves).

~~Next: Beta 5.2a → 5.2x → 5.0 → 5.1.~~ **Superseded 2026-07-25.** 5.2a DONE
and merged; 5.2y gaze zoom DONE and merged (`0a7e010`, `main` clean); 5.2x
CLOSED/retired (see above). **Current order — DECIDED WITH USER 2026-07-25 ("bugs → logging →
features"): (1)** occlusion-regression fix (independent, small, focused);
**(2)** the LOGGING SLICE of Beta 5.0 only — levels, runtime toggle,
wall-clock timestamps, verbose-dev/quiet-release — pulled forward on its
own because it is cheap, has a low wear-test burden, and is the hard
dependency for diagnosing the sleep/wake bug; **(3)** sleep/wake
unresponsiveness bug (07-13), now diagnosable; **(4)** remaining 5.2
features — 4th monitor, spectator/capture view, mirror-monitor polish;
**(5)** the REST of Beta 5.0 — renames (Xcode + Rust → Panorama), dev/prod
build split, PID auto-detect, `REPRODUCING.md`, uninstall/factory-reset
script; **(6)** Beta 5.1 robustness remainder (first-run ordering, pitch
head-follow bug, AV-2/3/5); **(7)** Beta 5.3 public release.

Rationale captured from the user: don't run a big validation pass over
behaviour already known to be broken — fix the known bugs first. Counter-
points accepted in exchange: the rename diff grows the longer step 5 waits,
and **per-session wear-tests stay as they are** (they are what caught the
occlusion bug, the off-centre dolly slide, and keep-apparent reading
backwards in stereo — fast attribution is why this convention holds). There
is no separate "test everything at the end" phase.

Note when picking up step 5: Beta 5.0's prompt predates the 4J-4 merge, so
its gate 0 (commit/merge 4J-4) is already satisfied — refresh the prompt
before running, and drop the logging work already done in step 2.

**Product expectation confirmed by user (2026-07-06, for 4I/4J):** when the
finished app runs, connected glasses should be hidden from the system entirely
(not visible as a monitor — 4H exclusive ownership), and instead the app's own
configuration lets the user ADD virtual monitors, positioned in space, reachable
by turning the head (4I virtual displays + 4J integration). Not current work —
recorded as the definition of done for the 4I/4J arc.

---

## FIX-1 — Display-arrangement guardian (interrupt track, added 2026-07-01)

**User-reported problem:** with a 4K main + secondary display, plugging in the
glasses randomly scrambles the configuration — glasses become main, main
mirrors the glasses, or the secondary mirrors the glasses. Non-deterministic
("displays have no memory about the glasses"). Secondary symptom, likely
downstream: the app window sometimes appears on the wrong display.

**Hypothesis:** macOS keys arrangement memory on a display fingerprint
(UUID/EDID+mode); the glasses' identity shifts (SBS toggles 1920×1080 ↔
3840×1080), so macOS treats each plug-in as an unknown display and applies
unpredictable defaults. Must be confirmed by logging `CGDisplayCreateUUIDFromDisplayID`
across replug/SBS cycles.

**Fix approach:** on launch and on every display-reconfig event, the app
normalizes the configuration via `CGBeginDisplayConfiguration` /
`CGCompleteDisplayConfiguration`: kill any mirroring involving the glasses
(`CGConfigureDisplayMirrorOfDisplay` → null), keep the user's original main
display as main (origin 0,0), place the glasses as extended, persist with
`kCGConfigurePermanently`. Then (and only then) place the app window on the
glasses display. Must run BEFORE 4H capture takes ownership.

**Exit criterion:** 5 consecutive plug-in cycles (mix of SBS-on and SBS-off
states) with zero manual fixes: main stays main, nothing mirrors, glasses end
extended, app renders on the glasses.

**Product note:** launch-time normalization only fixes things when the app
runs. If scramble-before-launch stays annoying, the product answer is a tiny
background helper / login item that watches for glasses connect — deferred to
product phase (fits POC 4J first-run UX).

Prompt: `FIX1_DISPLAY_CONFIG_PROMPT.md`. Notes: `FIX1_NOTES.md`.

---

## Audit-Verification track (AV) — added 2026-07-01

`CODE_AUDIT_2026-07-01.md` (two independent audit agents, findings verified
against code with file:line refs) produced a list of suspected bugs and
improvements. **Every finding is a hypothesis, not a confirmed bug.** Code was
written a certain way for reasons that may not be visible to an auditor —
several past "bugs" turned out to be deliberate (mag off, yaw-only billboard,
sign conventions).

**Rules for this track:**

1. **Reproduce first.** Each item starts with a verification step that tries
   to observe the bug in reality (wear-test, stress test, or targeted probe).
   No fix without reproduction, except pure doc-rot fixes.
2. **Check intent second.** Before fixing, search the POC notes for evidence
   the behavior was deliberate. If deliberate and still valid → close as
   "by design," note where. If deliberate but obsolete → fix.
3. **One batch per implementation session**, same discipline as POCs: exit
   criterion, notes file (`AV{N}_NOTES.md` in the Swift project folder),
   commit only with user approval.
4. Not reproducible → record the attempt and close. Don't fix ghosts.

### AV-1 — "Tracking dies silently or crashes" (audit C1, C2, C3, H1)

The highest-value batch; all four findings are one theme.

Verification probes:
- **C1:** quit app, leave glasses in SBS mode, relaunch → does head tracking
  work, or is the scene head-locked while the console prints quaternions?
- **C2:** fold the glasses on the desk ~1 min, unfold → does tracking resume
  or is orientation frozen forever?
- **C3:** unplug glasses mid-session → does the app crash (fatalError) or
  degrade gracefully?
- **H1** is design, not bug: after C2's fix, Swift needs a staleness/health
  signal from the FFI (plus optional auto-reconnect in the Rust run loop).

Exit criterion: all three probes produce graceful behavior (tracking works /
resumes / app survives unplug), and Swift can detect a dead IMU stream.

### AV-2 — Renderer texture lifetime + frames-in-flight (audit H2, improvement 2)

Verify: stress the capture (high-motion full-screen video + rapid head motion)
and look for tearing/corruption on the floating monitor. Inspect whether the
previous frame's CVMetalTexture can be released while the GPU reads it.
Fix if confirmed: release texture wrappers in `addCompletedHandler` + add a
2–3 deep in-flight semaphore.
Exit criterion: no tearing under stress; texture lifetime provably tied to GPU
completion.

### AV-3 — Display-reconfig + stream-death robustness (audit H3, H6)

Verify: (a) trigger a benign display mode change while attached — does the
`.beginConfigurationFlag` path cause a spurious teardown? (b) sleep/wake the
Mac mid-session — does capture recover or freeze on a stale frame?
Exit criterion: benign reconfigs don't tear down; sleep/wake recovers.

### AV-4 — Retina capture resolution (audit H4)

Verify: measure the captured texture size vs the display's pixel size (log
`config.width/height` vs `NSScreen.backingScaleFactor`); visually compare text
sharpness before/after a scale-factor fix.
Note: check POC 4B notes first — points-based capture may have been a
deliberate perf choice. If so, decide: quality vs bandwidth (maybe a toggle).
Exit criterion: text on the floating monitor is captured at native pixels, or
a documented decision not to.

### AV-5 — FFI blocking + medium/minor batch (audit H5, M1–M5, minors)

Verify H5 with a targeted probe (call `xreal_set_display_mode` while polling
orientation from another thread; measure worst-case stall). M-items and the
minor/cleanup list (stale comments, "four entry points" doc rot, force-unwraps,
pollIMU log spam, dylib load-path check via `otool -D`, etc.) are mostly
inspection-verifiable — batch them into one housekeeping session.
Exit criterion: each item either fixed or closed "by design" with a note.

### AV-6 — Presentation-time measurement (audit improvement 1)

Must land **before** trusting any Tahoe-bug frame-pacing data: the current
`POC4H[timing]` collector measures CPU callback cadence with wall clock, not
glass presentation time. Switch to `drawable.addPresentedHandler` +
`presentedTime` with `CACurrentMediaTime`.
Exit criterion: timing logs reflect actual presentation intervals.

### Deferred improvements (no verification needed, pick up opportunistically)

Adaptive prediction horizon (hardcoded 20 ms), aspect from drawable size,
dylib log callback, fusion tuning as options struct. These ride along with
whatever session touches the relevant file.

**Order:** AV-1 → AV-6 → AV-2 → AV-3 → AV-4 → AV-5. AV-1 first because POC 4I
work will constantly replug/reconfigure displays and needs tracking that
survives it. AV-6 early because it's tiny and gates the Tahoe-bug watch.

---

## POC 1 — Driver / IMU access — DONE

**Exit criterion (met):** program runs on Mac, glasses plugged in, prints orientation values that visibly change when tilted, runs 5+ minutes without dying.

**Headline result:** Approach A (`ar-drivers-rs`) worked after a one-line PID patch. ~1000 Hz raw accel + gyro stream, clean out-of-box calibration, no macOS permission prompts on the dev machine.

For full details see `POC1_HANDOFF.md` and `POC1_NOTES.md`.

**Approaches not tried** (stop-at-first-success):
- B: `punk-kaos/xrealmacdriver` — held in reserve.
- C: `adidoes/xrealair-sdk-macos` — same.
- D: Port from Linux driver — last resort.

---

## POC 1 mag sub-investigation — DONE

Triggered by POC 1 finding that `ar-drivers` doesn't emit `GlassesEvent::Magnetometer` for Air devices despite the variant existing.

**Result:** the magnetometer is present and streaming. Bytes flow in every 128-byte IMU packet at offsets 42–53 (12 bytes: `u16` mul + `u32` div + 3 × `i16-bizarre` axes). Scale factor observed constant at 32.0. Values move responsively under magnetic stimulus. The "non-trivially rotated" upstream TODO refers to the combination of axis swap (`(x,y,z) → (-x,-z,-y)`) plus online hard/soft-iron calibration via `xioTechnologies/Fusion` (the same library the Linux reference driver uses). Full details in `POC1_MAG_BYTES.md` and `POC1_MAG_FOLLOWUP.md`.

---

## POC 1.5 — Mag parse + Fusion library + iron calibration + drift measurement — DONE

**Headline result: PASSED with significant margin.** All five measured configurations sit between 0.15° and 0.39° peak axis-angle drift across 1-minute and 5-minute durations — comfortably under the 2° exit criterion.

### Measurements (from `POC1_5_NOTES.md`)

| # | Mode             | Warmup | Settle  | Measure | Peak axis-angle | Final axis-angle |
|---|------------------|--------|---------|---------|-----------------|------------------|
| 1 | mag-on-cal       | 90 s   | 27.7 s  | 60 s    | 0.15°           | 0.09°            |
| 2 | mag-on-uncal     | 10 s   | 3.0 s   | 60 s    | 0.30°           | 0.13°            |
| 3 | mag-on-uncal     | 10 s   | 3.0 s   | 300 s   | 0.29°           | 0.11°            |
| 4 | mag-off          | 10 s   | 5.7 s   | 60 s    | 0.39°           | 0.29°            |
| 5 | mag-off          | 10 s   | 3.0 s   | 300 s   | 0.29°           | 0.11°            |
| 6 | mag-on-cal (5min)| —      | —       | —       | (not run; extrapolated < 0.5°) |

Run 6 was deferred — it would have required a second hands-on rotation warmup, and the 60 s mag-on-cal result (0.15° peak) extrapolates far enough below 2° to be safe.

Sample rates: ~999.9 Hz for both accgyro and mag streams. Calibrated mag spans for run 1: x=22,784, y=24,928, z=22,752 LSB (~570% of "good span" target).

### Key findings (load-bearing)

1. **`fusion-ahrs` internal gyro-bias estimator solves drift on its own.** Mag-off 5-min drift is 0.29° peak. The ~0.005 rad/s gyro bias from POC 1 would integrate to ~1.5 rad without correction — the AHRS bias estimator fully compensates. The manual bias-compensator we'd planned for Phase 2 is dropped.
2. **Mag-on-uncalibrated ≈ mag-on-calibrated at rest.** Both produce 0.15–0.30° peak drift. Iron calibration adds nothing measurable for stationary use cases. The wave-the-glasses warmup UX drops from MVP.
3. **Adaptive settle after warmup is mandatory if you do calibrate.** First mag-on-cal smoke test produced 178° peak drift / 43° steady offset because the reference quaternion was captured before the AHRS finished converging from the warmup rotation. Fix: wait until quaternion is stable to within 0.1° over 3 s before taking the reference. ~28 s typical after vigorous warmup.
4. **Iron calibration with insufficient warmup is *worse* than no calibration.** Yaw-only rotation produces ~1k LSB spans (at-rest noise), which trains the calibrator on noise and produces "calibrated" values that are noise. Need full 360° rotations through all three axes.

### What's in the codebase as a result

- `vendor/ar-drivers/src/nreal_air.rs` — mag-emit patch (decodes 12 bytes at offset 42 with the bizarre-i16 algorithm; emits `GlassesEvent::Magnetometer` in raw device-frame values, no axis swap).
- `src/fusion.rs` — `MagCalibrator` (online min/max + center/divide apply; ~30 lines) and `FusionPipeline` (axes_swap → calibrator → axes_swap → AHRS update).
- `src/main.rs` — CLI: `xreal-imu-poc --mode raw|fused [--mag on-cal|on-uncal|off] [--warmup S] [--measure S]`.

### Two corrections from the original POC 1.5 plan worth noting

- `fusion-ahrs` uses camelCase variant names (`NxNzNy`, `PzPxPy`), not the all-caps form the plan wrote.
- `fusion-ahrs::calibrate_magnetic()` turns out to be a *batch estimator* (`fn(&[Vector3<f32>]) -> Result<...>`), not the per-sample apply we expected. `MagCalibrator` does both estimation and apply (center + per-axis divide) itself.

### Companion tasks status

- Upstream PID PR against `badicsalex/ar-drivers-rs` — still pending.
- Upstream mag-emit PR — also still pending. Both are small, low-risk, and would benefit the crate ecosystem.

### Open questions handed to POC 3

- **Drift under sustained head rotation** (not at rest) over multiple minutes — does mag-on-cal vs mag-on-uncal diverge once the AHRS uses mag for heading *recovery* rather than maintenance?
- **Drift while wearing the glasses** vs on the desk — body heat may change gyro bias and require the AHRS bias estimator longer to track.

### `nalgebra` version split (minor)

`ar-drivers` ships `nalgebra` 0.32; `fusion-ahrs` requires 0.34. They coexist; the bridge is reading `.x/.y/.z` from one and constructing a fresh `Vector3` of the other. No friction in practice. If more `nalgebra`-using crates get added, prefer 0.34 to keep one canonical type.

---

## POC 2 — Steady stereo image on the glasses display — DONE

**Exit criterion (met):** wearing the glasses with the Mac driving them in SBS 3D mode, a single floating white square appears in front of the user — not two squares, not ghost-doubled, no jitter.

### Headline result

Swift+Metal app on the Air 2 Pro's 3840×1080 SBS framebuffer fuses two centered white quads into a single floating square. Personal IPD calibration for this user: **offset = 0 px** (no adjustment needed — eyes align naturally with the optics at exactly-mirrored quad positions).

### Findings

- **SBS mode is engaged via the `+` button on the glasses.** Earlier work assumed there was no SBS button on the Air 2 Pro hardware. Wrong — the button just isn't labelled as such. Pressing `+` switches the display to 3840×1080 and SBS routing engages. (Original guess from older Xreal Air documentation about a different button was off.)
- **Restart the app after toggling SBS.** Display detection runs at launch via `NSScreen.screens` enumeration; if the screen resolution changes mid-run, the existing window doesn't resize. Killing and relaunching the app after pressing `+` is required.
- **Convergence at infinity is comfortable for offset = 0.** The user perceives the fused square as "floating in space against a grey background, far away." Mild vergence-accommodation conflict reported as "kinda weird" — normal first-time stereoscopic experience, brain adapts within minutes.
- **macOS menu bar appears on the glasses display.** Default multi-display behavior; hide with `NSApplication.shared.presentationOptions = .hideMenuBar` in the real app.
- **IPD adjustment is wired correctly.** Pressing `]` (outward shift) breaks fusion back into two squares, confirming the single-square view at offset 0 is genuine fusion, not artifact.

### What's in the codebase

`<repo-root>/poc-swift-display/XrealPOC2/`
- `Renderer.swift`, `Shaders.metal`, `ShaderTypes.h` — stripped-down Metal renderer drawing two white quads.
- `GameViewController.swift` — `MTKView` host.
- `AppDelegate.swift` — display detection, borderless fullscreen window placement, IPD-adjustment keyboard handler.

### Open questions for POC 3

- The fused square felt "far" (convergence at infinity). For the real app, do we want apparent screen distance at infinity, or closer (1–2 m)? Affects default IPD offset and per-window apparent depth.
- Mild vergence-accommodation conflict at infinity is tolerable for short sessions; need a wearing-it-for-an-hour comfort check before Phase 4 polish.

### POC 2.5 — programmatic SBS toggle (deferred)

The `+` button works for testing, so a programmatic toggle is no longer blocking. Still worth doing for the real app so users don't manually press the button on launch. Small Rust binary in `poc-rust-drivers/` that calls `ar-drivers`'s `set_display_mode(SBS)`; ~30 lines. Roadmap as a Phase 5 polish item.

---

## POC 3A-Rust — Rust dylib + C API — DONE

**Exit criterion (met):** `cargo build --release` produces `libxreal_imu.dylib` alongside all existing binaries, with four C symbols exported (verified by `nm`). A Rust-side test calls `xreal_init`, polls `xreal_get_orientation`, calls `xreal_get_angular_velocity`, calls `xreal_shutdown`, re-inits, re-shuts-down — all return 0, the orientation stream is alive, the angular velocity at rest matches POC 1's gyro bias, no NaNs.

### Headline result

The Rust pipeline now has a C-shaped wrapper that Swift can consume. Three extra cleanups landed in the same pass: gyro unit fix (`.to_degrees()` before `Ahrs::update`), `@rpath/libxreal_imu.dylib` install_name, and body-frame axis characterization.

**C API:**

```c
int xreal_init(void);                          // 0 ok / -1 already / -2 not found / -3 other
int xreal_get_orientation(float *out);         // 4 floats, WXYZ scalar-first
int xreal_get_angular_velocity(float *out);    // 3 floats, body-frame X/Y/Z in rad/s
int xreal_shutdown(void);                      // idempotent
```

**Axis mapping (gyro index → physical axis):**

| Index | Axis | Dominance ratio |
|---|---|---|
| `gx` (gyro[0]) | Pitch | 5.4× |
| `gy` (gyro[1]) | Yaw | 2.9× |
| `gz` (gyro[2]) | Roll | 2.1× |

Body frame: X across temples, Y vertical (top of frame when worn), Z lens-normal depth.

**Open question handed to POC 3B:** sign handedness is observed-from-first-half-motion only, not verified against right-hand rule. POC 3B's first concrete sub-task is a sanity check before world-lock math relies on signs.

Full details in `POC3A_NOTES.md`.

---

## POC 3A-Swift — Xcode build phase + bridging + Swift wrapper — DONE

**Exit criterion (met):** XrealPOC2 builds with the Rust dylib embedded, console streams quaternion values at 10 Hz, values change visibly when the glasses are moved. POC 2 SBS rendering unchanged.

### What landed

- Run Script build phase added (alwaysOutOfDate=1) that runs `cargo build --release` in the Rust project before Xcode's Sources phase.
- Embed Libraries copy phase with `dstSubfolderSpec=10` (Frameworks) and CodeSignOnCopy; `libxreal_imu.dylib` ends up at `XrealPOC2.app/Contents/Frameworks/libxreal_imu.dylib` and resolves via the `@rpath` install name set in POC 3A-Rust.
- `LIBRARY_SEARCH_PATHS` and `HEADER_SEARCH_PATHS` set at the target level pointing at the Rust project's `target/release/` and `include/` directories.
- Bridging header: `#import "xreal_imu.h"` added to `ShaderTypes.h` (which was already wired as the project's `SWIFT_OBJC_BRIDGING_HEADER`).
- `XrealIMU.swift` — Swift wrapper class with `init() throws`, `latestQuaternion() -> simd_quatf?`, `latestAngularVelocity() -> SIMD3<Float>?`, and `nonisolated deinit { xreal_shutdown() }`.
- 10 Hz `Timer` in `AppDelegate.swift` prints quaternion + angular velocity to the Xcode console.

### Build-config gotchas (worth knowing)

- **App Sandbox must be disabled** (`ENABLE_APP_SANDBOX = NO`) — IOKit HID access for USB is blocked by the sandbox. Consistent with our earlier decision to ship outside the App Store.
- **User Script Sandboxing must be disabled at project level** (`ENABLE_USER_SCRIPT_SANDBOXING = NO`) — the cargo build script needs filesystem access outside the build directory. Xcode 26 defaults this to YES.
- **`simd_quatf` initializer label is `r:` not `real:`** in Swift 6.2 / Xcode 26.
- **Xcode 26 debug builds use a stub binary + `.debug.dylib`** — `otool -L` on the main binary won't show third-party linkage; check the `.debug.dylib` to verify `@rpath/libxreal_imu.dylib` resolves.
- **pbxproj cannot be edited while Xcode is open** — corrupts state. Close Xcode, edit, reopen.

Full details in `POC3A_SWIFT_NOTES.md`.

## POC 3A sign closure — DONE

Closing the one real loose end POC 3A-Swift surfaced (the C header didn't document the axis sign convention even though the data existed in POC3A_NOTES.md). Three controlled rotation captures via `axis-probe`, sign of each dominant gyro component compared against right-hand-rule prediction:

| Axis | Test motion | RHR-expected | Observed | Verdict |
|---|---|---|---|---|
| gx (pitch, +X) | lenses forward → up | − | + | **inverted** |
| gy (yaw, +Y) | lenses forward → right | + | − | **inverted** |
| gz (roll, +Z) | right lens drops | − | − | **conformant** |

The mixed pattern is consistent with the `nreal_air` parser's per-axis remap (one axis negated, two swapped). The C header now documents this fully so POC 3B and the real app can rely on a complete contract. Concrete renderer-side recipe: when applying the AHRS quaternion as a Metal rotation in a right-handed coordinate system, negate the i and j components; leave k as-is. Verify visually and flip per-axis if anything turns out wrong.

Full details in the POC 3A sign-closure section of `POC3A_NOTES.md`.

---

## POC 3B — Wire the quaternion into a 3D scene, get the world-locked square

Depends on POC 3A-Swift. This is the make-or-break test.

**Exit criterion:** wearing the glasses, the floating square stays *world-locked* — turn your head and the square stays put in space. No perceptible shake at rest. No perceptible lag during smooth head turns.

**What to measure:**

- Perceived shake at rest (rough scale: none / barely / mildly distracting / unusable).
- Perceived lag during quick head turns (same scale).
- Yaw drift over a few minutes of normal use — sanity check on POC 1.5's drift numbers in a real rendering context.

**Sub-steps:**

1. **Sign sanity check.** Before doing world-lock math, write a quick debug overlay that prints `roll / pitch / yaw` extracted from the quaternion. Rotate the glasses through a positive yaw (twist them right), confirm the yaw value increases (not decreases). Same for pitch and roll. Flip whichever axis is inverted — either at the gyro input to `Ahrs::update` (sign on gx/gy/gz) or at the quaternion-to-camera step.
2. **Replace static quads with a 3D scene.** A single square at fixed world position (~2 m forward, e.g. world coord `(0, 0, -2)`), two cameras separated by IPD distance, both rotated by the head quaternion's inverse (so the world stays fixed relative to the head's start orientation).
3. **Recenter hotkey.** Bind a key to "reset the world frame to current head yaw." Useful UX control, also a fallback if yaw drifts noticeably during long sessions.

---

## POC 3C — Latency + motion prediction

Depends on POC 3B passing.

**Goal:** measure end-to-end IMU-sample-to-pixel latency and extrapolate the quaternion forward by that interval before rendering. Reduces "screen sliding under me" feel during head motion.

- Measure latency with a rough method (e.g., add a debug counter that timestamps both IMU samples and frame submissions; eyeball the average gap).
- Use the latest angular velocity to compute `predicted_q = current_q * exp(0.5 * Δt * angular_velocity_quat)`.
- Compare feel before/after.

---

## POC 3D — Sub-tests: sustained rotation, wearing vs desk

Depends on POC 3B passing.

- **Sustained-rotation drift.** Compare mag-on-uncalibrated (current default) vs mag-on-calibrated (re-enable `MagCalibrator`) over several minutes of continuous head movement. If they diverge meaningfully, iron calibration comes back onto the MVP path and Phase 5 gets the wave-the-glasses UX added back.
- **Wearing vs desk.** Run drift measurement on the desk, then with glasses worn. Body heat / motion may affect AHRS bias estimation. POC 1.5 measurements were desk-only.

---

## POC 4 — Virtual displays — DEPRIORITIZED

Not on the path to the MVP. Tracked here because the user wants the option of "both modes" (window capture and virtual displays) in a later version of the app.

When and if we revisit:

- **Approach A:** Install BetterDisplay (free), create a virtual screen, capture it with ScreenCaptureKit, confirm the captured frames contain what was put on that virtual screen. Reference: https://github.com/toho-stdio/sidecar-portrait-macos.
- **Approach B:** BetterDummy if A fails.
- **Approach C:** Write our own DriverKit dext. Substantial; only if A and B fail.

Skipped for now because window capture (the MVP path) already gives a strictly better experience than Nebula's stacked-monitor model for the user's stated workflow.

---

## Decisions deferred until after POCs

Carried forward; updated where POC 1, the mag sub-investigation, and POC 1.5 resolved them.

- **Final app language.** Default Swift. Driver layer specifically is open: keep Rust (`ar-drivers-rs` + `fusion-ahrs` + `MagCalibrator`, via XPC) vs port the whole stack to Swift IOKit + Swift fusion. POC 3 will inform.
- **Driver/fusion integration strategy.** Wrap the Rust stack as an XPC service, or port to Swift. Decide after POC 3 measurements show whether 1 kHz IPC is a real bottleneck.
- ~~**Fusion library FFI binding.**~~ Resolved: `fusion-ahrs` v0.4.0 pure-Rust crate; no FFI needed.
- ~~**Iron calibration on the MVP path.**~~ Resolved: not on the MVP path. Default to mag-on-uncalibrated; revisit only if POC 3 surfaces a sustained-rotation problem.
- ~~**Manual gyro-bias compensator.**~~ Resolved: `fusion-ahrs` handles it internally.
- **Whether to support virtual displays.** Deprioritized to post-MVP. User's stated preference is "both eventually." Window capture first.
- **Target macOS version.** Default macOS 13 as a baseline; dev target is 26.3.1.
- **App distribution.** App Store vs notarized direct. Doesn't matter until we ship.
- **Window placement UX.** Don't design before feeling the rendering. POC 3 informs.
- **Upstream PRs** for PID widening and mag-emit on `ar-drivers-rs`. Still pending. Both small, both useful for the ecosystem, neither blocking.

## What we'll know when POC 2 + POC 3 are done

POC 1.5 already answered:
- ✓ Mag pipeline produces stable yaw drift well under the 2° target at rest (0.15–0.39° across all configurations).
- ✓ `fusion-ahrs` handles gyro bias internally.
- ✓ Iron calibration is not needed for at-rest use.

Still to learn:

- Personal IPD calibration (POC 2).
- End-to-end latency from IMU sample to display, which sets the motion-prediction budget (POC 3).
- A working stereo rendering pipeline on the glasses, driven from a Swift+Metal app (POC 2).
- Whether the world-locked-square test feels noticeably better than Nebula (POC 3) — the make-or-break test.
- Whether sustained head rotation needs iron calibration after all (POC 3 sub-test).
- Whether wearing the glasses changes the AHRS bias estimator's behavior (POC 3 sub-test).

## Working log template

For each POC, keep a file like `POC{N}_NOTES.md` in this folder:

```
## Setup
- Mac model, macOS version
- Glasses model, firmware version (if knowable)
- Cable / adapter used
- Toolchain versions

## Attempts
### Attempt 1: <approach name>
- Steps taken
- Result: <worked / failed>
- Error or output: <verbatim>
- Notes

### Attempt 2: ...

## Measurements
- Numbers, with units

## Conclusion
- Which approach is the way forward
- Open questions to take into the next POC
```

The log survives; the POC code is throwaway. The cumulative knowledge across all POCs is the foundation the real app gets built from.
