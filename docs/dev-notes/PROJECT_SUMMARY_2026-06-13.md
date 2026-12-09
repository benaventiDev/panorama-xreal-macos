# Xreal Mac AR App — Project Summary (2026-06-13)

A complete snapshot of the project for a fresh session. This is a
plain-language summary. The authoritative detail lives in the handoff docs and
per-POC notes referenced at the end.

---

## 1. What we're building

A macOS app to replace Xreal's deprecated Nebula Mac app, for **Xreal Air 2 Pro**
glasses (USB-C, 3840×1080 side-by-side display, USB HID for the motion sensor,
3DoF rotation-only — no positional tracking).

Three problems with Nebula that motivate the project:
1. It forced a mirrored display.
2. It forced a horizontal monitor layout.
3. Its image was shaky/unstable.

**The core product idea (important):** the glasses are not just a Mac monitor.
They are a small viewport into a much larger virtual workspace — *"like an 8K
monitor seen through a hole in a piece of paper."* Virtual displays should be
bigger than the glasses' physical pixel area (target 5120×1440 or larger),
navigated by turning your head.

**Status: still in proof-of-concept (POC) phase, not product phase.** Each POC
answers one specific unknown before any real app is built.

---

## 2. Tech stack

**Rust side** (`poc-rust-drivers/`): reads the glasses' motion sensor over USB
at ~1000 Hz, fuses it into a stable orientation, and exposes it to Swift as a
small C library (`libxreal_imu.dylib`). Uses a patched `ar-drivers-rs` plus the
`fusion-ahrs` sensor-fusion library and a small custom magnetometer calibrator.
Currently runs with the magnetometer off (that removed the yaw-drift problem).

**Swift side** (`poc-swift-display/XrealPOC2/`): AppKit + Metal +
ScreenCaptureKit. Renders a stereo (side-by-side) 3D view on the glasses,
shows the Mac's screen on a floating "monitor" that stays locked in space as
you turn your head, and captures the Mac screen live with zero-copy textures.
Unsandboxed app (required for USB access), signed and distributed directly to a
small group — not via the App Store. Built with Xcode 26 on macOS 26.3.1
(Apple Silicon).

---

## 3. Who does what (working model — this matters)

- **Planning / investigation** happens in the **Claude Code desktop app**
  (this environment). It reads docs, does research, and writes markdown
  (prompts, notes, planning docs). It cannot build Xcode, run git on the real
  repo, or test on the glasses.
- **Coding / building / POC trials** happen in the **Claude Code extension
  inside Xcode** (or VS Code), which runs on the Mac with full project access.
- The flow: planning session writes a markdown prompt → user pastes it into
  the Xcode extension → that session codes, builds, and drives the wear-test →
  writes a notes file → planning session reads it and verifies.

Standing rules: the planning session never edits source files (only planning
docs and prompt files); implementation sessions commit only with explicit user
approval; never advance to the next POC before the current one is verified;
always use absolute paths; when unsure, stop and ask rather than guess.

---

## 4. What's completed (all done and working)

- **POC 1** — USB driver reads the motion sensor at ~1000 Hz. Done.
- **POC 1 (mag)** — confirmed the magnetometer data is present and decoded it. Done.
- **POC 1.5** — sensor fusion + drift measurement: orientation drifts only
  0.15°–0.39° over 5 minutes (target was under 2°). Done, passed with margin.
- **POC 2** — steady stereo image on the glasses; personal eye-alignment (IPD)
  offset is 0 for this user. Done.
- **POC 3A** — packaged the Rust code as a C library and wired it into the
  Swift app; characterized the sensor's axes and signs. Done.
- **POC 3B** — the floating square stays locked in world space as you turn your
  head. This was the make-or-break test. Done.
- **POC 3C** — motion prediction (~20 ms look-ahead) reduces lag. Done.
- **POC 3-RE** — reverse-engineered Nebula: it uses a custom Kalman filter, not
  the simpler approach we use. Informed our drift fixes. Done.
- **POC 3 mag-off** — turning the magnetometer off eliminated the yaw drift;
  user confirmed "it works now." Done.
- **POC 4A–4C** — textured movable rectangle → live screen capture on the AR
  quad → pure-black background for a see-through AR effect. Done.
- **POC 4D** — polish: hid the menu bar, added billboard mode. Done.
- **POC 4E** — resize control (`=`/`-`) and yaw-only billboard (screen stays
  level when you tilt your head, which the user loves). Done. This is the
  current renderer state.
- **POC 4F** — auto-setup on launch: engages side-by-side mode and attaches to
  the glasses display automatically. Done, with one caveat: a one-time macOS
  "Use as: Extended Display" setting per display is still required.

---

## 5. What was abandoned (kept documented on purpose)

- **POC 4G** — tried bundling the third-party app **BetterDisplay** to create
  virtual displays automatically. The technology worked end-to-end, but the
  first-run setup was ~13 manual steps — too complicated to ship. The user
  halted it. We keep the writeups (`POC4G_*` notes) so we don't repeat this
  approach. The leftover BetterDisplay code/binaries are being removed from the
  working tree (see §7).

---

## 6. What's pending (the queue ahead)

