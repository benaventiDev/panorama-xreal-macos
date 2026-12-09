# POC 4G (rewritten) — Bundled BetterDisplay + virtual-display capture

You are the Swift implementation session for the Xreal Mac AR app project.
Project path:

`<repo-root>/poc-swift-display/XrealPOC2/`

## Why this prompt was rewritten

The previous POC 4G prompt assumed the user would install BetterDisplay
manually. The user (correctly) pushed back: the deliverable will run on
multiple developer machines, and a manual-install dependency means the
app itself can't be considered "running on a fresh machine." The prior
session stopped before doing any code and wrote
`POC4G_SESSION_NOTES_INCOMPLETE.md` documenting the disagreement.

The main session has since researched ScreenCaptureKit + BetterDisplay
compatibility and found strong direct evidence the combination works:

- **`toho-stdio/sidecar-portrait-macos`** (Jan 2026, macOS 14+) — a
  working SCK + virtual-display + Metal-shader app, very close to our
  architecture.
- **[BetterDisplay issue #1411](https://github.com/waydabber/BetterDisplay/issues/1411)**
  — BetterDisplay's own PIP/streaming feature uses SCK to capture
  BetterDisplay virtual screens in production (v2.0.7+).
- **Known caveat** (not blocking POC 4G; flag for POC 4H): Apple Dev
  Forums thread 786829 + BetterDisplay issue #4405, FB17797423 — SCK
  gets confused with **multiple** hot-plugged virtual displays. Single
  virtual display works fine. Don't worry about this for POC 4G.

So this POC commits to the user's requirement (app handles install,
nothing manual) and folds the SCK-visibility validation into the
combined work.

## Scope — everything in one POC

1. Embed `BetterDisplay.app` inside `XrealPOC2.app`.
2. On launch, check if a virtual display matching our config exists.
   If not, launch the embedded BetterDisplay and drive its CLI to
   create one.
3. Handle the first-run system-extension approval flow gracefully
   (single user-facing "Allow" click in System Settings → Privacy &
   Security).
4. Wire ScreenCaptureKit to target the virtual display instead of
   `CGMainDisplayID()`.
5. `M` / `V` toggle to hot-swap capture source between main and
   virtual.
6. Default to virtual on launch; fall back to main if virtual setup
   fails (so the app still does *something* even in failure paths).

## Context to read first

1. `<repo-root>/poc-swift-display/XrealPOC2/POC4G_SESSION_NOTES_INCOMPLETE.md`
   — full background on why this POC was rescoped, plus technical
   findings the prior session preserved (file locations, free keycodes
   for `M` / `V`, `CODE_SIGN_ON_COPY = NO` requirement, etc.). Once
   you've absorbed this, you can delete the file (or leave it — main
   session will clean it up).
2. `<repo-root>/poc-swift-display/XrealPOC2/POC4F_AUTO_SETUP_NOTES.md`
   — current launch state machine. POC 4G layers a new step in front
   of (or alongside) the existing auto-setup.
3. `<repo-root>/poc-swift-display/XrealPOC2/POC4E_MONITOR_SIZE_NOTES.md`
   — current renderer state (resize, yaw-only billboard default).
4. The current `ScreenCapture.swift` and the capture-source call site
   the previous session identified at `ScreenCapture.swift:75-83` and
   `AppDelegate.swift:131-156`.

## Step 1 — Get the BetterDisplay binary

The user will download BetterDisplay (free) once and hand you the
`.dmg`. Then it lives inside the repo so the bundling works on every
fresh checkout.

Walk the user through this interactively:

