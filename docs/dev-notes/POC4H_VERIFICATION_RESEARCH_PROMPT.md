# POC 4H — Verification research session

You are a **research-only session** for the Xreal Mac AR app project.
No code is to be written. No project source files are to be modified.
Your single deliverable is a verification/complement notes file at a
specific path (given below).

## Background — read the existing notes file FIRST

A prior research pass on POC 4H already produced a detailed findings
document. Before doing anything else, read it in full:

`<repo-root>/poc-swift-display/XrealPOC2/POC4H_RESEARCH_NOTES.md`

That document is your starting context. It has the project overview,
the goal of POC 4H (exclusive ownership of the Air 2 Pro display so
macOS stops treating it as a desktop monitor), the headline finding
(`CGDisplayCaptureWithOptions` is the right API), and 12 open
questions. Don't re-research what's already covered there from
scratch. Your job is to **verify, confirm, complement, AND correct
where wrong** — nothing in the prior notes is set in stone. If your
source-level reading finds that a claim in the prior notes is wrong,
out-of-date, or misleading, fix it.

## Why this verification pass exists

The prior research session ran in an environment whose HTTPS proxy
blocked direct access to `raw.githubusercontent.com` and
`api.github.com`. As a result, several reference repos that were
identified as load-bearing for POC 4H **could not be source-read
directly**. The prior session's conclusions about how those repos
implement things are inferences from third-party summaries (DeepWiki,
GitHub issues, README excerpts) rather than direct source reading.
This session's job is to close those gaps using direct source access.

You should have a normal dev environment with `git clone` available
and unrestricted HTTPS to github.com — confirm this works before you
proceed. If your environment has the same proxy restrictions and you
can't clone these repos, stop and write a notes file explaining the
constraint instead of guessing.

## Required verifications

For each of these, **read the actual source** (not summaries, not
GitHub web UI excerpts, not DeepWiki) and verify or refute what the
existing notes claim.

### V1. SDL3's exclusive-fullscreen path on macOS

The existing notes claim SDL3 succeeds where SDL2 fails on macOS 14
Sonoma exclusive fullscreen, but couldn't confirm what SDL3 does
differently. Section 6.5 and §10.6 of the existing notes flag this.

- Clone: `git clone https://github.com/libsdl-org/SDL.git`
- Read:
  - `src/video/cocoa/SDL_cocoawindow.m`
  - `src/video/cocoa/SDL_cocoamodes.m`
  - `src/video/cocoa/SDL_cocoavideo.m`
  - `src/video/cocoa/SDL_cocoaopengl.m` (if relevant)
- Answer:
  - Does SDL3 actually call `CGDisplayCapture` or
    `CGDisplayCaptureWithOptions`? If yes, what flags?
  - Does it call `CGDisplaySetDisplayMode`? If so, before or after
    capture, and with what mode object?
  - What window-level / window-style does SDL3 use for the
    presentation window after capture?
  - What's its cleanup path? `CGDisplayRelease` vs
    `CGReleaseAllDisplays`?
  - Does it handle the SDL2 "Unknown Error" pattern by avoiding a
    specific call, or by ordering things differently?
- Cite specific file paths and line numbers in your notes.

### V2. BetterDummy's `CGVirtualDisplay*` private-API pattern

This is technically for POC 4I (creating virtual displays), but the
existing notes call it out as worth reading now since the
implementation session might want it. Also relevant for confirming
the BetterDisplay/BetterDummy ecosystem's overall approach.

- Clone: `git clone https://github.com/waydabber/BetterDummy.git`
  - Use the latest `master`/`main` branch.
- Read the source files that implement virtual display creation. The
  prior notes guessed `BetterDummy/Support/DisplayManager.swift` but
  the actual file layout may differ.
- Answer:
  - Which specific private CoreGraphics or CoreDisplay symbols does
    BetterDummy call? (e.g., `CGVirtualDisplayCreate`,
    `CGVirtualDisplayDescriptorCreate`, etc.)
  - What's the minimal call sequence to create a virtual display
    at, say, 5120×1440?
  - Does BetterDummy take exclusive ownership of any real display,
    or only create virtual ones? (Confirms or refutes the existing
    notes' guess that BetterDummy doesn't touch real-display
    ownership.)
  - What's the license actually used in the file headers? (Existing
    notes say GPL-3.0; confirm.)
