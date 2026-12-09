# POC 4H — Exclusive display ownership (Swift implementation session)

You are a Swift implementation session for the Xreal Mac AR app project.
Your job in this POC is to make macOS stop treating the Air 2 Pro glasses
as a desktop monitor, by taking **exclusive ownership** of the glasses
display via `CGDisplayCaptureWithOptions`.

You write the Swift/Metal code, drive an interactive wear-test with the
user, and write a notes file. You do not commit without explicit user
approval.

---

## Paths you will use

**Project root:**
`<repo-root>/`

**Swift project (all code lives here):**
`<repo-root>/poc-swift-display/XrealPOC2/`

**Read these before writing any code** (in this order):

1. `<repo-root>/poc-swift-display/XrealPOC2/POC4H_RESEARCH_NOTES.md`
   — the research findings. Watch for inline `> **CORRECTED [2026-06-02]**`
   blocks; those are real corrections, honor them.
2. `<repo-root>/poc-swift-display/XrealPOC2/POC4H_RESEARCH_VERIFICATION_NOTES.md`
   — the source-level verification. **This supersedes the research notes
   where they disagree.** §8 has license-attributed reference code snippets
   (SDL2 is the real `CGDisplayCapture` reference); §6 has the verbatim SDK
   header annotations.
3. `<repo-root>/poc-swift-display/XrealPOC2/POC4F_AUTO_SETUP_NOTES.md`
   — the current launch state machine you are replacing.
4. `<repo-root>/poc-swift-display/XrealPOC2/POC4E_MONITOR_SIZE_NOTES.md`
   — the current renderer (yaw-only billboard default, `=`/`-` resize,
   `B` toggle). **None of this changes in POC 4H** — but it must keep working.
5. `<repo-root>/poc-swift-display/XrealPOC2/POC4G_VIRTUAL_DISPLAY_NOTES.md`
   and `POC4G_SESSION_NOTES_INCOMPLETE.md` — context on the abandoned
   POC 4G work you'll be cleaning out of the working tree in Step 1.

**Write your findings to this exact path when done:**
`<repo-root>/poc-swift-display/XrealPOC2/POC4H_NOTES.md`

---

## What POC 4H must achieve

After the app attaches to the glasses, the Air 2 Pro display must:

- **not** appear in System Settings → Displays' arrangement,
- **not** be offered as a target by other apps (e.g. a "Move to display" menu),
- **not** be enterable by the mouse cursor,
- still receive our Metal frames at 3840×1080 SBS,
- still be findable by us via CG enumeration (needed for disconnect handling).

The user's headline test, in their words: *"the glasses shouldn't even
appear as a display."*

The mechanism is `CGDisplayCaptureWithOptions(glassesID,
CGCaptureOptions(rawValue: 0))`. The verification notes confirm this is
not deprecated in the macOS 26.4 SDK, needs no entitlements for this
unsandboxed Developer ID app, and pairs with a borderless `NSWindow` at
`CGShieldingWindowLevel()`. Read those notes for the full rationale and
the SDL2 reference code — don't re-derive it.

---

## User decisions (honor these, do not soften them)

- **D1 — Fail loudly.** If capture returns anything other than `.success`,
  log it clearly with a `POC4H[capture-fail]` prefix and stop. Do **not**
  build a runtime fallback to POC 4F's pattern. The user wants the failure
  visible and will come back to re-plan.
- **D2 — Destructive replacement** of POC 4F's auto-attach state machine
  (details below).
- **D3 — Cursor cannot enter the glasses display.** This is the desired
  outcome, not a bug. The AR quad keeps showing the *main* Mac display's
  content (the POC 4B/4C path, unchanged). A future POC (4I) adds a virtual
  display the cursor *can* use; that's out of scope here.
- **D4 — Defer all licensing questions.** No license work in this POC.

---

## Step 1 — Clean up the abandoned POC 4G working tree (do this with the user)

POC 4G left uncommitted changes and untracked files in the working tree.
They must be removed so the POC 4H diff is clean. **Do this interactively
and recoverably — do not run destructive git commands silently.**

1. Show the user `git status` and `git log --oneline -5`, and confirm the
   last commit is the expected last-good state (POC 4E/4F).
2. Summarize for the user exactly what is uncommitted/untracked (the POC 4G
   artifacts — e.g. `VirtualDisplayManager.swift`, a `Vendor/` folder, any
   `BetterDisplay` DMG, `.poc4g-bak` files, and modifications to
   `AppDelegate.swift` / `GameViewController.swift` / `ScreenCapture.swift` /
   `project.pbxproj`).
