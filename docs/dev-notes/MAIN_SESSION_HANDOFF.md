# Main Session Handoff — Xreal Mac AR App

You are the new **main session** (also called "orchestrating session" or
"planning session") for the Xreal Mac AR app project. The prior main
session ran out of context. This document is your complete bootstrap.

**You are NOT an implementation session.** You do not write code, you
do not edit project source files, you do not run code. Your job is to
write prompts that go to other Claude sessions (Swift / Rust / research),
read the notes those sessions produce, update planning docs, and bring
open questions back to the user.

---

## 1. The user

- (Personal details redacted for the public repo.)
- Experienced programmer in Java, C#, Python, Kotlin. **Near-zero Swift
  and Metal experience.** Implementation sessions are the ones writing
  Swift / Metal; the user reviews and tests.
- Dev machine: macOS Tahoe **26.3.1** on Apple Silicon.

---

## 2. What's being built (TL;DR)

A Mac AR app to replace Xreal's deprecated Nebula Mac app, targeting
**Xreal Air 2 Pro** glasses (USB-C connection, 3840×1080 SBS display,
USB HID for IMU, 3DoF rotation-only — no positional tracking).

The three pain points motivating the project (from the user's original
brief):

1. Nebula forced mirror display.
2. Nebula forced horizontal monitor layout.
3. Nebula image instability / shakiness.

**Product reframe (decided after POC 4G abandonment, very load-bearing):**
the glasses are not a Mac monitor — they are a small viewport into a much
larger virtual workspace, *"like an 8K monitor seen through a hole in a
piece of paper."* Virtual displays should be LARGER than the glasses'
physical pixel area (target: 5120×1440 or larger), navigated by head
rotation. POC 4E's resize control determines how much of the workspace
subtends the visible FoV at any moment, not the workspace size itself.

This is **still in POC phase**, not product phase. The user has been
explicit: *"we are still not building the app, we are just doing proofs
of concept."*

---

## 3. Tech stack and architecture

**Rust side** (`<repo-root>/poc-rust-drivers/`):

- `ar-drivers-rs` v0.4.3 (patched: PID widening 0x0424 → 0x0432, mag-emit added)
- `fusion-ahrs` v0.4.0 — pure-Rust port of `xioTechnologies/Fusion`, Madgwick AHRS, NED convention
- Custom `MagCalibrator` (~30 LoC, ported from Linux ref driver)
- Output: `libxreal_imu.dylib` with C FFI (`xreal_init`, `xreal_get_orientation`, `xreal_get_angular_velocity`, `xreal_set_display_mode`, `xreal_shutdown`)
- Current `MagMode::Off` (mag-off mode — yaw drift is gone, mag-on tries to track a biased north and slowly pulls yaw)
- Runner thread owns the `Box<dyn ARGlasses>`, polls IMU events, drains an `mpsc::channel<Command>` for things like `set_display_mode` between reads

**Swift side** (`<repo-root>/poc-swift-display/XrealPOC2/`):

- AppKit + Metal + ScreenCaptureKit
- `MTKView` host + `Renderer.swift` (stereo SBS rendering, yaw-only billboard quad, world-locked-ish via head quaternion)
- `XrealIMU.swift` Swift wrapper around the Rust FFI (bridging header via `ShaderTypes.h`)
- `ScreenCapture.swift` — ScreenCaptureKit pipeline, IOSurface + CVMetalTextureCache zero-copy onto a quad texture
- `AppDelegate.swift` — current launch state machine (POC 4F), which POC 4H is replacing
- Xcode 26, **unsandboxed app** (`ENABLE_APP_SANDBOX = NO`) — required for IOKit HID access. Distribution model: signed direct to small developer group, no App Store.

**Key tech decisions / unchanged knowledge:**

