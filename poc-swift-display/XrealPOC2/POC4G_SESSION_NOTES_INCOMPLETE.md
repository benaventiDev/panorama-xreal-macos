# POC 4G — Session notes (INCOMPLETE)

**Status: not done. No code changes. No commits. Nothing in the working
tree was modified.** This file is a handoff to the orchestrating
("main") session, not the eventual POC 4G completion writeup. When POC
4G is actually executed, it should land at
`POC4G_VIRTUAL_DISPLAY_NOTES.md` (the path called out in the original
POC 4G prompt) — this file should be deleted at that point.

## What was scoped

POC 4G as briefed: validate that ScreenCaptureKit can enumerate and
capture a BetterDisplay-created virtual display, swap the existing
`CGMainDisplayID()` capture source for the virtual display, add an
`M` / `V` toggle to hot-swap between main and virtual capture, with a
fallback to main if the virtual display isn't found.

Driving instructions explicitly said: **walk the user through
BetterDisplay setup before writing any code**, and only proceed once
the user confirmed the virtual display existed.

## What actually happened

The session never got past Step 1 (BetterDisplay install). The user
raised a distribution concern that the main session's POC 4G prompt
hadn't accounted for, and after some back-and-forth we agreed not to
do POC 4G work in this session at all. Specifics below.

### Step 1 — BetterDisplay install (did not happen)

I gave the user the install steps from the POC 4G prompt verbatim
(download the BetterDisplay DMG from the official GitHub releases,
drag to Applications, launch, create a 2560×1440 virtual display, set
"Use as: Extended Display", verify in System Settings → Displays).

Before installing, the user pushed back on the per-machine prereq
model: "Im developing the app inside this computer but will use it in
other computer so if I insall better display myself it will work in
this computer but not in others is there a way to download that
package and put it as a part of this app, so that way when we use the
app in another computer dont need to install a lot of dependencies".

This is a reasonable product concern — the deliverable is supposed to
run on multiple developer machines without each one needing a manual
BetterDisplay install — but it wasn't anticipated by the POC 4G prompt.

### Bundling discussion (this is the substantive output of the session)

I explained the technical constraints around bundling BetterDisplay
inside `XrealPOC2.app`. The user re-stated they were fine with the
trade-offs and asked again whether bundling was feasible. We
converged on the following:

**The user is OK with:**
- One-time permission dialogs on each new machine (system extension
  approval in System Settings → Privacy & Security, accessibility
  grant for BetterDisplay, etc.). They explicitly do not require
  silent install.
- Skipping App Store distribution / formal code signing. The app
  ships only to themself and a small group of developers, not the
  public.
- GPL-3.0 implications of redistributing BetterDisplay. For their
  use case ("a few other developers"), GPL compliance is satisfied
  by linking to BetterDisplay's GitHub repo in an About dialog or
  README. They were not surprised by this and accept it.

**The user is not OK with:**
- Telling each new developer "go install BetterDisplay separately
  from this URL before you can run the app." That's the friction
  they're trying to eliminate.

### Concrete bundling approach (agreed-on sketch, not yet implemented)

This is the plan we converged on for a future POC (call it POC 4G.5
or whatever the main session prefers):

1. Embed `BetterDisplay.app` inside
   `XrealPOC2.app/Contents/Resources/BetterDisplay.app` via an Xcode
   Copy Files build phase. Set `CODE_SIGN_ON_COPY = NO` so Xcode
   doesn't try to re-sign the embedded `.app` (it would invalidate
   BetterDisplay's own signature and break its system-extension
   activation).
2. On `applicationDidFinishLaunching`, check whether the virtual
   display exists. Probe via `SCShareableContent.current.displays`
   for a display matching the configured name/resolution.
3. If not present: `NSWorkspace.shared.openApplication(at:configuration:)`
   the embedded `BetterDisplay.app`. macOS shows the system-extension
   approval dialog on first launch on a new machine. The user clicks
   "Allow" once; the dialog never reappears after that.
4. Use `betterdisplaycli` — which ships inside
   `BetterDisplay.app/Contents/Resources/` — as a subprocess to
   programmatically create the 2560×1440 virtual display. This means
   no UI walkthrough required for the developer; the app creates the
   virtual display on their behalf.
5. Poll `SCShareableContent.displays` until the virtual display
   appears, then start the SCKit capture against it (POC 4G's core
   work).

This is meaningful work — embed phase, first-run state machine,
`betterdisplaycli` subprocess wrapper, polling for the virtual
display to appear, error paths for "user denied the system extension"
— but it's all bog-standard macOS app integration. No exotic APIs,
no entitlements the user can't get.

### Why this session stopped before doing any of it

I recommended **splitting the work**: do POC 4G as originally scoped
this session (manual BetterDisplay install on the dev machine,
validate that SCKit can see and capture the virtual display, ship the
M/V toggle and fallback), then do bundling as POC 4G.5 in a separate
session with the capture path already known-good underneath it.

My reasoning: POC 4G's stated unknown is "does SCKit even see virtual
displays at all?" — the prompt called this out as the killer failure
mode that would invalidate the whole approach. If we built the
bundling/auto-install layer first and SCKit can't see virtual
displays, the bundling work is dead weight. Validate the foundation
first, package it second.

The user pushed back twice on this sequencing — they would prefer the
bundling to be part of the same POC, not deferred. After my second
recommendation to split, they decided to stop the session entirely
and take the scope question back to the main session rather than
proceed with the manual-install approach.

