# POC 4H Verification Session — Prompt for Xcode Claude Code Extension

Paste this into the Claude Code extension in Xcode (NOT the desktop app).

---

## Context

You are an implementation session for the Xreal Mac AR project at
`<repo-root>/`. Swift project:
`poc-swift-display/XrealPOC2/`.

POC 4H (exclusive display ownership via `CGDisplayCaptureWithOptions`) was
**implemented in a previous session but never verified** — the code is in
`AppDelegate.swift`, but no `POC4H_NOTES.md` results file was ever written and
the user does not remember whether the wear-test ran. Treat POC 4H as
**incomplete until proven otherwise**.

Read first, in this order:
1. `poc-swift-display/XrealPOC2/POC4H_RESEARCH_NOTES.md` (source of truth for the technique)
2. `poc-swift-display/XrealPOC2/POC4H_RESEARCH_VERIFICATION_NOTES.md`
3. `POC4H_IMPLEMENTATION_PROMPT_SWIFT.md` (what the previous session was asked to build)
4. `CODE_AUDIT_2026-07-01.md` (recent audit — see "known issues" below)
5. `poc-swift-display/XrealPOC2/XrealPOC2/AppDelegate.swift` (the implemented 4H flow)

## Standing rules

- Do NOT commit anything without explicit user approval.
- Do NOT start POC 4I or fix unrelated audit findings — this session is
  verification only. Only fix something if it blocks the wear-test.
- Always use absolute paths. When unsure, stop and ask the user.

## Task

### Step 1 — Code review against spec
Compare the implemented 4H flow in `AppDelegate.swift` against
`POC4H_IMPLEMENTATION_PROMPT_SWIFT.md` and the research notes. List what was
implemented, what deviates, and anything missing. Report to the user before
building.

### Step 2 — Build
Build the app clean (Release or the usual scheme). Also confirm the Rust dylib
builds (`poc-rust-drivers`, `cargo build --release`) since the app links it.
Fix build breaks only; nothing else.

### Step 3 — Wear-test (interactive, user wearing glasses)
Walk the user through it step by step and record results for each:

1. **Plug in glasses, launch app.** Auto-setup should engage SBS and attach.
2. **Headline test:** glasses must NOT appear in System Settings → Displays,
   and the cursor must NOT be able to move onto them. This is the exit
   criterion.
3. **Other apps** must not see the glasses display (e.g. window arrangement,
   screenshots apps if handy).
4. **Head tracking works:** the floating monitor stays world-locked. ⚠️ Known
   audit bug C1: if the glasses are ALREADY in SBS mode at launch, the IMU
   never gets wired to the renderer (`AppDelegate.swift:249` looks in the
   wrong window) and the scene will be head-locked. If you hit this, that is
   the audit bug, not a 4H failure — note it, and apply the minimal fix from
   audit item C1 only if needed to complete the test.
5. **Frame timing:** check the `POC4H[timing]` log output for the macOS 26
   Tahoe presentation-timing bug (halved frame rates). Note the audit found
   the collector measures CPU callback cadence, not presentation time — treat
   its data as indicative only.
6. **Unplug/replug cycle:** unplug the glasses mid-session, then replug.
   Record what happens. ⚠️ Known audit bugs C2/C3: the Rust IMU thread dies on
   disconnect and Swift may `fatalError`. A crash here is a KNOWN issue — do
   not fix it in this session, just record the behavior and whether the
   display capture was released cleanly (laptop screen usable afterwards).
7. **Quit the app:** capture must be released, glasses reappear as a normal
   display, system fully usable.

### Step 4 — Write results
Write `poc-swift-display/XrealPOC2/POC4H_NOTES.md` with: what was reviewed in
Step 1, build status, each wear-test result (pass/fail + observations), frame
timing numbers, unplug/replug behavior, and a clear final verdict: **POC 4H
PASSED / FAILED / PASSED WITH CAVEATS** against the exit criteria (glasses
invisible as a display + cursor cannot enter).

Do not update other planning docs — the planning session will do that after
reading your notes.