1. Ask them to download `BetterDisplay-vX.Y.Z.dmg` from the latest
   release at the **official GitHub releases page**:
   `https://github.com/waydabber/BetterDisplay/releases`
   (latest as of the time this prompt was written is v4.x for
   macOS Sequoia / Tahoe 26).

   **IMPORTANT — do NOT download from `betterdisplaymac.com`.** That
   is a third-party SEO site, not the developer's site. The
   developer's actual official site is `betterdisplay.pro` (for Pro
   licenses) and the source/binaries live on the waydabber/BetterDisplay
   GitHub repo. Anything else is unverified.

   Tier: the **free edition is the expected fit** — per the
   developer's wiki, "Virtual screen creation", "Virtual screen
   association", and "Command Line Integration" (betterdisplaycli) are
   all free. The free build also includes a 14-day Pro trial that
   activates all Pro features for testing. The one row that needs
   verification during this POC: the wiki distinguishes "Custom
   virtual screens" as a Pro feature, separate from basic "Virtual
   screen creation". If the 2560×1440 resolution we want isn't in the
   free tier's preset list and requires the "custom" feature, we'll
   either pick a different free preset OR the user buys Pro
   ($21.99/€19.99 one-time at betterdisplay.pro) for the production
   app. The 14-day trial covers the POC regardless. Document which
   case we're in.

2. Tell them to mount the DMG (don't install — we don't want
   BetterDisplay in `/Applications`; we want it bundled into our app)
   and copy `BetterDisplay.app` out of the DMG into the repo at:
   `<repo-root>/poc-swift-display/XrealPOC2/Vendor/BetterDisplay.app`
3. **Critical decision: should `Vendor/BetterDisplay.app` be checked
   into git, or `.gitignore`d with a "download it yourself" README?**
   For a small group of developers, **checking it in is the right
   call** — that's the whole point of bundling. BetterDisplay is
   ~50–80 MB. Add a top-level `Vendor/README.md` documenting which
   version was bundled, where to update it from, and the GPL-3.0
   notice + link back to the BetterDisplay repo. Confirm this with
   the user before committing the binary, since it's a sizable add
   to the repo.
4. Record the BetterDisplay version number in the notes.

## Step 2 — Bundle BetterDisplay.app into XrealPOC2.app

Xcode build phase work:

1. Add `Vendor/BetterDisplay.app` to the project (drag-in as a
   reference, **don't copy** — let it sit in `Vendor/`).
2. Add a "Copy Files" build phase that copies `BetterDisplay.app`
   to `XrealPOC2.app/Contents/Resources/BetterDisplay.app`. Settings:
   - Destination: **Resources**
   - Subpath: empty
   - `CODE_SIGN_ON_COPY = NO` ← critical. Xcode's default is YES,
     which re-signs the embedded app and invalidates BetterDisplay's
     own signature, breaking its system extension.
3. Run a build and verify with `ls -la
   XrealPOC2.app/Contents/Resources/BetterDisplay.app/Contents/MacOS/`
   that the embedded app's binary is intact (correct size, mode,
   signature with `codesign --verify` shows BetterDisplay's signing
   identity unchanged).
4. Verify `betterdisplaycli` is reachable at
   `XrealPOC2.app/Contents/Resources/BetterDisplay.app/Contents/Resources/betterdisplaycli`
   (or wherever BetterDisplay actually ships it — `find` to confirm).
   Note the full path in the notes; the launcher code needs it.

## Step 3 — First-run state machine

New file or section in `AppDelegate.swift`: `VirtualDisplayManager`
(or similar) that runs on `applicationDidFinishLaunching` BEFORE the
existing POC 4F display-attach logic.

Pseudocode:

```
on launch:
    if SCShareableContent.current.displays contains a display matching
       our virtual-display config (name = "XrealVirtual", resolution
       2560x1440):
        // Already set up — skip ahead to capture
        proceed to capture setup
        return

    // Need to bring BetterDisplay up
    if BetterDisplay is not already running:
        NSWorkspace.shared.openApplication(at: embeddedBetterDisplayURL,
                                            configuration: ...)
        // First-run case: macOS may show system-extension approval
        // dialog. The user clicks Allow. Subsequent launches skip
        // this. No API can dismiss it.

    poll for BetterDisplay's main process to be ready (cli responds)
    run: betterdisplaycli create-virtual-screen --name XrealVirtual
                                                 --resolution 2560x1440
         (use the actual flag names the cli expects — `betterdisplaycli
          help` will document them; run it once during dev to figure
          out the exact syntax)

    poll SCShareableContent.current.displays for the new display to
    appear (timeout ~10s)

    if it appeared:
        proceed to capture setup
    else:
        log warning, fall back to main-display capture
```