Their exact framing: "Yeah I think you should not do that, instead
please write your notes about why you didnt do your job and the
decisions we made so I can update that with the main session". The
"didnt do your job" phrasing is theirs — for the record, I didn't
refuse to bundle; I recommended sequencing. The choice to stop the
session was the user's, and a reasonable one given the disagreement.

## Technical findings preserved from this session (do not lose these)

Even though no code shipped, the session surfaced things worth keeping:

1. **`ScreenCapture.swift:75-83` is the capture-source selection
   site.** Currently hardcoded to `CGMainDisplayID()`. Swapping the
   target display is a small surgical change to this file; the
   IOSurface/CVMetalTextureCache path doesn't care which display
   feeds it.
2. **`AppDelegate.swift:131-156` is `startScreenCapture(renderer:)`.**
   This is where capture is started today. To support hot-swap (M/V
   toggle), the `ScreenCapture` class needs `stop()` / restart-with-
   new-target methods, and the AppDelegate (or GameViewController)
   needs to know about the swap.
3. **`GameViewController.swift:58-104` is the keybinding switch.**
   Used keycodes: `[`(33) `]`(30) `R`(15) arrows(123-126) `,`(43)
   `.`(47) `=`(24) `-`(27) `B`(11) Esc(53). **`M` (keycode 46) and
   `V` (keycode 9) are free** — no collisions when POC 4G is wired up.
4. **POC 4F's Extended-Display per-display default workaround** —
   the same trick the user used to suppress the macOS Sequoia "How
   do you want to use this display?" dialog for the glasses display
   — will apply to BetterDisplay's virtual display too. Worth
   verifying when POC 4G actually runs; the prompt called it out as
   an unknown.
5. **BetterDisplay ships `betterdisplaycli`** — a Swift CLI tool
   inside its bundle that exposes programmatic control of virtual
   displays. This is the API surface we'd drive from XrealPOC2 in
   the bundling work. The user doesn't need to know the CLI exists;
   the app uses it under the hood.
6. **DriverKit system extensions cannot be silently installed.**
   Even for unsigned / small-group / personal use, macOS forces a
   "Allow" click in System Settings → Privacy & Security on first
   activation. No API bypass exists. The user accepts this.
7. **`CODE_SIGN_ON_COPY = NO`** for the embedded BetterDisplay.app
   is non-obvious but important. Xcode's default is to re-sign
   nested apps, which would invalidate BetterDisplay's signature and
   break its system-extension activation. Anyone implementing the
   bundling work needs to know this.

## Original POC 4G unknowns — still unknown

None of these were answered this session:

- Does `SCShareableContent.displays` enumerate BetterDisplay's virtual
  displays?
- Does virtual-display capture produce the same IOSurface-backed
  zero-copy frames as main-display capture, at 60 fps?
- Does "drag window to virtual display → see in AR quad" actually
  work end-to-end?
- Does the macOS Sequoia "How do you want to use this display?"
  dialog fire for virtual displays too? (Probably no, since the
  virtual display has no physical EDID change to trigger it, but
  worth confirming.)

These are the real product risks. Until they're validated, any
bundling work is speculative.

## Recommendations for the main session

The main session needs to decide which of these to do next:

**Option A — original split (my recommendation, but the user resisted).**
1. POC 4G as originally scoped: manual BetterDisplay install on the
   dev machine, validate SCKit can capture it, ship M/V toggle.
2. POC 4G.5: bundle BetterDisplay inside XrealPOC2.app, drive
   `betterdisplaycli` to auto-create the virtual display, handle
   the system-extension approval flow.

   *Pros:* validates the foundation before investing in the
   packaging. If SCKit doesn't see virtual displays, we find out in
   30 minutes, not after a day of bundling work.
   *Cons:* the user has to install BetterDisplay manually on this
   one machine, which they didn't want to do.

**Option B — combine into one bigger POC.**
   Do bundling and capture validation in the same session. The
   bundling itself doesn't require capture to be working; we can
   build the embed + auto-install + `betterdisplaycli` driver, and
   only then try the capture.

   *Pros:* matches what the user actually asked for. They don't
   have to install BetterDisplay manually.
   *Cons:* probably 1–1.5 days of work, and if SCKit can't see
   virtual displays at all, half of it is dead weight. The killer
   failure mode the original prompt flagged is unmitigated.

**Option C — quick probe first, then combined POC.**
   Hybrid: write a tiny throwaway probe (10 minutes) that the user
   can run after a manual install JUST to confirm SCKit enumerates
   the virtual display. If yes, proceed to Option B for the real
   work. The user installs BetterDisplay manually exactly once for
   the probe; after that the bundling flow takes over.

   *Pros:* de-risks the killer failure mode cheaply. The manual
   install is one-time and trivial (5 min). The bundled-app
   experience is delivered.
   *Cons:* still requires the user to do the thing they said they
   didn't want to do, but for only ~5 minutes instead of "every
   time".

If forced to pick, I'd recommend C. It validates the unknown
cheaply and still delivers the user's actual ask (no per-machine
prereq for the eventual app). But this is the main session's call.

## Working-tree state at end of session

- No files modified.
- No commits made.
- No new files written except this one
  (`POC4G_SESSION_NOTES_INCOMPLETE.md`).
- The only pre-existing untracked file noted at session start was
  `XrealPOC2.xcodeproj/project.pbxproj.bak` — that's stale from a
  previous session and unrelated to POC 4G.

The user can delete this notes file once the main session has
absorbed it. The capture-source code in `ScreenCapture.swift` still
targets `CGMainDisplayID()` and behaves exactly as it did at the end
of POC 4F.