- Cite file paths and line numbers.

### V3. BetterDisplay's "soft-disconnect" mechanism

The existing notes (Section 6.2 + §8.7 fallback strategy) guess that
soft-disconnect uses CoreDisplay / SkyLight private APIs to put a
display to sleep, distinct from `CGDisplayCapture`. Confirm or
refute.

- Clone: `git clone https://github.com/waydabber/BetterDisplay.git`
  - Latest default branch.
- The relevant feature is "Soft-disconnect" or "Disconnect
  Display" — find the source files that implement it. `git grep` for
  "soft-disconnect", "disconnect", "Disconnect" in the source tree.
- Answer:
  - Which private (or public) APIs does it use to remove a display
    from the arrangement?
  - Is the mechanism a display-power state change, or something
    else (a CGS / SkyLight call, an IOKit call, etc.)?
  - Is any of this reusable as a fallback if `CGDisplayCapture`
    doesn't work for the Air 2 Pro?
  - License: GPL-3.0 per the existing notes — confirm.
- Cite file paths and line numbers.

### V4. Apple "Managing your game window for Metal in macOS" page

The prior session couldn't render this page (JS-only, no static HTML
content via WebFetch). The URL is:
`https://developer.apple.com/documentation/metal/managing-your-game-window-for-metal-in-macos`

- Try fetching with whatever tool you have (curl, requests, a
  headless browser like Playwright/Puppeteer if available, or the
  Claude in Chrome integration if you have it).
- Extract:
  - Apple's official recommendation for fullscreen Metal windows
  - Any mention of "exclusive" / "direct-to-display" / "compositor
    bypass"
  - Any explicit Apple warning *against* `CGDisplayCapture` in
    favor of native fullscreen
  - Code samples shown
- Cross-reference with the prior notes' §2.1 fourth subsection
  ("Direct-to-display `CAMetalLayer`") to confirm or refine the
  characterization there.

### V5. Current Xcode SDK header for `CGDisplayCapture`

The prior session couldn't access the macOS 26 SDK's
`CGDirectDisplay.h` to check availability annotations. If you have
Xcode installed (or the Command Line Tools), check directly.

- Likely path:
  `/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk/System/Library/Frameworks/CoreGraphics.framework/Headers/CGDirectDisplay.h`
  (or the `MacOSX26.0.sdk` variant)
- Look for `CGDisplayCapture` and `CGDisplayCaptureWithOptions`.
- Report:
  - The exact `API_AVAILABLE` / `CG_AVAILABLE_*` annotations
  - Any `API_DEPRECATED` annotation (this is the key question — the
    docs page shows no deprecation banner, but the header might have
    one Apple hasn't propagated yet)
  - The function signatures verbatim

If Xcode isn't installed in your environment, skip this and note it
as "needs verification in implementation session."

### V6. Anything postdating the prior research

The prior research is dated approximately the date of the existing
notes file's creation (check the file's mtime if useful). Search for:

- WWDC 2026 announcements about CoreGraphics display capture,
  ScreenCaptureKit changes, or Metal-on-display improvements
- Any macOS 26.x point release notes that affect display capture
- Recent GitHub issues on libsdl-org/SDL or Psychtoolbox-3 about
  macOS 26 specifically
- Recent Apple Developer Forum threads on `CGDisplayCapture`

If you find anything that changes the headline conclusion (e.g.,
"Apple deprecated CGDisplayCapture in macOS 26.4"), say so loudly.
If everything is still consistent with the existing notes, say so
just as loudly.

## What you should NOT do

- Do not try to write code or run code against an actual display.
  Those questions belong to the implementation session, not this
  research session.
- Do not re-derive everything from scratch — the prior notes are a
  starting point, not a competitor. Your contribution is
  verification + source-level evidence + corrections where they
  apply, not redundant duplication.
- Do not write project source files (i.e. nothing in
  `XrealPOC2/*.swift` or `XrealPOC2.xcodeproj/`). Stay in the
  research/notes layer.