This is the right place to use Swift's `async/await`. Don't block
main; surface state to the UI (or just log heavily — POC, not
shipping product).

**First-run UX:** if the system-extension approval dialog appears,
log a clear message to the console telling the user what's happening.
Optional polish: show a small overlay window with text like
"Setting up virtual display — please click Allow in System Settings
when prompted."

## Step 4 — Capture-source swap

With the virtual display now in SCK's enumeration, wire the capture
target.

- `ScreenCapture.swift` — parameterize the capture target instead of
  hardcoding `CGMainDisplayID()`. Pass in a `CGDirectDisplayID` (or
  an `SCDisplay`) to the capture init. Match the existing IOSurface +
  CVMetalTextureCache path; don't disturb the zero-copy chain.
- Add `start(targetDisplay: SCDisplay)` and `stop()` /
  `restart(with: SCDisplay)` to the capture class.
- AppDelegate or GameViewController tracks the current
  `CaptureSource: enum { main, virtual }` and the live `SCDisplay`.

Keybindings (free per the prior session's audit — see
`POC4G_SESSION_NOTES_INCOMPLETE.md` step 3, "Technical findings"):

- `M` (keycode 46) → switch to main-display capture
- `V` (keycode 9) → switch to virtual-display capture

Both should hot-swap the SCKit stream without restarting the app. Log
the swap to console.

## Step 5 — Texture/scaling considerations

The virtual display is 2560×1440 and the main display is whatever the
user's screen is. The Metal renderer treats whatever texture comes in
as the quad surface — the aspect ratio is determined by the quad
geometry (16:9, set in POC 4E), not the texture.

Quick math: 2560×1440 = 16:9 exactly. So no letterboxing or pillarbox
needed when capturing the virtual display. The main display is likely
also 16:9 on the dev Mac (1920×1200 or 2560×1600 are 16:10; verify
what shows up). If the main display isn't 16:9, you'll see vertical
stretch/squash when toggled to `M` — flag it but don't fix it in this
POC. The point of `M` is debug fallback, not production-quality main
capture.

`SCStreamConfiguration.width` / `.height` should match the chosen
display's resolution exactly to avoid SCKit doing its own scaling.
Update these on every hot-swap.

## Step 6 — Build verification

- `BuildProject` clean, zero errors, zero warnings.
- `codesign --verify --strict --verbose=4
   XrealPOC2.app/Contents/Resources/BetterDisplay.app` returns valid
  (proves `CODE_SIGN_ON_COPY = NO` is working as expected).
- App launches without crashing even if the system extension prompt
  hasn't been approved yet (graceful fallback to main capture).

## Step 7 — Wear-test (REQUIRED, interactive)

This is the longest wear-test we've done because there are several
distinct phases to validate.

### Phase A — Fresh-machine flow (simulated)

You can't actually wipe the dev Mac, but you can simulate the
first-run experience by:

1. Quit XrealPOC2 if running.
2. In System Settings → Privacy & Security → System Extensions,
   disable BetterDisplay's extension (if it was previously approved).
3. Quit BetterDisplay if it's running.
4. Delete any virtual displays BetterDisplay had previously created.
5. Launch XrealPOC2 fresh.

Expected: the app launches the embedded BetterDisplay, macOS shows
the system-extension approval dialog, user clicks "Allow", BetterDisplay
finishes loading, the app's CLI subprocess creates the virtual
display, SCK enumerates it, the AR quad starts showing the
virtual-display content. Walk the user through each step and
capture verbatim feedback at each.

### Phase B — Warm-launch flow

Quit the app and relaunch. Expected: virtual display is already
present (BetterDisplay remembers its config), the app skips the
setup steps, launches straight into AR with the virtual-display
content visible on the quad. Should be ~2 seconds, same as POC 4F.
Confirm with user.

### Phase C — Drag-window-to-virtual flow

Ask the user to drag a Finder window or Safari window onto the
virtual display area in System Settings → Displays' arrangement
view, then ask them to look at the AR quad. The window should now
appear there.