- **POC 4H (current) — exclusive display ownership.** Make macOS stop treating
  the glasses as a normal monitor. After this, the glasses won't appear in
  System Settings → Displays, the cursor can't drift onto them, and other apps
  won't see them — the glasses become a pure AR render target. The technique is
  Apple's `CGDisplayCapture` API. Research and verification are **done**; a
  fresh implementation prompt is **written and ready**; it has **not been run
  yet**.
- **POC 4I — virtual displays.** Create our own large virtual displays
  (target 5120×1440+) using a private Apple API, following BetterDummy's
  MIT-licensed pattern (no system extension needed). Comes after 4H.
- **POC 4J — full integration + first-run UX.** Combine exclusive ownership +
  virtual displays into a smooth "install, click Allow once, plug in glasses,
  see your workspace in AR" experience.
- **POC 4I-floating-window (separate track)** — capture a single app window
  (e.g. one Chrome window) floating independently of any monitor.

---

## 7. Challenges we've hit

- **Yaw drift** — the view slowly slid off-center. Root cause was the
  magnetometer feeding a biased "north" into the fusion filter. Fixed by
  turning the magnetometer off.
- **Axis/sign confusion** — the sensor's pitch/roll/yaw signs didn't match the
  math convention; took several rounds to get world-locking correct.
- **macOS treats the glasses as a desktop monitor** — cursor wanders onto them,
  they show in Displays settings, and a one-time "Extended Display" dialog
  fires on plug-in. POC 4H is specifically about solving the first two;
  the dialog itself fires at the OS level before our app sees the display, so
  the one-time per-display setting is still required.
- **BetterDisplay bundling (POC 4G)** — worked technically but had unacceptable
  first-run friction; abandoned.
- **macOS 26 Tahoe timing bug (watch item)** — a reported OS-level bug can
  halve frame rates for precise presentation timing on Apple Silicon (confirmed
  26.0–26.2; user is on 26.3.1, status unknown). If POC 4H shows bad frame
  pacing, suspect this first, not the capture code.
- **Session/environment confusion (process, now resolved)** — an earlier
  implementation prompt was pasted into a sandboxed desktop session that can't
  build Xcode, so it "complained." The fix: implementation prompts go into the
  Xcode extension, not the desktop app (see §3).

---

## 8. Next steps (in order)

1. In the **Xcode Claude Code extension**, run the POC 4H implementation prompt
   at `<repo-root>/POC4H_IMPLEMENTATION_PROMPT_SWIFT.md`.
2. **Step 1 cleanup (agreed with user):** keep the POC 4G writeup notes
   (`POC4G_SESSION_NOTES_INCOMPLETE.md`, `POC4G_VIRTUAL_DISPLAY_NOTES.md`) and
   the two POC 4H research notes; commit those four as a documentation-only
   commit; stash everything else POC-4G (BetterDisplay app, DMGs, Vendor/,
   `VirtualDisplayManager.swift`, and the POC 4G code edits) so it's
   recoverable but out of the way. Principle: notes survive, code is throwaway.
3. Implement the capture flow, build clean, and run the interactive wear-test.
   The headline test: the glasses must **not** appear as a display anywhere and
   the cursor must **not** be able to enter them. Also check frame timing
   (Tahoe bug watch) and clean unplug/replug cycles.
4. The implementation session writes results to
   `<repo-root>/poc-swift-display/XrealPOC2/POC4H_NOTES.md`.
5. Back in a planning session, read that notes file, verify the exit criteria,
   update the planning doc, then decide on POC 4I. **Do not skip verification;
   do not start POC 4I before POC 4H is confirmed closed.**

---

## 9. Key files and locations

- **Project root:** `<repo-root>/`
- **Swift project:** `.../poc-swift-display/XrealPOC2/`
- **Rust drivers:** `.../poc-rust-drivers/`
- **Full prior handoff (primary bootstrap):** `.../MAIN_SESSION_HANDOFF.md`
- **This session's addendum (environment model + POC 4H decisions):**
  `.../MAIN_SESSION_HANDOFF_ADDENDUM_2026-06-13.md`
- **POC 4H implementation prompt (ready to run):**
  `.../POC4H_IMPLEMENTATION_PROMPT_SWIFT.md`
- **POC 4H research + verification (source of truth):**
  `.../poc-swift-display/XrealPOC2/POC4H_RESEARCH_NOTES.md` and
  `POC4H_RESEARCH_VERIFICATION_NOTES.md`
- **Planning docs:** `.../planning/xreal-mac-app-pocs.md` and
  `xreal-mac-app-design.md`
  (note: the running-order block in the POCs doc still uses old POC 4G/H/I
  numbering — current mapping is 4G = abandoned BetterDisplay, 4H = exclusive
  ownership, 4I = virtual displays, 4J = full integration).
- **Per-POC notes:** each POC has a `POC{N}{LETTER}_..._NOTES.md` file in the
  relevant subfolder.

---

## 10. Current state in one line

Everything through POC 4F is done and working; POC 4G was abandoned (but
documented); POC 4H (exclusive display ownership) is fully researched with a
ready-to-run implementation prompt but has **not been executed yet** — that is
the immediate next action, to be run in the Xcode Claude Code extension.
