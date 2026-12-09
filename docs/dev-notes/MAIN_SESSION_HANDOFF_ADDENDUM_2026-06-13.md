# Main Session Handoff — Addendum (2026-06-13)

Read this **after** `MAIN_SESSION_HANDOFF.md`. That document is still the
primary bootstrap and is current. This addendum records what the interim
planning session (the one before you) settled, so you don't re-litigate it.

Nothing in Xcode has been executed yet. The user explicitly stopped to bring
a fresh model in as the planning session. **No code, git, or build action has
run for POC 4H.** You are picking up at the "about to run the POC 4H
implementation prompt" gate.

---

## 1. Environment model (this caused the prior confusion — internalize it)

There are two distinct places a Claude session can run, and they have
different powers. Do not conflate them.

- **Planning / investigation session = Claude Code desktop app (Cowork).**
  This is where *you* live. It runs in a sandboxed Linux box. It can read the
  project docs, do web research, and write markdown (prompts, notes, planning
  docs). It **cannot** build the Xcode project, run `git` against the real
  repo, or drive a wear-test — those need the user's Mac. Your job: write
  prompts, read notes back, update planning docs, bring questions to the user.

- **Implementation session = Claude Code extension inside Xcode (or VS Code).**
  This runs on the user's Mac with full access to the Xcode project. It
  **can** build, run `git`, and drive the wear-test interactively. All POC
  implementation prompts go here. The user keeps Xcode/VS Code reserved for
  coding and POC trials, not investigation.

So the flow is: you write a markdown prompt → the user pastes it into the
Xcode Claude Code extension → that session codes/builds/tests and writes a
notes file → you read the notes and verify. The earlier failure was simply
that the POC 4H prompt got pasted into a sandboxed desktop session (which
can't touch Xcode) instead of the Xcode extension.

---

## 2. POC 4H implementation prompt — rewritten, ready

The prior session's POC 4H prompt was rewritten from scratch (the old one was
long and over-prescriptive; the "complaint" turned out to be the wrong
environment + context exhaustion, not a real technical objection).

The fresh prompt is at:
`<repo-root>/POC4H_IMPLEMENTATION_PROMPT_SWIFT.md`

What changed vs the old one: about half the length; describes *what to
achieve* and points to the verified reference code in the research notes
rather than dictating exact Swift; the Step 1 cleanup uses a recoverable
`git stash` instead of `git reset --hard` + `rm -rf`; explicit read paths and
an explicit write path for the notes file are included near the top. It still
honors decisions D1–D4 and keeps the interactive wear-test.

This prompt is considered good to run **as-is** in the Xcode extension, with
one refinement to Step 1 agreed below.

---

## 3. Step 1 cleanup decision (agreed with the user — relay to Xcode session)

The Xcode session already inspected the working tree and confirmed HEAD is at
commit `aded193` (POC 4E on top of POC 4F) — the expected last-good state. It
found POC 4G debris to clean (staged DMGs, `Vendor/BetterDisplay.app/`,
`VirtualDisplayManager.swift`, POC 4G edits to `AppDelegate.swift` /
`GameViewController.swift` / `ScreenCapture.swift` / `project.pbxproj`, and
`.bak` files).

User's directive: **keep the POC 4G documentation; remove the BetterDisplay
code and binaries.** The agreed cleanup:

1. Preserve **four** markdown files (move aside before stash, restore after):
   `POC4G_SESSION_NOTES_INCOMPLETE.md`, `POC4G_VIRTUAL_DISPLAY_NOTES.md` (the
   "we tried BetterDisplay, it failed, don't repeat it" record the user wants
   kept), plus `POC4H_RESEARCH_NOTES.md` and `POC4H_RESEARCH_VERIFICATION_NOTES.md`
   (load-bearing POC 4H source-of-truth).
2. Make a **documentation-only commit** of those four files (e.g.
   `docs: preserve POC 4G abandonment notes + POC 4H research`) so the record
   and research are locked into history before any POC 4H code lands, and the
   eventual POC 4H diff stays clean.
3. **Stash everything else POC-4G** (recoverable via `git stash pop`):
   `Vendor/BetterDisplay.app/`, all three `BetterDisplay-v4.3.3*.dmg` copies,
   `VirtualDisplayManager.swift`, the POC 4G edits to `AppDelegate.swift` /
   `GameViewController.swift` / `ScreenCapture.swift`, the `project.pbxproj`
   POC 4G build-phase changes, `Vendor/README.md`, and the `.bak`/`.poc4g-bak`
   files.

Principle: notes survive, code is throwaway (the project's standing
convention). This refinement is the only change from what's written in the
POC 4H prompt's Step 1 — the prompt says "stash everything"; the user wants
the two POC 4G notes kept out of the stash and committed.

---

## 4. Where we are / next step

- Prior POCs through 4F: done. POC 4G: abandoned (documented). POC 4H:
  research + verification done; fresh implementation prompt ready; **not yet
  run**.
- **Next action:** the user pastes `POC4H_IMPLEMENTATION_PROMPT_SWIFT.md` into
  the Xcode Claude Code extension; that session does Step 1 cleanup (per §3
  above), implements the capture flow, builds, and drives the wear-test, then
  writes `POC4H_NOTES.md` at
  `<repo-root>/poc-swift-display/XrealPOC2/POC4H_NOTES.md`.
- When that notes file exists, the planning session reads it, verifies the
  exit criteria (especially: glasses don't appear as a display anywhere,
  cursor can't enter, other apps don't see it; frame timing; clean
  disconnect cycles), updates the planning doc, then proposes next steps —
  **do not skip the verify step, and do not push to the next POC before
  closing this one** (standing user rule).

---

## 5. Standing rules reminder (unchanged, see main handoff §4)

- You write prompts; the Xcode session writes code. Never edit `.swift`/`.rs`/
  `.pbxproj` yourself. You may edit planning docs and prompt files only.
- Research is a separate session's job — write a prompt for it, don't do it
  yourself (small confirmatory web checks are OK).
- Don't offer the next step before the current one is closed and verified.
- Always use absolute paths.
- Implementation sessions commit only with explicit user approval, and drive
  wear-tests interactively.
- Don't assume — ask the user (the user strongly prefers "stop and ask" over a
  confident guess).
- A stale numbering note still applies in `planning/xreal-mac-app-pocs.md`:
  the running-order block uses the OLD POC 4G/H/I labels; the current mapping
  is 4G = abandoned BetterDisplay bundling, 4H = exclusive display ownership
  (current), 4I = virtual displays (BetterDummy MIT pattern), 4J = full
  integration. Fix that block next time you touch the planning doc.