### Phase D — M/V toggle

Press `M`. AR quad should show Mac main display content. Press `V`.
Back to virtual display. Round-trip cleanly. Capture user's verbatim
reaction to capture quality / latency differences (if any).

### Phase E — Resize and billboard still work

Confirm `=`/`-` (quad scale), `B` (billboard toggle), arrows, `R`
all still function with the virtual-display capture source. Same as
they did with main-display capture.

### Phase F — App quit and re-launch behavior

Quit the app. Does BetterDisplay stay running, or does it quit too?
Either is acceptable, but document which one. If BetterDisplay quits
with the app, the next launch will need to re-launch it (which the
state machine handles). If it stays running, subsequent app launches
are faster.

## Notes file — write to this exact path

`<repo-root>/poc-swift-display/XrealPOC2/POC4G_VIRTUAL_DISPLAY_NOTES.md`

(The same path the original POC 4G prompt called out — this notes
file is the canonical POC 4G writeup. The `POC4G_SESSION_NOTES_INCOMPLETE.md`
from the prior session is just context for this session and can be
deleted once you've written the real notes.)

Structure:

- **What this POC was for** — one paragraph including the rescope
  story (manual install → bundled).
- **BetterDisplay version bundled** + path in the repo.
- **Xcode bundling setup** — Copy Files phase config, the
  `CODE_SIGN_ON_COPY = NO` rationale, paths under
  `XrealPOC2.app/Contents/Resources/`.
- **First-run state machine** — what runs, in what order, with what
  timeouts. The `betterdisplaycli` command line you settled on.
- **Capture source swap** — what changed in `ScreenCapture.swift`,
  M/V toggle wiring.
- **Build verification** — clean build, codesign verify pass.
- **Wear-test results** — verbatim user quotes for all six phases.
- **Surprises** — anything unexpected. Did the SCK enumeration just
  work? Did the system-extension prompt look different from
  expected? Did the CLI need different flags?
- **Open items / follow-ups** — and explicitly flag for POC 4H: the
  multi-virtual-display SCK bug (Apple FB17797423). POC 4H will
  need to handle it (probably: create all virtual displays before
  starting any SCStream, never hot-add).
- **Outcome** — A / B / fail.

## Git commit

After everything passes, **ask the user** whether to commit.

The commit will be large (bundled BetterDisplay binary is ~50–80 MB).
Suggest a message like:

```
POC 4G — bundled BetterDisplay + virtual display capture

- Embed BetterDisplay vX.Y.Z under Vendor/, copy into app bundle Resources
- First-run flow auto-launches BetterDisplay and creates 2560x1440 virtual display via betterdisplaycli
- Default capture source is virtual display; M/V toggle for main fallback
- See POC4G_VIRTUAL_DISPLAY_NOTES.md for full setup and wear-test results

```

Do NOT commit until the user approves. If the binary commit is
oversized for git comfort (>100MB warnings, etc.), consider Git LFS
or `.gitignore` + a build-time copy step that fetches from a known
location — but discuss with the user before pivoting away from the
straightforward "commit the binary" plan.

If anything fails (SCK can't see the virtual display even after the
CLI says it was created; the system-extension approval is rejected;
the CLI flags don't work as expected), do not commit. Leave the work
in progress, document what you learned in the notes, report back.

## Rules of engagement

- **The user's requirement is real and load-bearing**: the app handles
  the BetterDisplay install, no manual external steps beyond clicking
  "Allow" on the first-run system extension prompt. Don't fall back
  to "ask the user to install BetterDisplay manually" if you hit
  friction. If you can't make the bundling work, halt and report
  back — main session re-plans rather than this session lowering
  the bar.
- One POC, but several internal steps. Each step is small. Don't
  expand scope to POC 4H multi-monitor.
- The SCK + virtual display combination is **highly likely to work**
  (~95% per research). If it doesn't, that's a major surprise worth
  detailed reporting.
- Don't commit autonomously.
- Drive setup interactively. Don't write the bundling code in
  parallel while the user is mounting the DMG.