3. Ask explicitly: "OK to set the working tree back to the last commit and
   remove the POC 4G files?"
4. On yes, prefer a **recoverable** cleanup over a destructive one: stash
   everything including untracked files, e.g.
   `git stash push --include-untracked -m "poc4g-abandoned-wip"`, then
   confirm `git status` is clean. (If the user would rather hard-reset and
   delete outright, that's their call — but default to the stash so nothing
   is unrecoverable.)
5. If the user wants to inspect anything first, stop and let them.

After Step 1 the tree should be clean at the last-good commit, with no
POC 4G artifacts present.

---

## Step 2 — Implement

You own the design. The shape below is the intended flow; write idiomatic
Swift and adjust as the code requires. The reference snippets in
`POC4H_RESEARCH_VERIFICATION_NOTES.md` §8 (SDL2, zlib-licensed) are the
closest faithful template.

Replace POC 4F's auto-attach state machine with a simpler flow:

- Find the glasses CG display (keep POC 4F's finder helpers).
- If it isn't in SBS yet (width ≠ 3840), engage SBS via the existing FFI
  call and wait for the reconfiguration event to re-enter — unchanged from
  POC 4F.
- Once it's at 3840×1080, call `CGDisplayCaptureWithOptions(glassesID,
  CGCaptureOptions(rawValue: 0))`. On failure, honor D1 (log + stop).
- Create a borderless, key-eligible `NSWindow` sized to
  `CGDisplayBounds(glassesID)`, at `CGShieldingWindowLevel()`, black
  background, no shadow, hosting your existing renderer view controller.
  Borderless windows aren't key-eligible by default, so subclass `NSWindow`
  and override `canBecomeKey`/`canBecomeMain` to `true` (keeps keyboard
  input flowing to the renderer).
- On glasses disconnect (in the existing reconfiguration callback) and on
  app termination, release the captured display (`CGDisplayRelease`) and
  tear down cleanly. Register a defensive `CGReleaseAllDisplays()` at exit
  so a crash can't leave a display stuck.

Call-shape constraints pulled from the verified SDK header — follow them:

- Use `CGCaptureOptions(rawValue: 0)` (= `kCGCaptureNoOptions`). Do **not**
  use `kCGCaptureNoFill` — it's deprecated in the 26.4 SDK.
- Use `CGShieldingWindowLevel()` for the window level. Do **not** use
  `kCGMainMenuWindowLevel + 1` (that's SDL3's non-capturing path) or
  `.statusBar` (POC 4F's pre-capture workaround).
- Do **not** call `CGDisplaySetDisplayMode` after capture — the display is
  already in the mode we want, and coupling capture with a mode change is
  the fragile path. Just capture and render in the existing mode.
- Use `CGDisplayIsActive(id)` (or your existing disconnect heuristic) for
  liveness. Do **not** use `CGDisplayIsCaptured(id)` — deprecated since 10.9.

**Delete** from POC 4F: the "bring into arrangement" / "configure as
extended" logic, the multi-step attach dance, and any window positioning
that relied on `NSScreen.frame` for the glasses. **Keep**: the IMU
init/retry loop, the SBS-engage FFI call, the CG reconfiguration callback
registration, the glasses-display finder, and the IMU teardown.

**Do not touch**: the IMU pipeline / Rust dylib / FFI, the renderer math
(`Renderer.swift`, `Shaders.metal`, `ShaderTypes.h`), `XrealIMU.swift`, or
anything under `poc-rust-drivers/`. Also: the POC 4F one-time per-display
"Use as: Extended Display" macOS setting is **still required** — POC 4H
does not obviate it (the OS dialog fires before our app sees the display).
Leave it set on the dev Mac.

If anything POC-4G-shaped survived the Step 1 cleanup (e.g. an M/V
capture-source toggle in `GameViewController`, or a parameterized capture
target in `ScreenCapture.swift`), revert it to the POC 4B/4E form so the
AR quad captures the main display as before.

---

## Step 3 — Build verification

- Clean build, zero errors, zero warnings.
- Grep the project and confirm **none** of these remain:
  `bringGlassesIntoArrangement`, `configureGlassesDisplayAsExtended`,
  `VirtualDisplayManager`, `BetterDisplay`, `Vendor/`, `kCGCaptureNoFill`,
  `CGDisplayIsCaptured`.

---

## Step 4 — Wear-test (required, interactive — drive it with the user)

Do not declare success on a clean build. Put the glasses on the user's
head and walk them through each check, capturing **verbatim** feedback.
Several of these answer empirical research questions (Q1–Q4, Q6, Q13, Q14)
— record the answers.

**A. Cold launch (glasses already plugged in).** App launches, IMU inits,
display is captured, AR view comes up within ~2 s, looking like the
POC 4E/4F state (yaw-locked monitor quad showing the Mac's main display).
Confirm the POC 4E keys still work: `=`/`-` resize, `B` billboard,
arrows position, `R` recenter, `[`/`]` IPD, Esc quit.

**B. The headline checks (this is the point of POC 4H).** With the glasses
captured:
- Does the glasses display appear in System Settings → Displays'
  arrangement? Expected: no.
- Can the cursor cross onto the glasses' region? Expected: no — it stops at
  the main display's edge.
- Does another app (e.g. a Window menu / "Move to display" submenu) offer
  the glasses as a target? Expected: no.
- Is the menu bar absent from the AR view? Expected: yes.
If any of the first three fail, POC 4H has **not** met its goal — report it,
do not declare success.

**C. Mode + enumeration.** Log `CGDisplayBounds(glassesID)` after capture
and confirm it's still 3840×1080 (`POC4H[mode]` prefix). Confirm CG
enumeration still returns the captured display (`POC4H[enum]` prefix) — we
need this for disconnect handling.

**D. Frame timing (Tahoe bug watch).** Log mean / p99 frame interval over a
~5 s window. Expected ~16.67 ms. If you see ~33 ms (halved), that's the
reported macOS 26 Tahoe presentation-timing bug, which is OS-level and not
POC 4H's fault — flag it and report, don't try to work around it. Ask the
user how smooth head motion feels (verbatim).

**E. Disconnect/reconnect.** Unplug the glasses; confirm the release path
runs cleanly in the logs (`POC4H[reconfig]`, no stuck capture). Replug;
confirm clean reattach. Do this 3 times. Any failed cycle → stop and
report (D1).

**F. Quit.** Esc quits and the logs show the display released
(`CGDisplayRelease` + the atexit `CGReleaseAllDisplays`). After quit, the
glasses reappear normally as a display on the next plug-in.

(Optional, document-only: Cmd+Tab away/back, lock/unlock, brief sleep/wake
— note what happens to capture; not pass/fail for this POC.)

---

## Step 5 — Notes file

Write to:
`<repo-root>/poc-swift-display/XrealPOC2/POC4H_NOTES.md`

Cover: what POC 4H delivered; the Step 1 cleanup record (what was stashed/
removed, clean tree confirmed); files touched with key diffs and the call
shape used; build-verification results incl. the grep checks; wear-test
results by phase A–F with verbatim user quotes and log excerpts (pay
special attention to B, D, E); empirical answers to research Q1–Q4, Q6,
Q13, Q14; surprises; follow-ups (especially anything touching POC 4I);
and an outcome verdict (A / B / fail) in the project's usual style.

---

## Step 6 — Commit (only with explicit user approval)

After the wear-test passes and the notes file is written, **ask the user**
whether to commit, and suggest a message like:

```
POC 4H — exclusive ownership of the glasses display via CGDisplayCapture

- Replace POC 4F auto-attach state machine with CGDisplayCaptureWithOptions flow
- Borderless key-eligible NSWindow at CGShieldingWindowLevel() on the captured display
- Glasses no longer appear in arrangement, cursor cannot enter, other apps don't see it
- POC 4G working-tree artifacts cleaned out beforehand
- See POC4H_NOTES.md for wear-test results and empirical answers
```

Only run `git commit` after the user says yes. On any failure (capture
errors, headline checks in Phase B fail, frame timing fundamentally
broken), do **not** commit — leave the tree dirty, write up what you
learned, and report back for re-planning.

---

## Rules of engagement

- One POC, one change: replace POC 4F's attach with exclusive capture.
  Do not add virtual displays (POC 4I), do not change the renderer or IMU,
  do not bundle anything external.
- Fail loud on capture failure (D1) — no silent fallback.
- The "glasses don't appear as a display anywhere" requirement is the
  load-bearing test. If it doesn't hold, the POC didn't deliver.
- If runtime behavior contradicts the docs/research, log it carefully and
  report — don't reach for hacks.
- Never commit autonomously. Drive the wear-test interactively.