## Corrections to the prior notes are allowed and encouraged

If your source-level reading reveals that the prior notes are wrong
about something, fix it. Two ways to do this, pick whichever is
cleaner for the specific correction:

- **Edit the prior notes file (`POC4H_RESEARCH_NOTES.md`) directly.**
  When you do this, mark the correction inline so the audit trail is
  preserved — e.g., add a `> **CORRECTED [YYYY-MM-DD] from source
  verification:**` block immediately after the original (wrong)
  paragraph, summarising what was wrong and pointing to your
  verification notes file for the evidence. Don't silently rewrite
  history; the prior session's reasoning is useful context even when
  the conclusion was off.
- **OR** leave the prior notes alone and put the correction in your
  own verification notes file with a clear "§N of prior notes is
  wrong because…" header.

Pick whichever is cleaner per correction. Major reversals (headline
finding turns out wrong) warrant editing the prior file so the
implementation session doesn't read a wrong headline. Minor
refinements (a citation, a code snippet) belong in the verification
file. Use judgment.

## Handling ambiguity (important)

The user has explicitly asked that research sessions not make
speculative guesses. If you find something ambiguous, contradictory,
or unanswerable from source:

- DO record every source you consulted with citation.
- DO present all candidate answers when sources disagree.
- DO mark uncertainty levels explicitly (high / medium / low /
  needs-implementation-confirmation).
- DO add to the "Open questions for the main session" section of
  your output — the main session will bring those to the user.
- DO NOT pick one source over another without recording the
  alternatives.
- DO NOT invent API behavior. "No documentation found for this"
  is a valid finding.

## Required output

Write your verification notes to this exact absolute path:

`<repo-root>/poc-swift-display/XrealPOC2/POC4H_RESEARCH_VERIFICATION_NOTES.md`

Per the "Corrections allowed" section above, you MAY also edit the
prior notes file at
`<repo-root>/poc-swift-display/XrealPOC2/POC4H_RESEARCH_NOTES.md`
when source-level verification reveals errors big enough that the
implementation session shouldn't read the original wording. Always
mark such edits as `> **CORRECTED [date] from source verification:**`
blocks; never silently rewrite.

The implementation session will read both files in sequence (prior
notes, then verification notes). Your verification notes are
expected to contain the bulk of new content; corrections to the prior
file are the exception, not the rule.

Structure the verification notes as:

1. **Verification summary.** One paragraph: of the prior notes'
   headline claims, what verified, what refined, what got refuted.
2. **V1. SDL3 exclusive-fullscreen path** — your findings with file
   paths and line numbers. If your conclusion differs from the
   prior notes, say so explicitly.
3. **V2. BetterDummy CGVirtualDisplay pattern** — same.
4. **V3. BetterDisplay soft-disconnect** — same.
5. **V4. Apple "Managing your game window" page** — same.
6. **V5. Xcode SDK header annotations** — verbatim or "not accessible
   in this environment."
7. **V6. Anything postdating the prior research** — list of new
   findings, or explicit "no new information found."
8. **Sample code extracted from source** — concrete snippets you
   pulled from SDL3 / BetterDummy / BetterDisplay, with file path,
   line range, and license attribution. The implementation session
   will use these as starting patterns.
9. **Updated open questions for the main session.** Take the prior
   notes' Q1–Q12, and update each:
   - "Q5" gets a concrete answer from V1
   - "Q12" gets a concrete answer from V3
   - Add any NEW open questions surfaced by this verification pass
   - Mark each as "technical detail" (further research can answer)
     vs "product/design decision" (user must decide).
10. **References.** Repos cloned, files read, URLs consulted.

Target length: ~2000–4000 words. Be dense and cite-heavy. The prior
notes do the explaining; this document does the verification.

## Final note

This verification pass exists because of an environmental constraint
in the prior session (proxy-blocked source access), not because the
prior session's reasoning was wrong. Most of its conclusions should
hold up. Your job is to either confirm that ("the existing notes are
correct, here's the source-level evidence") or correct it ("the
existing notes say X, but the SDL3 source actually does Y, here's
the file and line"). Both outcomes are valuable — don't feel
pressure to find disagreement to justify the session.

Begin.
