# POC 4G — Virtual display capture via bundled BetterDisplay

Two findings — one technical, one strategic — that don't agree:

- **Technical: A.** ScreenCaptureKit captures BetterDisplay-created virtual
  displays cleanly. Dragging a real macOS window onto the virtual display
  causes it to appear inside the AR quad. Architecturally, the
  "virtual display + SCKit capture + Metal renderer" pattern works.
- **Strategic: fail.** The chosen implementation — embedding `BetterDisplay.app`
  inside `XrealPOC2.app` and driving it programmatically — is not shippable
  to end users in its current form. The first-run user experience requires
  approving a DriverKit system extension, granting Screen Recording to
  BetterDisplay, dismissing BetterDisplay's first-run welcome dialog,
  manually creating a virtual screen through BetterDisplay's GUI, and
  fixing the macOS display arrangement that BetterDisplay's activation
  side-effects shuffled. That's a setup ceremony, not a product. The user
  called this out explicitly during the wear-test and we stopped before
  forcing further automation work that wouldn't reach a shippable bar.

This was rescoped from the original POC 4G prompt in
`POC4G_SESSION_NOTES_INCOMPLETE.md` (prior session's handoff). The original
plan was "manual BetterDisplay install on the dev machine, just validate
capture works." The user pushed back on the per-machine prereq model and
asked for the bundled approach instead. Main session re-planned to bundle
+ capture in one POC. We delivered the bundling; the bundling proved the
capture; the bundling also revealed why it can't ship.

## What was built and what works

### Bundling — works cleanly

- `Vendor/BetterDisplay.app` — extracted from the user-downloaded
  `BetterDisplay-v4.3.3.dmg`. Universal binary, signed by
  `Developer ID Application: Istvan Toth (299YSU96J7)`, notarized + stapled,
  ~57 MB.
- Xcode build phase: `XrealPOC2` target → "Embed BetterDisplay" (Run Script,
  not Copy Files). The script runs `ditto Vendor/BetterDisplay.app
  $TARGET_BUILD_DIR/$WRAPPER_NAME/Contents/Resources/BetterDisplay.app`.
  `ditto` preserves the resource fork, ACLs, xattrs (where relevant), and
  most importantly the existing codesign envelope.
- Build verification: `codesign --verify --strict` on the embedded copy
  reports "valid on disk" and "satisfies its Designated Requirement", and
  `codesign -dvv` still shows `Authority=Developer ID Application:
  Istvan Toth (299YSU96J7)` — our build does NOT re-sign it.

The Run Script approach is the well-established pattern for embedding
third-party signed `.app` bundles. The Copy Files Build Phase approach
we tried first failed Xcode's `builtin-validationUtility` step with
"Embedded binary is not signed with the same certificate as the parent
app." Run Script outputs are invisible to that validator.

### Capture path — works cleanly

- `XrealPOC2/VirtualDisplayManager.swift` — new file. Probes
  `SCShareableContent.displays` for a display whose corresponding
  `NSScreen.localizedName` contains "Virtual", "BetterDisplay", or
  "XrealVirtual". If found, returns the `SCDisplay` for capture.
- `XrealPOC2/ScreenCapture.swift` — refactored from POC 4B. The capture
  target is now a parameter (`SCDisplay`) instead of hardcoded
  `CGMainDisplayID()`. Added `start(targetDisplay:)`, `stop()`,
  hot-swap-via-restart. IOSurface/`CVMetalTextureCache` zero-copy path is
  unchanged.
- `XrealPOC2/AppDelegate.swift` — added `setupCaptureSources(initialSource:)`
  that enumerates displays, caches `mainDisplay` as fallback, attempts
  virtual-display capture, and falls back to main on any failure. Also
  added `switchToCaptureSource(_:)` for hot-swap.
- `XrealPOC2/GameViewController.swift` — keys `M` (kc 46) and `V` (kc 9)
  switch capture source to main vs virtual respectively.

End-to-end wear-test confirmed the capture path:

> User: "Yes blank desktop" — Phase A (capture started, AR quad shows
> Virtual 16:9's wallpaper)

> User: "I dragged a windws to the virtual display and I see it on the
> glasses" — Phase C (window drag end-to-end)

Console at app launch:
```
[capture] SCStream started — display 6 at 2560x1440
POC4F[t=0.636s] capture: capturing virtual display (id=6)
[capture] frame=1 size=2560x1440
```

## What was built and what doesn't work

### URL-scheme auto-creation — never demonstrated

`VirtualDisplayManager.ensureVirtualDisplay()` is wired to open
`BetterDisplay://create?type=VirtualScreen&virtualScreenName=XrealVirtual&resolution=2560x1440`
via `NSWorkspace.shared.open(_:)` after launching the embedded BetterDisplay.
This was supposed to create the virtual display programmatically on first
run, eliminating the need for the user to navigate BetterDisplay's GUI.

It didn't work in any of the wear-test runs. The virtual display never
appeared via that URL call. We don't have a definitive root cause because
each attempt was confounded by some other first-run blocker (Gatekeeper
quarantine dialog, BD's own welcome dialog, system extension approval).
Candidate causes, none verified:

1. URL scheme syntax is wrong. We took it from a model-summarized wiki
   fetch, not from the BetterDisplay project's authoritative docs (the
   wiki page itself failed to load when we tried). The actual scheme
   may differ on case, parameter names, or version.
2. BetterDisplay's URL handler only activates after a UI-driven first-run
   completes. Until the user dismisses the welcome dialog, URL scheme
   calls may queue or drop.
3. 2560×1440 may not be in the free tier's available resolutions. The free
   tier offers "Pre-configured settings" with aspect-ratio buckets
   ("16:9 - HD/4K/5K/6K", etc.) — BD picks a resolution within that
   bucket; you don't specify pixel dimensions. The URL parameter
   `resolution=2560x1440` may simply be ignored.

The matcher in `VirtualDisplayManager.swift` was widened during the
session to find virtual displays by `NSScreen.localizedName` substring
rather than by exact dimensions — that's how it found "Virtual 16:9"
(which BD created at 2560×1440 via the GUI). The widened matcher is
what's currently in the code; the URL-scheme automation code path is
still there but effectively dead.

### M/V hot-swap toggle — not validated

We didn't get to it in the wear-test. The keybindings are wired, the
`switchToCaptureSource(_:)` method exists, the code looks correct, but
nobody pressed M or V during a glasses-on session. Should work; not
empirically confirmed.

## The unshippable-UX story (the strategic finding)

What it actually takes for an end user to go from "downloaded XrealPOC2"
to "windows in AR" with this architecture:

1. Install XrealPOC2.app to /Applications.
2. Grant Screen Recording permission to XrealPOC2 (one-time).
3. Run XrealPOC2.app.
4. macOS shows a Gatekeeper warning about the embedded BetterDisplay
   (quarantine xattr from the developer's download propagates through
   `ditto` into the build output) — this manifested as an unclickable
   modal in our wear-test. Mitigation: the build phase needs to
   `xattr -dr com.apple.quarantine` the embedded copy after `ditto`.
   This change was not yet made; quarantine was stripped one-off on the
   dev machine during the wear-test to unblock progress.
5. macOS pops a DriverKit system extension approval dialog. User opens
   System Settings → Privacy & Security → Allow.
6. BetterDisplay asks for Screen Recording permission for itself
   (separate TCC grant from XrealPOC2's). User grants.
7. BetterDisplay shows its first-run "Check for updates automatically?"
   dialog. User clicks Don't Check or Check Automatically.
8. BetterDisplay's first-run modifies the macOS display arrangement —
   in our wear-test, this auto-mirrored C24F390 to the Air 2 Pro and
   reset the per-display "Use as: Extended Display" default for the
   glasses display. User has to manually un-mirror and re-set the
   per-display default in System Settings → Displays.
9. User opens BetterDisplay's menu → Tools → Displays and Virtual
   Screens → Create New Virtual Screen.
10. Configuration dialog: user picks aspect ratio bucket
    (16:9 - HD/4K/5K/6K), confirms.
11. Virtual screen exists in BD config but is OFF by default. User
    toggles the new entry ON in BD's menu.
12. macOS treats activation as "new display connected" and may mirror
    again. User un-mirrors again.
13. NOW the AR app can find the virtual display.

The XrealPOC2 app can automate exactly zero of steps 5–13. They're all
gated by:
- macOS security policy (system extension approval can't be bypassed —
  see POC 4F's findings about modal display dialogs)
- BetterDisplay's first-run UI (we don't control)
- BetterDisplay's tier rules ("Custom virtual screen" with named
  identifier is a Pro-tier feature; the free tier requires GUI flow)

User's verbatim verdict, mid-wear-test:

> "all of this is too complicated and Im ok doing this but it wont be
> a ready to ship app if the user has to go through all this just to
> make the app work"

This is correct. We rescoped POC 4G specifically to avoid a per-machine
prereq for end users, and the resulting implementation has worse UX than
the per-machine prereq it was meant to avoid.

## Surprises worth recording

1. **`betterdisplaycli` is NOT bundled inside BetterDisplay.app v4.3.3.**
   The previous session's handoff notes claimed it was. It is shipped
   separately (Homebrew or a dedicated GitHub repo). BetterDisplay's
   programmatic surface from outside is the `BetterDisplay://` URL
   scheme, not a bundled CLI. This caused the rewrite mid-implementation
   from "drive the CLI" to "drive the URL scheme".

2. **`ditto` preserves `com.apple.quarantine` from the source.** Apps
   downloaded via Chrome (or any browser) get the quarantine xattr.
   `ditto` is faithful and copies it through. When macOS then tries to
   launch the embedded BetterDisplay from inside our bundle, Gatekeeper
   sees a quarantined, notarized app being launched from a non-standard
   location, and translocates it / prompts for confirmation. The dialog
   appeared in our wear-test with an unclickable "are you sure?" prompt.
   Fix: `xattr -dr com.apple.quarantine` on the Vendor source and/or
   inside the Run Script after `ditto`. We did the one-off strip
   manually during the session; the permanent Run Script change was
   not committed.

3. **POC 4F's "Use as: Extended Display" per-display default is not
   stable across BetterDisplay's first-run.** BD's system extension
   activation re-triggers macOS's display admission flow and resets the
   per-display preference for the glasses. User has to redo it after BD
   first-run. After redoing, it persisted across the rest of the
   session — so the original POC 4F workaround still works, it's just
   not robust against BD installation churn.

4. **BetterDisplay's free tier doesn't let you specify a virtual
   display's pixel dimensions.** You pick an aspect-ratio bucket; BD
   chooses the resolution. For "16:9 - HD/4K/5K/6K", BD on the dev
   machine picked 2560×1440 with the display localizedName "Virtual 16:9".
   Pro tier ("Custom aspect ratio" / "Match aspect ratio and associate")
   exposes more control but is paid.

5. **The matcher had to be widened.** Initial code looked for an exact
   `SCDisplay` size match (`width == 2560 && height == 1440` plus name
   contains "XrealVirtual" or "BetterDisplay"). The widened version
   matches any display whose `NSScreen.localizedName` contains "Virtual",
   "BetterDisplay", or "XrealVirtual" — independent of dimensions —
   precisely because BD's free tier doesn't give us pixel control.

6. **The first-run gauntlet is sequential, not parallel.** Every dialog
   blocks the next. The first time we attempted Phase A, the unclickable
   Gatekeeper dialog (caused by item 2 above) prevented BD from receiving
   the URL scheme call, so no virtual display was ever created, so SCKit
   never saw one, so the capture fell back to main. None of this is
   visible to a debugger — you just see SCKit fall back, with no error
   that explains why.

## Follow-ups / forward paths

### Forward path 1 — abandon the bundle, pivot to `SCContentSharingPicker`

macOS 15+ exposes `SCContentSharingPicker`. The user clicks our app once,
gets Apple's native "what do you want to share?" UI, picks a window/app/
display/portion-of-display, and our app captures that. Zero third-party
dependencies, one permission grant (Screen Recording).

Limits: doesn't give us a true virtual workspace — the user can't drag
windows ONTO an AR-only surface; they're sharing something that already
exists physically.

### Forward path 2 — build our own DriverKit virtual display

This is what BetterDisplay does internally — they open-source the
implementation, so we can read it. We'd write our own DriverKit virtual
display driver, bundled as a `.dext`, with its own system extension
activation. The end-user UX becomes:
- Install app
- Grant Screen Recording (one TCC dialog)
- Approve our driver extension (one Privacy & Security click)
- Done. The virtual display is invisible, automatic, the right resolution,
  and 100% our code path.

Cost: significant engineering investment (weeks). Requires Apple's
DriverKit entitlement (application + review, typically months). Requires
ongoing maintenance as macOS DriverKit evolves.

This is the production-quality path for the "virtual workspace in AR"
product idea. Worth a follow-up POC focused on the smallest viable
DriverKit display driver.

### Forward path 3 — redesign the product

Instead of "AR workspace mirroring macOS windows", have the AR app host
its own content (terminal, browser engine, SwiftUI panels). Different
product entirely; bypasses display capture and virtual displays. Worth
considering if the AR app's ecosystem story is more important than
"works with any macOS app".

### Smaller follow-ups within this POC's code

- Strip quarantine in the Run Script (`xattr -dr com.apple.quarantine
  "$DEST" || true` after the `ditto`). One-line fix, prevents the
  Gatekeeper modal on fresh machine builds.
- M/V keybinding hot-swap is wired but untested. Quick wear-test could
  validate; not load-bearing.
- The URL scheme code path in `VirtualDisplayManager.ensureVirtualDisplay`
  is dead code in practice — either delete it, or fix the URL scheme
  to actually work (would require pinning down BD's real URL syntax,
  probably reading BD's source on GitHub).
- First-run flow needs to ask for permissions BEFORE the glasses are
  connected. The user called this out: "when using the app the first
  time we need to ask for this permission before the glasses are
  connected". Currently we wait for `applicationDidFinishLaunching`
  which fires after the user has plugged in. A pre-glasses bootstrap
  phase would be cleaner.

### Working-tree state at end of session

Modified files:
- `XrealPOC2/XrealPOC2/AppDelegate.swift`
- `XrealPOC2/XrealPOC2/GameViewController.swift`
- `XrealPOC2/XrealPOC2/ScreenCapture.swift`
- `XrealPOC2.xcodeproj/project.pbxproj`

New files:
- `XrealPOC2/XrealPOC2/VirtualDisplayManager.swift`
- `Vendor/BetterDisplay.app` (~57 MB, signed by Istvan Toth)
- `Vendor/README.md` (GPL-3.0 attribution, version note)
- `BetterDisplay-v4.3.3.dmg` (untracked, source DMG)
- `XrealPOC2.xcodeproj/project.pbxproj.poc4g-bak` (pre-edit backup)

NOT committed. Per user direction: do not commit until next POC
direction is decided, because committing the current state advertises
bundled-BetterDisplay as the production approach, which it isn't.

## Outcome

- **Technical question** ("can SCKit capture a BetterDisplay virtual
  display end-to-end?"): **A.** Yes, cleanly, ~600ms from app launch to
  first frame, no architectural surprises in the SCKit/IOSurface/Metal
  path.

- **Product question** ("can we bundle BetterDisplay for shippable
  out-of-the-box behavior?"): **fail.** The first-run gauntlet has too
  many steps that the host app can't automate. Need a different
  technical foundation for the shippable version (forward path 1 or 2).

## Decision out of POC 4G

**Next direction: forward path 2 (own DriverKit virtual display).** Path 1
(SCContentSharingPicker) is too narrow. Path 3 (redesign) is deferred —
not now, but a real option if/when this transitions from personal tool
to shippable product. Reasoning recorded so the rationale isn't lost:

- **Hardware ergonomic ceiling is not a blocker for the user's use case.**
  The user reframed the Air 2 Pro's pixel density limit as: the glasses
  are a small viewport into a much larger workspace — "like an 8K monitor
  seen through a hole in a piece of paper". You navigate the large
  workspace via head rotation; per-pixel density inside the visible cone
  matters, total display size doesn't. POC 4E's resize knob is the
  "how big does the monitor subtend in my FoV" control. This reframe
  means virtual displays can/should be much LARGER than the glasses'
  physical pixel area, not equal to or smaller than it.
- **Latency floor (50–150 ms) is acceptable for productivity, not
  gaming.** The product target is productivity (reading, coding,
  monitoring), not interactive gaming.
- **Not trying to beat Vision Pro on quality.** Even with our own
  engineering investment, Apple's hardware + foveation budget exceeds
  what we can match. We're not competing on quality; we're providing
  a different price/portability point for the same productivity use case.
- **Still in POC phase, not product phase.** The user explicitly noted:
  "we are still not building the app, we are just doing proofs of
  concept". Learnings from path 2 carry forward even if a later product
  redesign moves toward path 3.

### Revised plan: skip DriverKit, use private `CGVirtualDisplayDescriptor` API

Initial framing called for a DriverKit-based virtual display driver
(`.dext`, system extension, Apple-granted entitlement). On reflection,
that's the wrong tool for this project's scope:

- Apple gates the `com.apple.developer.driverkit` entitlement and is
  selective about granting it. A small/personal project without a
  hardware integration story has a real chance of being denied.
- Even granted, the application cycle is weeks to months — slows the
  whole roadmap.
- DriverKit drivers come with significant engineering scope (the
  driver itself, configuration glue, app↔driver IPC) and ongoing
  per-macOS-version maintenance.
- **For this project's scale (personal tool + small developer group),
  the private CoreGraphics API path is structurally better.**

`CGVirtualDisplayDescriptor` is a private (undocumented but stable
across many macOS versions) CoreGraphics API that creates virtual
displays at the userspace level. No DriverKit, no system extension,
no entitlement. Apple uses it internally for Sidecar. Third-party
indie tools use it from app code — most relevantly **BetterDummy**
(https://github.com/waydabber/BetterDummy), GPL-3.0, by the same
developer as BetterDisplay. BetterDummy predates BetterDisplay and
is the "just create virtual displays" subset of what BetterDisplay
later wrapped in a full UI + system extension.

Trade-offs vs the DriverKit plan we just discarded:

| | DriverKit | Private API (this plan) |
|---|---|---|
| Apple entitlement | Required, may be denied | Not required |
| System extension dialog | Yes, one-time | None |
| Engineering scope | Weeks | Days |
| macOS update risk | Stable public surface | Private API, may break |
| App Store distributable | Yes | No |
| Performance / capability | Native | Native (same internal path) |

The "private API may break" risk is mitigated by: (a) the API has been
stable across many macOS versions per BetterDummy's track record;
(b) if a future macOS does break it, we fall back to bundling
BetterDummy, which still works at app level (the prior session's
BetterDisplay-bundling lessons mostly transfer to BetterDummy, except
BetterDummy has no system extension or first-run UI gauntlet — much
simpler).

For a future "ship to strangers / App Store" version, migration to
DriverKit becomes correct. Not yet.

### Next POC sequencing

1. **POC 4H — Glasses-exclusive display ownership.** Unchanged from
   the prior plan. Use `CGDisplayCapture` (or the modern equivalent —
   the relevant API has been shifting in Sonoma/Sequoia/Tahoe; first
   task is `DocumentationSearch` for current best practice) to take
   ownership of the Air 2 Pro display. Validate:
   - Display disappears from System Settings → Displays' arrangement
   - Cursor can no longer enter it
   - Our Metal renderer still draws to it
   - POC 4F's auto-attach state machine can be ripped out (replaced
     by "find glasses CGDisplayID → capture → render")
   - What entitlements / permissions are required

2. **POC 4I — Virtual displays via private `CGVirtualDisplayDescriptor`.**
   - Reference BetterDummy's GPL-3.0 source on GitHub for the API call
     pattern.
   - Implement the calls directly in XrealPOC2 Swift code. No bundled
     `.app`, no DriverKit, no system extension.
   - Default resolution should be LARGE per the "viewport into a
     larger workspace" reframe — e.g., 5120×1440 ultrawide, or larger.
     Not 1080p / 1440p / 4K. The glasses are a viewport, not a monitor;
     the virtual display should be sized for navigation by head
     rotation, not fitting-onto-the-AR-quad.
   - Re-prove the SCKit capture path against our own virtual display
     (already proven in POC 4G against BetterDisplay's; just confirm
     with our own).
   - Drop the BetterDisplay bundling work from POC 4G — it's dead
     once this POC lands.

3. **POC 4J (or similar) — Full integration + first-run UX.** Combine
   exclusive glasses ownership + our virtual display(s). Add the
   pre-glasses permissions bootstrap (asking for Screen Recording etc.
   before the glasses are connected, per the user's POC 4G feedback).
   End-to-end target: "install, click Allow once, plug glasses, see
   virtual workspace in AR."

Recommended sequencing: 4H alone, then 4I alone, then 4J. Don't
combine. Each one answers a discrete question.