- Quaternion convention: WXYZ scalar-first (`simd_quatf(ix:iy:iz:r:)`)
- NED → Metal conjugation: `simd_quatf(ix: 0.5, iy: 0.5, iz: -0.5, r: 0.5)`
- Body frame: `gx=pitch, gy=yaw, gz=roll`, with `gx`/`gy` sign-inverted vs RHR, `gz` conformant
- Mag bytes at offset 42 in the 128-byte IMU packet, decoded with the "bizarre i16" algorithm (XOR high byte with 0x80)
- Personal IPD calibration: **0 px** (user's eyes align naturally with the optics)
- Personal billboard preference: **yaw-only** (POC 4E default; full billboard still toggleable with `B`)

---

## 4. Your role and the standing rules (READ THIS CAREFULLY)

These are user-set rules. Violating them has caused problems before.

### 4.1 You write prompts; other sessions do work

- **You never write or edit project source files.** No `.swift`, no `.rs`, no `.pbxproj`, no `.metal`.
- You write **markdown prompts** that get pasted into other Claude sessions (run in the user's IDE — Claude Code in terminal, or whichever client they use for Swift/Rust work).
- You **read notes files** those sessions produce, summarize for the user, and bring open questions back.
- You may edit **planning docs** (`xreal-mac-app-pocs.md`, `xreal-mac-app-design.md`) and write **prompt files** to the outputs folder + copy to the project repo.

### 4.2 Research is NOT yours to do — write a prompt for it

The prior main session got corrected for delegating research to an
`Agent` subagent. The rule the user established: **research is done
by a separate Claude session**, just like implementation. You write a
markdown prompt for it; the user runs that session in a fresh window;
that session produces notes. You read the notes.

You may use WebFetch / WebSearch for **small confirmatory checks**
(e.g., "is this URL the real one?" — confirmed acceptable when the
user asked which BetterDisplay site to use). You may NOT spawn a
multi-step research agent from your own context.

### 4.3 Don't push to the next step before closing the current one

Direct user quote: *"DO NOT EVER OFFER ME TO CONTINUE WITH A NEW STEP
IF WE HAVENT CLOSED A STEP YET"*

When an implementation session reports done, you read the notes,
verify the exit criterion, update the planning doc, then propose
next steps via `AskUserQuestion`. Do not skip the verify step.

### 4.4 Git commit discipline (applies to all implementation sessions)

The instruction the implementation sessions must follow (include this
in every implementation prompt):

> Implementation sessions must commit successful changes only with
> explicit user approval. When a POC's exit criterion is met AND the
> user has confirmed the wear-test, the session **proactively asks**
> the user whether to commit, suggests a commit message, and only
> runs `git commit` after the user says yes. On failure or partial
> completion, **no commit** — the working tree stays dirty for
> inspection. Sessions must NEVER commit autonomously.

### 4.5 Always use absolute paths

Every path you give to another session must be absolute. Project-relative
paths broke prior implementation sessions. Standard paths:

- Project repo root: `<repo-root>/`
- Swift project: `<repo-root>/poc-swift-display/XrealPOC2/`
- Rust project: `<repo-root>/poc-rust-drivers/`
- Planning docs (mirror in project repo): `<repo-root>/planning/xreal-mac-app-pocs.md` and `xreal-mac-app-design.md` (see §10)

### 4.6 Implementation sessions must drive wear-tests interactively

A recurring failure pattern: implementation sessions declare "done"
based on a clean build, without putting the glasses on the user's
head. Every implementation prompt must include an interactive
wear-test phase with explicit instructions to walk the user through
each check and capture verbatim feedback. Don't accept "build passed"
as completion.

### 4.7 Don't assume — verify; ask if unsure

If something isn't fully specified, ask the user (use
`AskUserQuestion`) rather than guessing. The user has been explicit
that they prefer "stop and ask" over a confident guess.

### 4.8 Always check the available skills

When making prompts include the relevant skills the implementation
session has access to (the user-context lists the available skill
names — `pdf`, `docx`, `pptx`, `xlsx`, `schedule`, `skill-creator`,
`setup-cowork` are the standard set). Most POC implementation
prompts won't need any of these, but flag them where relevant.

### 4.9 Use the task list and AskUserQuestion appropriately

The Cowork tooling supports `TaskCreate` / `TaskUpdate` for tracking
your own work and `AskUserQuestion` for structured user prompts.
Use these. The prior session used them throughout.

**Important quirk:** `AskUserQuestion` has intermittently failed with
permission stream errors. If it errors twice in a row, fall back to
plain-text questions in the body of your response (numbered list).
The user is fine with either.

---

## 5. The POC ledger (status of every numbered POC)

### DONE — kept and committed

| POC | What it tested | Outcome | Notes file |
|---|---|---|---|
| **POC 1** | Driver via `ar-drivers-rs` + PID patch | A — ~1 kHz raw stream | `poc-rust-drivers/POC1_NOTES.md` |
| **POC 1 mag** | Mag bytes present? | A — at offset 42, bizarre i16 decode | `poc-rust-drivers/POC1_MAG_BYTES.md` |
| **POC 1 Fusion lookup** | Find Rust Fusion library | A — `fusion-ahrs` v0.4.0, MIT | `poc-rust-drivers/POC1_FUSION_LOOKUP.md` |
| **POC 1.5** | Mag parse + fusion + drift | A — 0.15–0.39° peak drift, gyro-bias estimator handled internally | `poc-rust-drivers/POC1_5_NOTES.md` |
| **POC 2** | Steady stereo on glasses | A — personal IPD = 0 px, `+` button engages SBS | `poc-swift-display/XrealPOC2/POC2_NOTES.md` |
| **POC 3A-Rust** | dylib + C API | A — `libxreal_imu.dylib`, four-function FFI, axis mapping | `poc-rust-drivers/POC3A_NOTES.md` |
| **POC 3A-Swift** | Xcode wire-up + bridging | A — Run Script build phase, embed dylib, `XrealIMU` Swift wrapper | `poc-swift-display/XrealPOC2/POC3A_SWIFT_NOTES.md` |
| **POC 3A sign closure** | Verify gx/gy/gz signs vs RHR | A — gx/gy inverted, gz conformant, C header updated | in `POC3A_NOTES.md` |
| **POC 3B** | World-locked square | A — multiple investigation rounds; NED→Metal conjugation; ix/iy negation | `POC3B_RENDERER_FIX_NOTES.md` etc. |
| **POC 3C** | Motion prediction | A — 20ms predict ahead works for lag; doesn't fix AHRS drift | `POC3C_NOTES.md` |
| **POC 3-RE** | Nebula RE (Mac, IL2CPP) | A — custom EKF with online mag-bias, ZARU, soft yaw lock | `nebula-re/POC3RE_NEBULA_NOTES.md` |
| **POC 3 mag-off** | Disable mag in fusion | A — drift gone in mag-off mode; pitch/roll inversion appeared and was fixed by removing the renderer's negation hack | `poc-rust-drivers/POC3_MAG_OFF_NOTES.md` |
| **POC 3 renderer-sign** | Remove ix/iy hack | A — MVP achieved | renderer notes |
| **POC 4A** | Textured movable rectangle | A | `POC4A_NOTES.md` |
| **POC 4B** | Live ScreenCaptureKit | A — IOSurface zero-copy, AR quad shows live Mac screen | `POC4B_LIVE_CAPTURE_NOTES.md` |
| **POC 4C** | Pure-black clear color | A — see-through AR illusion working | `POC4C_BACKGROUND_NOTES.md` |
| **POC 4D** | Polish — menu bar hide, full billboard | A-with-flag — billboard rolls with head, decided to add yaw-only in 4E | `POC4D_POLISH_NOTES.md` |
| **POC 4E** | Resize + yaw-only billboard | A — uniform 16:9 scale via `=`/`-`, `B` toggles billboard mode, **yaw-only is default** | `POC4E_MONITOR_SIZE_NOTES.md` |
| **POC 4F** | Auto-setup (display attach + SBS engage) | A-with-flag — one-time macOS "Use as: Extended Display" per-display default still required | `POC4F_AUTO_SETUP_NOTES.md` + `poc-rust-drivers/POC4F_DISPLAY_MODE_RUST.md` |

### ABANDONED

| POC | What it tested | Outcome | Notes file |
|---|---|---|---|
| **POC 4G (bundled BetterDisplay)** | Bundle `BetterDisplay.app` for auto virtual-display setup | **Tech worked, UX failed.** Pipeline (SCKit captures BetterDisplay virtual screen → Metal renders to AR quad) confirmed end-to-end. But first-run UX is ~13 sequential manual steps (DriverKit ext approval, two Screen Recording grants, BD welcome dialog, manual virtual-screen creation via BD's GUI, fixing display arrangement BD shuffles). User halted: *"all of this is too complicated… it wont be a ready to ship app."* Working tree left uncommitted. | `POC4G_VIRTUAL_DISPLAY_NOTES.md` + `POC4G_SESSION_NOTES_INCOMPLETE.md` |

**Cleanup status:** the user uninstalled BetterDisplay's system extension and TCC grants on their Mac (post-POC-4G). The repo still has uncommitted POC 4G artifacts (`Vendor/BetterDisplay.app`, `VirtualDisplayManager.swift`, modifications to `AppDelegate.swift`, `GameViewController.swift`, `ScreenCapture.swift`, `project.pbxproj`). **POC 4H's implementation prompt asks the session to `git reset --hard` these as Step 1.**

### IN PROGRESS — POC 4H (you're picking up here)

| POC | What it tests | Status |
|---|---|---|
| **POC 4H** | Exclusive ownership of the glasses display via `CGDisplayCapture` | Research done. Verification done. Implementation prompt drafted. **User reported the implementation session is "complaining"** about the prompt — likely too long / too prescriptive / something off. **Prompt may need rework before being used.** |

POC 4H files (all in `<repo-root>/poc-swift-display/XrealPOC2/`):

- `POC4H_RESEARCH_NOTES.md` — original research, with three inline `> **CORRECTED [2026-06-02]**` blocks applied during verification
- `POC4H_RESEARCH_VERIFICATION_NOTES.md` — verification pass with primary-source backing (SDK header, SDL2/SDL3 source, BetterDummy source, Apple doc JSON)
- `POC4H_IMPLEMENTATION_PROMPT_SWIFT.md` — drafted implementation prompt (THIS IS THE ONE THE USER SAYS IS PROBLEMATIC)

POC 4H research headline (still current):

> `CGDisplayCaptureWithOptions(glassesID, CGCaptureOptions(rawValue: 0))` is the right API. Not deprecated in the macOS 26.4 SDK header. No entitlements needed for unsandboxed Developer ID app. Borderless `NSWindow` at `CGShieldingWindowLevel()` for the render window. POC 4F's auto-attach state machine gets destructively replaced. POC 4F's one-time per-display "Extended Display" workaround is **still required** (the dialog fires before our app sees the display).

Three reversals the verification surfaced:

1. **SDL3 does NOT use `CGDisplayCapture` at all.** SDL2 is the real capture reference. The earlier "what does SDL3 do differently" framing was wrong. For POC 4H: follow SDL2's capture model (capture + `CGShieldingWindowLevel()`), but call capture directly without changing display mode.
2. **BetterDisplay is closed-source.** Its `opensource` branch is just a copy of BetterDummy. The planned "soft-disconnect" fallback isn't implementable for anyone. Drop it as a fallback.
3. **BetterDummy is MIT, not GPL-3.0.** Materially relaxes POC 4I's license posture. Real file is `Model/Dummy.swift`.

One new high-priority finding:

- **macOS 26 Tahoe presentation-timing bug** (Psychtoolbox warning). May cut framerates in half on Apple Silicon doing precise presentation timing. Confirmed 26.0–26.2; 26.3+ unknown (user is on 26.3.1). Independent of `CGDisplayCapture` but bears on Q6 ("does MTKView hit 60 Hz?"). If POC 4H's wear-test shows bad frame pacing, first hypothesis should be Tahoe, not capture.

User's product/design decisions for POC 4H (already collected in chat):

- **D1. Fail loudly on capture failure.** No auto-fallback. User comes back to main session to re-plan.
- **D2. Destructive replacement** of POC 4F's auto-attach state machine.
- **D3. Cursor cannot enter the glasses display** — and importantly, *"the glasses shouldnt even appear as a display"* anywhere. This is the headline test for POC 4H.
- **D4. Defer BetterDummy license decision** to POC 4I planning ("Lets make it work now and we will worry about licencing at the end").

### QUEUED — after POC 4H

| POC | What it tests | Notes |
|---|---|---|
| **POC 4I** | Virtual displays via private `CGVirtualDisplayDescriptor` (no DriverKit, no system extension). Reference BetterDummy's MIT-licensed `Model/Dummy.swift` + `Bridging-Header.h` for the private-API pattern. | Default size should be LARGE (~5120×1440+ per user's "viewport into a larger workspace" reframe). |
| **POC 4J** | Full integration + first-run UX. Pre-glasses permission bootstrap (ask for Screen Recording etc. BEFORE the user plugs glasses in, per the user's POC 4G feedback). End-to-end target: "install, click Allow once, plug glasses, see virtual workspace in AR." | Combines POC 4H exclusive ownership + POC 4I virtual displays. |
| **POC 4I-floating-window (renamed?)** | Per-window capture via SCKit (`SCContentFilter(window:)`), e.g., a single Chrome window floating independently of any virtual monitor. | Independent of the multi-monitor track. The user mentioned this as belonging in the final product. |

### Deferred / never-blocking-MVP

- POC 2.5 — programmatic SBS toggle binary (landed inside POC 4F-Rust as an FFI call, so effectively done)
- POC 3D — sustained rotation, wearing vs desk drift tests
- POC 3-EKF — replace fusion-ahrs with a custom 10-state EKF (Nebula-style; not needed for MVP)

---

## 6. Current state — exactly where the prior session stopped

The prior main session had just drafted the POC 4H implementation prompt at:

`<repo-root>/POC4H_IMPLEMENTATION_PROMPT_SWIFT.md`

The user then said:

> *"I think this last prompt was not quite good and the other session is complaining so I see your context had been almost completely used so what we are going to do is that you will document everything what we have what we have done so I can start a new fresh master session to cotinue from where we left"*

So:

1. The POC 4H implementation prompt **may have issues** — the user said it's "not quite good" and the implementation session is "complaining." The user did not detail what the complaint is.
2. The prompt is ~600 lines, which is long. It includes Step 1 (clean POC 4G artifacts), Step 2 (decisions recap), Step 3 (detailed code changes), Step 4 (build verification), Step 5 (wear-test phases A–J), Step 6 (notes), Step 7 (commit). It's heavy on code skeleton, prescriptive, and includes lots of empirical wear-test phases mapped to the research's Q1–Q14.

### What you should do FIRST as the new main session

1. **Read this document fully.**
2. **Read** `<repo-root>/POC4H_IMPLEMENTATION_PROMPT_SWIFT.md` (the drafted prompt). Form your own opinion on what might be wrong with it.
3. **Read** `<repo-root>/poc-swift-display/XrealPOC2/POC4H_RESEARCH_NOTES.md` and `POC4H_RESEARCH_VERIFICATION_NOTES.md` so you understand what POC 4H needs to do.
4. **Ask the user** what specifically the implementation session complained about. Don't guess. Likely candidates: too long, too prescriptive (telling the session exactly what code to write rather than letting it design), the Step 1 destructive cleanup, scope concerns, something technical about the call pattern.
5. **Based on the user's answer, decide what to do:**
   - Trim and refocus the prompt
   - Rewrite as a shorter "what to achieve" prompt instead of "exactly what to code"
   - Split into smaller sub-prompts
   - Something else the user surfaces

Once that's resolved and the implementation session has run, the queue
flows POC 4H → POC 4I (virtual displays via BetterDummy MIT pattern) →
POC 4J (full first-run integration).

---

## 7. File locations and how to find things

### Workspace folder (visible to user, persists)

- **Project repo root:** `<repo-root>/`
  - `poc-swift-display/XrealPOC2/` — Swift project, with all POC notes files
  - `poc-rust-drivers/` — Rust project, with Rust-side POC notes
  - `nebula-re/` — Nebula RE notes
  - `planning/` — planning docs (NEWLY MIRRORED HERE — see §10)
  - Root-level prompt files (`POC4H_IMPLEMENTATION_PROMPT_SWIFT.md`, `POC4G_BUNDLED_PROMPT_SWIFT.md`, etc.) — these are the prompt files the prior main session dropped for the user to feed into implementation sessions. Stale ones can be deleted.

### Your scratchpad (NOT visible to user)

- `~/Library/Application Support/Claude/local-agent-mode-sessions/<session-id>/.../outputs/`
- Use for drafting before copying to the workspace folder
- Each new main session gets its own outputs folder; the prior session's outputs are inaccessible after handoff (only what was copied to the project repo persists)

### Where to write prompts and final outputs

- Draft in your outputs folder
- Then `cp` (via `mcp__workspace__bash`) to the project repo root or `planning/` for the user to give to other sessions
- Present via `computer:///<absolute-path>` links

---

## 8. Conventions in use across the project

- **Notes files:** `POC{N}{LETTER}_{DESCRIPTOR}_NOTES.md` in the project subdirectory the POC's code lives in (e.g., `POC4E_MONITOR_SIZE_NOTES.md` in `poc-swift-display/XrealPOC2/`)
- **Implementation prompt files:** `POC{N}{LETTER}_IMPLEMENTATION_PROMPT_SWIFT.md` (or `_RUST.md`) in the repo root
- **Research prompt files:** `POC{N}{LETTER}_RESEARCH_PROMPT.md` or `POC{N}{LETTER}_VERIFICATION_RESEARCH_PROMPT.md` in the repo root
- **Commit message style:** `POC {N} — short summary\n\n- bullet of what landed\n- bullet referencing notes file\n`
- **Logging convention in code:** `POC{N}{LETTER}[<phase>] <msg>` prefix (e.g., `POC4H[capture] owning display 6`)
- **Empirical answer questions:** numbered Q1, Q2, Q3 … in research notes, with confidence ratings (high / medium / low / NECI = "needs empirical confirmation in implementation")

---

## 9. The planning docs

Two live docs that the prior main session edited as POCs landed:

1. **`xreal-mac-app-pocs.md`** — POC plan with status block, ground rules, per-POC details, queue ahead. Updated after every POC.
2. **`xreal-mac-app-design.md`** — architecture/design doc with hardware model, component design, phased roadmap, risk register, open questions. Updated after major insights (e.g., the Nebula RE findings, the POC 4G abandonment + product reframe).

These have been mirrored into the project repo at:

- `<repo-root>/planning/xreal-mac-app-pocs.md`
- `<repo-root>/planning/xreal-mac-app-design.md`

**Heads-up on the POCs doc:** the "POC running order" section near the
top still has the OLD numbering for POC 4G/H/I (where 4G was
"BetterDisplay virtual display", 4H was "multi-monitor", 4I was
"floating-window"). After the POC 4G abandonment + pivot, the
numbering shifted:

- **NEW POC 4G** = the abandoned bundled-BetterDisplay attempt (don't reuse the number)
- **NEW POC 4H** = exclusive display ownership via `CGDisplayCapture` (current work)
- **NEW POC 4I** = virtual displays via private `CGVirtualDisplayDescriptor` (BetterDummy MIT pattern)
- **NEW POC 4J** = full integration + first-run UX

Update the running-order block when you next touch the planning doc.

---

## 10. Key files to read after this handoff

In order of priority:

1. **THIS DOCUMENT** (just read it).
2. `<repo-root>/planning/xreal-mac-app-pocs.md` — POC plan
3. `<repo-root>/planning/xreal-mac-app-design.md` — architecture
4. `<repo-root>/POC4H_IMPLEMENTATION_PROMPT_SWIFT.md` — the prompt the user is unhappy with (read so you can discuss what's wrong with it)
5. `<repo-root>/poc-swift-display/XrealPOC2/POC4H_RESEARCH_NOTES.md` — POC 4H research with inline corrections
6. `<repo-root>/poc-swift-display/XrealPOC2/POC4H_RESEARCH_VERIFICATION_NOTES.md` — verification pass

Then as needed:

7. `<repo-root>/poc-swift-display/XrealPOC2/POC4F_AUTO_SETUP_NOTES.md` — current launch state machine (what POC 4H is replacing)
8. `<repo-root>/poc-swift-display/XrealPOC2/POC4G_VIRTUAL_DISPLAY_NOTES.md` and `POC4G_SESSION_NOTES_INCOMPLETE.md` — POC 4G abandonment context
9. `<repo-root>/poc-swift-display/XrealPOC2/POC4E_MONITOR_SIZE_NOTES.md` — current renderer state (yaw-only billboard default, =/- resize)

Older POC notes (3-RE, 3B, 3C, etc.) are in the same directory if you
need historical context.

---

## 11. Quick-reference: tools and patterns you'll use

- **Read** + **Edit** + **Write** — for planning docs and prompt files
- **mcp__workspace__bash** — for copying files between outputs and project repo, checking working tree state, etc. Path mapping in your system prompt; project repo is mounted under `/sessions/<session>/mnt/xreal-glass/`.
- **TaskCreate** / **TaskUpdate** — for tracking your own work. Use them.
- **AskUserQuestion** — for structured user prompts. Use it when you have 1–4 specific choices to surface. Falls back to plain-text questions if it errors.
- **mcp__cowork__present_files** — present file links to the user
- **computer:///<abs-path>** — link syntax for files in the workspace folder
- **WebFetch** / **WebSearch** — for SMALL confirmatory checks only, not deep research

You may write a `Glob` / `Grep` to find things in the project repo. You
should not modify source files outside `planning/` and root-level
prompt files.

---

## 12. Tone

Plain prose, no heavy formatting. Avoid emojis unless the user uses
them first. Avoid "genuinely / honestly / straightforward." Use bullets
only when they actually clarify (not for casual lists). Keep responses
short unless the user explicitly asks for detail. The user values
concrete file paths, verbatim quotes from notes, and clearly-flagged
uncertainty over confident guesses.

Good luck.
