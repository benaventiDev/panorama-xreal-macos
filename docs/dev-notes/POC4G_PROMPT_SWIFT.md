# POC 4G — Virtual display capture (Swift session)

You are the Swift implementation session for the Xreal Mac AR app project.
Project path:

`<repo-root>/poc-swift-display/XrealPOC2/`

This POC replaces the main-display capture path that POC 4B established
with capture of a **virtual display** created by BetterDisplay (free).
This is the first step toward the multi-monitor product goal — once we
can capture *one* virtual display, POC 4H lays out two of them in 3D
space.

## Context to read first

1. `<repo-root>/poc-swift-display/XrealPOC2/POC4B_LIVE_CAPTURE_NOTES.md`
   (or whichever file documents the existing SCKit pipeline) — current
   capture wiring, target display selection, IOSurface zero-copy path.
2. `<repo-root>/poc-swift-display/XrealPOC2/POC4F_AUTO_SETUP_NOTES.md`
   — current launch sequence and display attach state machine.
3. `<repo-root>/poc-swift-display/XrealPOC2/POC4E_MONITOR_SIZE_NOTES.md`
   — what was just added (uniform scale, yaw-only billboard default).
4. The current capture-source code in the project — find the spot where
   `CGMainDisplayID()` (or equivalent) selects the capture target, plus
   the `SCContentFilter` / `SCStreamConfiguration` setup.

## Unknowns this POC must answer

1. Does `SCShareableContent.displays` enumerate BetterDisplay's virtual
   displays? If not, the approach is dead and we report back instead
   of forcing it.
2. Does a virtual-display capture stream produce the same kind of
   IOSurface-backed frames as the main-display capture (FPS, zero-copy
   path)?
3. Does "drag window to virtual display → see in AR quad" actually
   work end-to-end?
4. Does the macOS Sequoia "How do you want to use this display?"
   dialog also fire for virtual displays the way it did for the
   glasses display? (Unknown — flag if it does.)

## Step 1 — Walk the user through BetterDisplay setup (BEFORE writing code)

The user has not installed BetterDisplay yet. **Drive this
interactively** — don't write code until they confirm the virtual
display exists.

Instructions to give them:

1. Download BetterDisplay (free version) from
   `https://github.com/waydabber/BetterDisplay/releases` — the
   `BetterDisplay.dmg` from the latest release. The free edition
   supports virtual displays; the Pro features are not needed.
2. Install: open the DMG, drag BetterDisplay.app to Applications,
   launch it. Grant the permissions it requests (Accessibility for
   menu-bar features; not all are strictly required, but minimal
   friction to grant what it asks).
3. From the BetterDisplay menu-bar icon → "Create new virtual screen"
   (or similar wording — UI may vary by version). Configure:
   - Resolution: **2560 × 1440**
   - Refresh rate: default (60 Hz is fine)
   - Name: leave default or set to something memorable like
     "XrealVirtual" (whatever shows up in the menu-bar listing later
     is what we'll match against in code).
4. Verify the virtual display appears in **System Settings → Displays**.
   It should show up as an additional display.
5. Set its "Use as:" to **Extended Display** (same workaround we used
   in POC 4F — suppresses the macOS arrangement dialog on subsequent
   connects).
6. Ask the user to drag any visible window (Finder, Safari, anything)
   onto the new virtual display in System Settings → Displays'
   arrangement view, then confirm: "Can you see that window's content
   when you mouse over to the virtual screen area? (You won't see it
   visually on your Mac display since the virtual display has no
   physical screen, but you can confirm the window moved by checking
   Window menu → it should list as 'on Virtual Display' or similar)."
7. Note: this BetterDisplay setup is a **one-time user prerequisite**,
   parallel to the POC 4F macOS Extended-Display default. Worth
   recording in the notes file.

Only after the user confirms the virtual display exists and is in
"Extended Display" mode do you proceed to Step 2.

## Step 2 — Probe what's visible to ScreenCaptureKit

Before changing capture code, write a small probe — either inline in
the existing app or a temporary console-only test — that enumerates
`SCShareableContent.current.displays` and prints, for each:

- `displayID` (CGDirectDisplayID)
- `width × height` in points
- `frame` rect
- Any name/title-like property available (some SCKit versions expose a
  `.name` or similar)

Cross-reference with `CGGetOnlineDisplayList(...)` and
`NSScreen.screens` so you have a complete picture of what each layer
sees. The virtual display should be in all three; if it's not in
`SCShareableContent`, that's the killer failure mode — report back
before going further.

Show the user the probe output and confirm with them which entry is
the BetterDisplay virtual one (by resolution and the position they
arranged it in).

## Step 3 — Wire virtual-display capture

Once you know which `SCDisplay` corresponds to the virtual display:

- Add a way to **identify** the virtual display robustly. Preferred:
  match by display name (whatever string BetterDisplay exposes — check
  the probe output). Fallback: match by resolution + "not the main
  display" if name is unavailable.
- Capture source becomes a small enum or state variable:
  `enum CaptureSource { case main, virtual }`.
- On launch, **default to `.virtual`**. If the virtual display can't
  be found (BetterDisplay not running, virtual screen deleted, etc.),
  log a warning and fall back to `.main` so the app still works.
- Add keybindings:
  - `M` → switch to main-display capture
  - `V` → switch to virtual-display capture
  Both should hot-swap the SCKit stream without restarting the app
  (stop the existing stream, build a new `SCContentFilter` /
  `SCStreamConfiguration` for the new target, start). Log the swap.
- Don't collide with existing keys: arrows (position), `[`/`]` (IPD),
  `R` (recenter), `,`/`.` (depth, if used), `=`/`-` (POC 4E scale),
  `B` (POC 4E billboard toggle), Esc (quit).

If `SCStreamConfiguration` needs explicit dimensions, set them from
the chosen `SCDisplay.width × .height` (i.e. 2560 × 1440 for the
virtual display, whatever the main display is for `.main`). Texture
size into the renderer will change between modes — make sure the
texture-creation path handles that without leaking.

## Step 4 — Build verification

- `BuildProject` clean, zero errors, zero warnings.
- No crashes on launch with or without the virtual display present
  (test the fallback path by quitting BetterDisplay → relaunch app →
  it should warn-and-fall-back to main).

## Step 5 — Wear-test (REQUIRED, interactive)

Drive this with the user step by step. Don't declare success on
build-passing alone.

1. **Cold launch with BetterDisplay running.** App should launch onto
   the glasses (POC 4F state machine) and the AR quad should show the
   virtual display's content — most likely a blank desktop background
   since the user hasn't dragged anything there yet. Confirm with the
   user that they see the AR quad with virtual-display content (will
   look like a mostly-blank screen, but that's fine — the empty
   desktop counts as "the virtual display's content").
2. **Drag a window to the virtual display.** Ask the user to drag a
   Finder window or Safari window onto the virtual display area in
   System Settings → Displays arrangement. Then ask them to look at
   the AR quad. Does the window now appear there?
3. **Toggle to main.** Press `M`. AR quad should now show the Mac's
   main display content. Confirm.
4. **Toggle back to virtual.** Press `V`. AR quad should return to
   virtual-display content. Confirm round-trip.
5. **Capture quality / latency.** Ask the user if the virtual-display
   capture feels meaningfully different from main capture — any
   stuttering, lower FPS, ghosting, weird scaling artifacts? Useful
   to know whether BetterDisplay's virtual display path has any
   downsides.
6. **Resize and billboard still work.** Confirm `=`/`-`, `B`, arrows,
   `R` all still function with the virtual-display capture. (No
   reason they shouldn't, but worth confirming since we touched the
   capture pipeline.)

Capture verbatim user quotes for the notes file.

## Notes file — write to this exact path

`<repo-root>/poc-swift-display/XrealPOC2/POC4G_VIRTUAL_DISPLAY_NOTES.md`

Structure:

- **What this POC was for** (one paragraph).
- **BetterDisplay one-time prerequisite** — what the user did, exact
  version installed, name of the virtual display, resolution chosen,
  permissions granted. Anyone reading this should be able to
  reproduce.
- **What SCKit sees** — the probe output showing how the virtual
  display appears (display ID, name property, dimensions).
- **Code changes** — files touched, relevant diffs inline. Document
  the matching strategy you used (by name? by resolution? by ID?) and
  why.
- **Build verification.**
- **Wear-test results** — verbatim user quotes for each of the steps.
- **Surprises** — anything unexpected (Sequoia dialog firing for
  virtual displays? SCKit behaving differently? FPS difference?).
- **Open items / follow-ups.**
- **Outcome** — A / B / fail, in the project's usual style.

## Git commit

After wear-test passes and notes are written, **ask the user** whether
to commit. Suggest a message like:

```
POC 4G — virtual display capture via BetterDisplay

- Default capture source is BetterDisplay virtual display (2560×1440)
- M / V toggle to switch between main and virtual display
- Fallback to main if virtual display not found
- See POC4G_VIRTUAL_DISPLAY_NOTES.md for setup and wear-test results

```

Do NOT run `git commit` until the user approves.

If anything fails (SCKit doesn't see the virtual display, capture
glitches, etc.), do not commit. Leave the working tree dirty, write
up what you learned in the notes, and report back to the user.

## Rules of engagement

- One POC, one major unknown (validated capture of a virtual display).
- Don't expand scope to multi-monitor (that's POC 4H) or floating
  windows (POC 4I). Single virtual display is enough.
- Don't assume — verify with the probe before wiring up the swap. If
  the virtual display doesn't appear in `SCShareableContent`, STOP
  and report.
- Drive the BetterDisplay setup interactively — don't write code in
  parallel while the user is configuring BetterDisplay.
- Don't commit autonomously.
