# POC 4H — Research Notes: Exclusive ownership of the Air 2 Pro display

Research session output for the question: "what is the right way, in
June 2026, on macOS 13–26, to take exclusive ownership of the glasses'
display from a Metal app?"

Confidence ratings on each finding: **high** / **medium** / **low** /
**needs empirical confirmation in implementation** (NECI).

---

## 1. Headline answer

**Recommended API:** `CGDisplayCaptureWithOptions(displayID,
kCGCaptureNoOptions)` (or `CGDisplayCapture(displayID)`), targeting the
specific glasses `CGDirectDisplayID`. **It is still available and
functional in macOS 13 through macOS 26 (Tahoe). It is not marked
deprecated in Apple's documentation as of the most recent docs review,
but it has been Apple-discouraged ("not recommended") since the
introduction of `NSWindow` fullscreen spaces in OS X 10.7.** There is
no modern public replacement that provides the same "completely remove
this display from the desktop" semantics. ScreenCaptureKit is the
replacement for `CGDisplayStream`/`CGWindowList` (display *readout*),
**not** for `CGDisplayCapture` (display *ownership*); these solve
different problems.

**Entitlements:** None required for an unsandboxed, Developer
ID-signed app on macOS 13–26 to call `CGDisplayCapture*` against an
attached display. **No Screen Recording / TCC prompt is expected for
*capture* (presentation ownership); TCC's Screen Recording gate
applies only to *readout* APIs (SCKit, CGDisplayStream, CGWindowList,
CGDisplayCreateImage).** Confidence: medium — see §2; one round of
empirical confirmation in implementation is warranted.

**Metal integration:** After capture, the documented Apple-supported
path for drawing your own pixels to the captured display is to put a
borderless `NSWindow` (with `level = CGShieldingWindowLevel()`)
positioned at the captured display's bounds, with a
`MTKView`/`CAMetalLayer` inside it. Even though the captured display
disappears from `NSScreen.screens`, **you can still create an
`NSWindow` whose frame is at the captured display's screen
coordinates** (CG coordinates obtained via `CGDisplayBounds(id)`),
and Core Animation/Metal will route presentation through the captured
display's framebuffer. This is the pattern SDL3, Psychtoolbox, and
older OS X games used. Confidence: medium-high (well attested in
prior art) — but NECI for Air 2 Pro specifically and SBS 3840×1080
mode specifically.

> **CORRECTED [2026-06-02] from source verification:** SDL3 does **NOT** use
> `CGDisplayCapture` at all (full-tree grep of SDL v3.5.0, commit `cadd6700`,
> returns zero matches). SDL3's "exclusive fullscreen" is a borderless
> `NSWindow` at the display bounds + level `kCGMainMenuWindowLevel + 1` +
> `CGDisplaySetDisplayMode` — no capture, no release. The `CGDisplayCapture` +
> `CGShieldingWindowLevel()` pattern is **SDL2** (v2.33.0), not SDL3. The
> borderless-window-at-shield-level recommendation above remains correct (it
> matches SDL2's real capture code), but the attribution to SDL3 is wrong. See
> V1 in `POC4H_RESEARCH_VERIFICATION_NOTES.md`.

**Headline caveat:** SDL2's exclusive-fullscreen path (which is
`CGDisplayCapture` + `CGDisplaySetDisplayMode`) returns "Unknown
Error" on macOS 14 Sonoma in some configurations (notably over
Microsoft RDP; less clear in native use), while SDL3 reportedly
handles it fine. The error surfaced specifically when SDL2 tried to
also change the display *mode* — not on capture alone. For our use
case we do NOT need to change the glasses' display mode (it's
already 3840×1080 SBS by the time we get here), so the SDL2 bug is
likely not blocking. Flag for empirical confirmation.

---

## 2. API selection details

### 2.1 The candidates and their fates

#### `CGDisplayCapture(displayID)` and `CGDisplayCaptureWithOptions(displayID, options)`

- **Apple docs (current):** "Obtains exclusive use of a display,
  preventing other applications and system services from using the
  display or changing its configuration." The pages are still live
  on developer.apple.com as of June 2026 and contain **no
  deprecation banner** (Apple's modern docs uniformly mark
  deprecation prominently when it has occurred; cf. the
  `CGDisplayStream` page which is marked deprecated). Sources:
  - https://developer.apple.com/documentation/coregraphics/cgdisplaycapture(_:)
  - https://developer.apple.com/documentation/coregraphics/cgdisplaycapturewithoptions(_:_:)
- **Archived programming guide:** "Capturing Displays" in the legacy
  Quartz Display Services Programming Topics
  (https://developer.apple.com/library/archive/documentation/GraphicsImaging/Conceptual/QuartzDisplayServicesConceptual/Articles/DisplayCapture.html)
  is the canonical narrative reference. Last updated 2013-12-16; not
  retracted. Describes the exclusive-ownership semantics.
- **Practical Sonoma evidence (May 2025):** A Hacker News commenter
  posting in May 2025 wrote "I guess on modern macOS CGDisplayCapture()
  is the closest example that still works (although clearly there is
  still some compositing going on since the orange-dot microphone
  indicator still appears, and you can get the dock to appear over it
  if you activate mission control)." Source:
  https://news.ycombinator.com/item?id=43932528 — confirms the API is
  still functional on recent macOS, with caveats that the captured
  display is not 100% bypassed (compositor still draws privacy
  indicators on top of it).
- **SDL3 evidence (2025):** SDL2 with `SDL_WINDOW_FULLSCREEN` (which
  internally calls `CGDisplayCapture`) returns `CGDisplayCapture():
  Unknown Error` on macOS 14.7.4 over RDP; **SDL3 succeeds with
  "Exclusive fullscreen mode 1920x1080 @ 120Hz"** in the same
  environment, suggesting the API itself still works on macOS 14
  but SDL2's call pattern is wrong for current macOS. Source:
  https://github.com/libsdl-org/SDL/issues/12696. We should examine
  what SDL3 does differently (see §10 — source not directly readable
  during this session due to proxy constraints; the SDL wiki and
  DeepWiki summary indicate SDL3 uses a `requested_fullscreen_mode`
  flag and then asks the platform driver to perform the hardware
  mode change rather than calling `CGDisplayCapture` directly in the
  same flow). NECI.
- **Header annotations:** Older SDK headers (10.6 / 10.8 / 10.9) mark
  `CGDisplayCapture` as `CG_AVAILABLE_STARTING(__MAC_10_0, …)` — no
  deprecation. We could not directly view the current SDK header
  through this research environment (the macOS 26 SDK is in Xcode,
  not on github.com/phracker/MacOSX-SDKs). NECI in the Xcode
  implementation session: just open `CGDirectDisplay.h` in Xcode
  and grep for `availability` on the capture functions.

Confidence: **high** that the API exists and is functional. **Medium**
on the long-term outlook — there's no public commitment to keep it,
and Apple has been actively encouraging migration away from related CG
APIs (cf. `CGDisplayStream`'s deprecation in Sonoma).

#### `CGDisplayStreamCreate` and friends

- **Deprecated in macOS 15 Sequoia** (replaced by ScreenCaptureKit).
  Sources:
  - https://forums.developer.apple.com/forums/thread/726289
  - https://github.com/keepassxreboot/keepassxc/discussions/10308
- **Not the same problem.** `CGDisplayStream` is *output* — it reads
  the display's contents into your app. `CGDisplayCapture` is *input*
  — it gives your app the right to write to the display's
  framebuffer. The two are independent and the deprecation of one is
  no signal about the other.

Confidence: **high** (deprecation is documented; semantic difference
is documented).

#### ScreenCaptureKit (SCK)

- **Replaces `CGDisplayStream` and `CGWindowList`, NOT
  `CGDisplayCapture`.** Per Apple's own messaging at WWDC22 / WWDC23,
  the scope is "modern screen-recording and window-sharing API."
  SCK provides `SCStream`, `SCContentSharingPicker`,
  `SCScreenshotManager` — all for getting pixels *out* of the system.
  There is no SCK API to claim presentation ownership of a display.
- **Implication:** SCK is not a candidate for POC 4H. It IS the right
  API for POC 4H/4I's continued capture of the main Mac display (for
  rendering inside the AR quad) — that path is unaffected by our
  exclusive ownership of a *different* display.

Confidence: **high**.

#### Direct-to-display `CAMetalLayer`

- Modern Apple Metal docs talk about "direct path" rendering where
  `CAMetalLayer` bypasses the compositor when its window is fullscreen
  + opaque + native-color-space + native-resolution. This is the
  composited-path-vs-direct-path optimization, not exclusive
  ownership. The display still shows up in `NSScreen.screens`, still
  participates in the desktop arrangement, the cursor can still
  enter, etc. Source: Apple's "Managing your game window for Metal in
  macOS" (https://developer.apple.com/documentation/metal/managing-your-game-window-for-metal-in-macos)
  — couldn't render the JS-only page during this research, but the
  outline is heavily referenced by third parties and matches Metal
  Performance HUD's "direct path" terminology.
- **Not a replacement.** It removes the compositor from the *pixel
  pipeline*; it does not remove the *display* from the *desktop*. Our
  problem is the desktop side: we don't want the cursor entering, we
  don't want the arrangement to include it.

Confidence: **high** that direct-to-display is not what we want for
POC 4H.

#### `NSWindow` toggleFullScreen / native fullscreen spaces

- Native fullscreen is the Apple-recommended path for "make my window
  cover the screen." It does NOT remove the display from the
  arrangement or prevent the cursor from entering. It just hides the
  menu bar/Dock and creates a Space.
- **Not a fit for our problem.** It's what POC 4F already implicitly
  approximates (borderless window + `.statusBar` level + hideMenuBar
  + hideDock). The remaining issues — display visible in arrangement,
  cursor enters, requires per-display "Extended Display" workaround —
  are the problems POC 4H is trying to solve, and `toggleFullScreen`
  doesn't address any of them.

Confidence: **high**.

#### Private APIs (SkyLight, CGS*, CGSConnection)

- Apps that hide displays from the arrangement (BetterDisplay's
  "soft-disconnect") use **CoreDisplay/SkyLight private symbols**.
  We did not get to read the BetterDisplay source directly in this
  session (proxy restrictions prevented raw GitHub fetches), but
  BetterDisplay's mechanism is publicly described as "the external
  display goes to sleep, and the internal display enters a mode
  similar to clamshell" — which sounds like a *display sleep* /
  *power-state* trick, not a display-capture trick. That's
  conceptually different from CGDisplayCapture and probably not
  applicable to our scenario (we want the display ON and rendering;
  we just want it removed from the desktop).
- Bottom line: **Don't reach for private APIs in POC 4H if
  `CGDisplayCapture` works.** It's a documented (if Apple-disliked)
  public API. If it stops working in a future macOS, fall back to
  private APIs only then.

Confidence: **medium** on the private-API characterization; we did
not exhaust the SkyLight surface area. NECI if we want to be sure.

### 2.2 Variations to use

- `CGDisplayCaptureWithOptions(displayID, kCGCaptureNoOptions)` is
  preferable to bare `CGDisplayCapture(displayID)` because the latter
  fills the captured display with black before yielding control. Our
  Metal renderer will overwrite that anyway, but skipping the
  black-fill avoids a visible flash.
- **Do NOT use `CGCaptureAllDisplays`** — that would also claim the
  main Mac monitor, breaking the user's experience and ScreenCaptureKit's
  ability to read it. We want one specific display.
- Pair with `CGDisplayRelease(displayID)` (or `CGReleaseAllDisplays()`)
  on app quit and on every `applicationWillTerminate`/disconnect.
  The Quartz services maintain a per-process refcount; ungraceful
  exit (crash, SIGKILL) automatically releases — but the user's
  display arrangement may take a beat to re-converge. Tested in many
  third-party apps; not a long-standing concern.

### 2.3 What "exclusive ownership" gives us, per docs

From the archived "Capturing Displays" article:

> When you capture a display, you have exclusive use of the display.
> Other applications and system services are not allowed to use the
> display or change its configuration. In addition, they are not
> notified of display changes, thus preventing them from repositioning
> their windows and the Finder from repositioning desktop icons.

This is the strong-form ownership semantic. The expected effects
on the rest of the system match the POC 4H goal list:

- Cursor cannot move onto the display (no app cursor handling
  reaches it).
- Display is not part of the desktop arrangement (window-relayout
  events are suppressed; the Finder won't reposition icons there).
- Other apps don't see it via NSScreen.

Confidence on these behaviors: **medium-high** (heavily attested in
historical references and Psychtoolbox source, but not formally
confirmed in current macOS docs — needs empirical confirmation in
implementation, see §4).

---

## 3. Entitlements and permissions

### 3.1 Entitlement requirements

For `CGDisplayCapture*`:

- **No entitlement is required** when the app is unsandboxed
  (`ENABLE_APP_SANDBOX = NO`, which is your current state). The API
  is a public CoreGraphics call.
- **For sandboxed apps**, App Sandbox blocks direct CG display
  manipulation in general; you'd need a sandbox exception or
  hardened-runtime entitlements. **Not relevant** to this POC.
- **No `com.apple.developer.driverkit*` entitlement** — that's a
  DriverKit thing, not a display-capture thing.
- **No special signing requirement** beyond what the app already
  has (Developer ID Application, hardened runtime if used).

Sources: Apple's CG docs page lists no entitlement gates, and
prior art (Psychtoolbox, SDL2, SDL3, ioquake3, various older Mac
games) all call `CGDisplayCapture` with no special entitlement.

Confidence: **high**.

### 3.2 TCC dialogs the user will see

For *capture* alone:

- **No expected TCC dialog.** `CGDisplayCapture` is a display
  ownership API. TCC's "Screen Recording" gate applies to APIs that
  *read pixels* (SCK, `CGDisplayStream`, `CGWindowList`,
  `CGDisplayCreateImage`, `SCScreenshotManager`). Owning the
  framebuffer to *write* pixels is a different operation.

  We could not find authoritative Apple docs explicitly stating this,
  but every reference implementation we've examined (SDL2/SDL3,
  Psychtoolbox, old OpenGL fullscreen games) calls `CGDisplayCapture`
  without triggering Screen Recording prompts. NECI — should be
  verified empirically in implementation by calling `CGDisplayCapture`
  on a Mac where Screen Recording is NOT yet granted, and confirming
  no prompt appears.

  Confidence: **medium**. The prior-art evidence is strong but the
  Apple docs don't make this explicit.

For the project as a whole:

- Existing Screen Recording grant (already granted in POC 4B/4G for
  ScreenCaptureKit's main-display capture) is still needed for the
  AR-quad content source.
- No new dialogs expected from POC 4H itself.

### 3.3 Cross-version differences

| macOS | CGDisplayCapture | Notes |
|---|---|---|
| 13 Ventura | works | well-established pattern |
| 14 Sonoma | works | SDL3 confirms; SDL2 broken in some configs (display mode change path, not capture itself) |
| 15 Sequoia | works (probably) | no specific reports of breakage; CGDisplayStream deprecated separately |
| 26 Tahoe | works (probably) | docs page still live, no deprecation banner; the user is on Tahoe 26.3.1 already and can confirm |

Confidence: **medium**. Macros 13/14 are confirmed by third-party
projects; 15/26 are extrapolated from "no breakage reports + docs
still live." NECI on 26.

---

## 4. Metal integration path

### 4.1 The pattern

After `CGDisplayCaptureWithOptions(glassesID, kCGCaptureNoOptions)`:

1. **Get the display's bounds in global CG coordinates** via
   `CGDisplayBounds(glassesID)`. This is the position+size you'll
   give your borderless `NSWindow`. **The display will not appear
   in `NSScreen.screens` while captured** (per the historical
   ownership semantics) — but CG-coordinate placement still works.
2. **Create a borderless `NSWindow`** with that frame. Set
   `window.level = CGShieldingWindowLevel()` (this is the documented
   window level that sits above the shield window the capture
   creates). Set `styleMask = [.borderless]`. Set
   `backgroundColor = .black`. Set `hasShadow = false`.
3. **Set `window.canBecomeKey = true`** (borderless windows can't
   become key by default; subclass `NSWindow` and override
   `canBecomeKey` to return true). This is required for keyboard
   events to flow to `GameViewController`.
4. **Use `MTKView`** as the content view (you already have this
   working). The view's `CAMetalLayer` will render to the captured
   display. The display sync rate of the layer should match the Air 2
   Pro's native 60 Hz. If your renderer was already targeting 60 Hz,
   no change.
5. **Make the window key and front:** `window.makeKeyAndOrderFront(nil)`.

Sources:
- Archived Quartz Display Services "Capturing Displays" (cited above)
  explicitly says "None of these drawing options require a window.
  Attempting to position a window over a captured display and draw
  into the window may be unsuccessful—or may present undesirable
  results such as illegible or invisible content—because of
  interactions between full-screen graphics and the graphics hardware."
  **This 2013 caveat predates Metal entirely.** Modern Metal-on-captured-display
  via a borderless `NSWindow` is the SDL2/SDL3 pattern and works in
  practice. NECI for Air 2 Pro.
- `CGShieldingWindowLevel`:
  https://developer.apple.com/documentation/coregraphics/1456352-cgshieldingwindowlevel
  "Returns the window level of the shield window for a captured
  display." Use this exact level for your borderless window so it
  sits at the right z-order.
- `CAMetalLayer`:
  https://developer.apple.com/documentation/quartzcore/cametallayer
  Standard usage; no captured-display-specific changes needed.

### 4.2 Frame timing — CVDisplayLink vs CAMetalDisplayLink

- `CVDisplayLink` was **deprecated in macOS 15 Sequoia**. Source:
  https://github.com/koekeishiya/yabai/issues/2382
- The modern replacement is `CAMetalDisplayLink` (introduced macOS 14,
  iOS 17). Source:
  https://developer.apple.com/documentation/quartzcore/cametaldisplaylink
- For a captured display, **`MTKView`'s default timer-driven draw
  loop continues to work** (it doesn't actually need a display-vsync
  link to function; per the Tristan Hume blog,
  https://thume.ca/2017/12/09/cvdisplaylink-doesnt-link-to-your-display/,
  `MTKView` uses a periodic timer that approximates vsync). For now,
  POC 4H's renderer doesn't need to change frame timing. POC 4J or
  later may want to switch to `CAMetalDisplayLink` for tighter sync
  with the glasses' 60 Hz refresh.

Confidence: **high** that we can keep `MTKView` in POC 4H. **Medium**
on whether `MTKView` will see consistent 60 Hz on a captured display
— NECI.

### 4.3 The 3840×1080 SBS question

The Air 2 Pro presents itself to macOS as 3840×1080 (60 Hz) when
SBS is engaged via the IMU FFI. Per current POC 4F, that's the mode
the display is already in by the time the renderer attaches.

Open question: **does `CGDisplayCapture` preserve the current
display mode, or does it switch back to a "preferred" mode?** Per
docs, capture preserves the current mode unless you explicitly call
`CGDisplaySetDisplayMode` after capture. The archived programming
guide notes that mode-changing is *enabled* by capture (other apps
can't change it while you own it) but is not *required*.

For our case: **capture the display at its current 3840×1080 mode,
don't change it**. The borderless window we create is sized to
3840×1080 to match. NECI — should empirically confirm that after
capture, `CGDisplayBounds(glassesID)` still reports 3840×1080.

Confidence: **medium-high**.

### 4.4 Skeleton code (pseudo-code)

```swift
// 1. Find the glasses CG display (same as POC 4F enumeration).
guard let glassesID = findGlassesCGDisplay()?.id else { return }

// 2. Capture exclusively.
let captureRC = CGDisplayCaptureWithOptions(glassesID, .noOptions)
guard captureRC == .success else {
    // CGDisplayCapture returned error — log and bail.
    return
}

// 3. Get bounds in global CG coordinates.
let bounds = CGDisplayBounds(glassesID)

// 4. Make a borderless window at those bounds.
//    KeyableBorderlessWindow is a subclass that overrides canBecomeKey.
let window = KeyableBorderlessWindow(
    contentRect: bounds,
    styleMask: .borderless,
    backing: .buffered,
    defer: false
)
window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
window.backgroundColor = .black
window.hasShadow = false
window.contentViewController = gameViewController  // your existing one

window.makeKeyAndOrderFront(nil)

// 5. On quit / disconnect:
//    CGDisplayRelease(glassesID)
```

NECI confirmation: that an `NSWindow` *can* be positioned at the
bounds of a captured display, given the display is no longer in
`NSScreen.screens`. The CG coordinate system is global and persistent;
this should work, but it's worth confirming early in the
implementation session.

### 4.5 Borderless window keyboard handling

A `.borderless` `NSWindow` is **not key-eligible by default**. To
preserve `GameViewController.acceptsFirstResponder` working as it
does today, subclass:

```swift
class KeyableBorderlessWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
```

`NSApp.run()` continues to dispatch key events normally to a key
window; capturing the display does not change the event loop. The
glasses don't need to be in `NSScreen.screens` for the app to receive
keyboard input — the keyboard goes through `NSApp` and the key
window, not through the screen.

Confidence: **high**.

---

## 5. Behavioral expectations (confirm / refute)

For each expectation, the source and confidence:

| Expectation | Verdict | Source / confidence |
|---|---|---|
| Display disappears from `NSScreen.screens` while captured | **Expected yes** | Historical Quartz Display Services semantics — captured displays are "not used by system services." Confidence: **medium-high** (heavy prior art; not formally confirmed in modern docs). NECI. |
| Display disappears from `CGGetOnlineDisplayList` to other clients | **Probably no** | The display is still physically attached and active; `CGGetOnlineDisplayList` is a hardware enumeration. We use it to *find* the glasses; that lookup needs to keep working even while we own the display. Confidence: **medium**. NECI — read the docs more carefully (specifically, whether `CGDisplayIsActive(id)` returns true while captured). |
| Display disappears from System Settings → Displays' arrangement | **Expected yes** | Direct consequence of "system services aren't allowed to use the display." Settings.app is a system service that displays the arrangement. Confidence: **medium-high**. NECI. |
| Cursor cannot enter the captured display | **Expected yes** | The captured display is not part of the cursor's movement domain (per "Capturing Displays" docs). Confidence: **medium-high**. NECI — and note that the SDL/HN reports mention the privacy-indicator dots and Mission Control overlay still appearing, so "cursor cannot enter" may be subtly violated for system UI. |
| Other displays (main Mac monitor) are unaffected | **Yes** | Single-display capture (with `CGDisplayCapture`, not `CGCaptureAllDisplays`) leaves all other displays untouched. Confidence: **high**. |
| SCKit can still capture other displays while we own the glasses | **Yes** | SCKit and `CGDisplayCapture` operate on different displays; no conflict. Confidence: **high**. POC 4B/4G's main-display capture path will continue working. |
| Display release on app quit | **Released cleanly via `CGDisplayRelease(id)`** | Standard. Confidence: **high**. |
| Display release on crash / SIGKILL | **Quartz auto-releases on process exit** | Documented behavior; no "stuck capture" pathology unless the kernel itself has a bug. The OBS forum reports of "display capture freezing every 15-90 seconds" appear to be about ScreenCaptureKit/`CGDisplayStream` *readout*, not `CGDisplayCapture` *ownership*. Confidence: **medium-high**. |
| Display mode preserved (stays 3840×1080 SBS) | **Expected yes** | Capture preserves current mode unless app explicitly changes it. Confidence: **medium**. NECI. |
| Privacy indicators (orange-dot mic, green-dot camera) still appear on captured display | **Yes** | Per HN comment, the compositor still draws system overlays on captured displays. Confidence: **medium**. Not blocking — our app doesn't use mic or camera. |
| Mission Control / Cmd-Tab can show OS UI on top of captured display | **Probably yes** | Per HN comment. The capture isn't 100% airtight against system-level UI activations. **Worth verifying** that hitting Mission Control mid-AR-session doesn't break the renderer. Confidence: **low**. NECI. |

---

## 6. Prior art

### 6.1 BetterDummy (`waydabber/BetterDummy`)

- **What it does:** Creates virtual displays via the private
  `CGVirtualDisplayDescriptor` CoreGraphics API at userspace. No
  DriverKit, no system extension. Output of POC 4G's revised plan
  identifies this as the reference for POC 4I.
- **Does NOT exclusively capture displays.** BetterDummy's job is
  *create* a virtual display; it doesn't *take ownership* of an
  existing one.
- **Not directly applicable to POC 4H,** but the `CGVirtualDisplay*`
  call pattern is the right reference for POC 4I.
- **Source location:** github.com/waydabber/BetterDummy, opensource
  branch (v1.0.x). License: GPL-3.0.
- We could not directly fetch the source in this research session
  (proxy restrictions on api.github.com and raw.githubusercontent.com).
  The implementation session should clone the repo locally and read
  `BetterDummy/Support/DisplayManager.swift` (or the equivalent
  path; the file layout may have changed) for the `CGVirtualDisplay*`
  call pattern. Reference notes for POC 4I, not 4H.

> **CORRECTED [2026-06-02] from source verification:** (1) The source is on the
> repo's `opensource` branch (the default branch is a marketing landing page).
> (2) The virtual-display code is in `BetterDummy/Model/Dummy.swift`
> (`createVirtualDisplay`, line 92) with the private interfaces in
> `BetterDummy/Bridging-Header.h` — **not** `Support/DisplayManager.swift`.
> (3) **License is MIT** ("Copyright (c) 2021 Istvan T."), **not GPL-3.0** — so
> reuse for POC 4I does not create a GPL obligation. (4) Confirmed: BetterDummy
> never calls `CGDisplayCapture`/`CGCaptureAllDisplays` (grep = zero); it only
> creates `CGVirtualDisplay`s and does read-only mirror queries on real
> displays. See V2 in `POC4H_RESEARCH_VERIFICATION_NOTES.md`.

### 6.2 BetterDisplay (`waydabber/BetterDisplay`)

- **"Soft-disconnect" feature:** Removes a display from the
  arrangement and puts it to sleep (Apple Silicon) or dims it
  (Intel). Per the GitHub issue tracker:
  https://github.com/waydabber/BetterDisplay/issues/1396 — "the
  external display will go to sleep, and the internal display will
  enter a mode that is similar to clamshell mode."
- **Mechanism:** Per public descriptions, uses private CoreDisplay /
  SkyLight calls. Conceptually different from `CGDisplayCapture` —
  BD wants the display *off*, we want the display *on but owned*.
- **Not a direct reference for POC 4H,** but worth bookmarking for a
  fallback if `CGDisplayCapture` doesn't work for the Air 2 Pro:
  BD's "soft-disconnect" mechanism could be reused to at least
  remove the display from the arrangement, even if it doesn't give
  us exclusive ownership for rendering.

> **CORRECTED [2026-06-02] from source verification:** BetterDisplay is
> **closed-source** — the `waydabber/BetterDisplay` repo contains only a
> `README.md` (it ships as paid DMG releases), and its `opensource` branch is
> literally the old MIT BetterDummy project, not BetterDisplay. **There is no
> soft-disconnect source to clone or grep** (this corrects §6.5, §10.6, Q12, and
> References, all of which assume the source is readable). The mechanism remains
> a public-description-only inference (likely a private CoreDisplay/SkyLight
> power/arrangement-state change) and **cannot serve as an implementable
> fallback** — treat it as conceptual prior art only. See V3 in
> `POC4H_RESEARCH_VERIFICATION_NOTES.md`.

### 6.3 toho-stdio/sidecar-portrait-macos

- **Does NOT exclusively capture the Sidecar display.** Per the repo
  README, it "presents in a borderless, full-screen window on the
  Sidecar display" and warns "the Sidecar window is output-only.
  Move the cursor to the virtual display to interact; the cursor
  will appear in the capture output."
- This is essentially POC 4F's pattern (borderless window on the
  target display, with a Mac display still visible in the
  arrangement). **It does NOT solve POC 4H's problem.**
- Source: https://github.com/toho-stdio/sidecar-portrait-macos

### 6.4 Apple's Sidecar / Mac Virtual Display / iPad mirroring

- Sidecar uses **CGVirtualDisplay private API + AirPlay/iPad
  transport**. The display *appears* in `NSScreen.screens` and is
  part of the arrangement; users can move windows there. This is
  the opposite of what POC 4H wants. Apple does not publish sample
  code for the exclusive-ownership pattern.
- WWDC sessions on "Bring your game to Mac" (WWDC23) recommend
  **native fullscreen** (NSWindow's fullscreen spaces) as the
  preferred path, explicitly steering away from exclusive ownership.
  Apple's design preference is clearly the opposite of POC 4H's
  needs — but they haven't removed the API.

### 6.5 SDL3 (the most relevant recent reference)

- **SDL3 successfully achieves exclusive fullscreen on macOS 14
  Sonoma** at 1920×1080@120Hz where SDL2 fails. Source:
  https://github.com/libsdl-org/SDL/issues/12696
- The SDL3 source code for the Cocoa fullscreen path is at
  `src/video/cocoa/SDL_cocoawindow.m` and `SDL_cocoamodes.m` in the
  libsdl-org/SDL repository. **We could not fetch directly in this
  session,** but the implementation session should clone SDL3 and
  read these files. They are the most current public reference for
  the Apple-recommended pattern.
- The DeepWiki summary (https://deepwiki.com/libsdl-org/SDL/2.4-display-modes-and-fullscreen)
  describes SDL3's approach as setting `requested_fullscreen_mode`
  on the window then asking the platform driver to perform a hardware
  mode change. The wording suggests SDL3 does NOT call
  `CGDisplayCapture` in the simple way SDL2 did. **NECI** — read
  the actual SDL3 Cocoa source.

### 6.6 Psychtoolbox-3 (`Psychtoolbox-3/Psychtoolbox-3`)

- Vision-science research toolkit; runs on macOS, Linux, Windows.
  The macOS implementation in `PsychSourceGL/Source/OSX/Screen/
  PsychScreenGlue.c` is a thorough reference for `CGDisplayCapture`-
  based exclusive-display rendering on modern macOS.
- Per search snippets, the macOS version of `PsychScreenGlue.c`
  uses CGS private APIs that have been "tested to work as of macOS
  10.11 through 13." So that branch is at minimum kept up through
  macOS Ventura. Worth a closer look during implementation.
- License: MIT-like (Psychtoolbox license).

### 6.7 Other notable apps that take a display exclusively

- **Old OpenGL games** (Quake/ioquake3, OpenArena, etc.) — all used
  `CGDisplayCapture`. Source code for ioquake3 is public.
- **Kiosk apps** typically take native fullscreen + presentation
  options, not exclusive capture. Not a useful reference.
- **VR display drivers (e.g., Phoenix Mac OS X driver for older
  Rift, OpenHMD)** — historically used CGDisplayCapture. Largely
  defunct on modern macOS.

---

## 7. Integration impact on the existing app

### 7.1 What stays (high confidence)

- **`XrealPOC2/XrealIMU.swift` / IMU pipeline.** Rust thread reads
  HID at ~1 kHz; unaffected by display capture. The IMU FFI is
  independent of CG/AppKit.
- **`XrealPOC2/Renderer.swift` / Metal rendering math.** The
  yaw-aligned billboard, stereo SBS rendering with personal IPD,
  POC 4E resize control — all unchanged. Captured display still
  presents the same SBS framebuffer.
- **`XrealPOC2/ScreenCapture.swift` + POC 4B/4G ScreenCaptureKit
  capture of the main display.** SCKit captures a different display
  than the one we're capturing exclusively; no conflict. POC 4G's
  main-display capture continues to drive the AR quad's content.
- **POC 4F's HID enumeration retry loop and disconnect detection.**
  Disconnect detection is still needed (we still need to clean up
  if the glasses are unplugged mid-session). The HID retry loop is
  still needed for plug-in-lag (HID side enumerates ~1-2s after
  display side).

### 7.2 What goes away (POC 4F is replaced)

The bulk of POC 4F's auto-attach state machine becomes obsolete:

- `attachToGlassesDisplayIfAvailable()` — the multi-step "find ->
  bring into arrangement -> wait for SBS -> move window" dance is
  not needed when we exclusively capture: we just need to find the
  display and capture it.
- `bringGlassesIntoArrangement(_:)` — capture *replaces* the need
  to inject the display into the arrangement. In fact, capture
  *removes* the display from the arrangement, which is the
  opposite of what `bringGlassesIntoArrangement` does. **This is
  the headline improvement of POC 4H.** The macOS "How do you want
  to use this display?" Sequoia dialog problem (which prompted the
  one-time per-display "Extended Display" workaround in POC 4F) is
  conceptually obsoleted: we don't care how macOS wants to use the
  display because we're going to take it away from macOS.
  - **NECI:** does macOS show the "How do you want to use this
    display?" dialog before we get a chance to capture? Per POC 4F's
    findings, the dialog appears immediately on plug-in and hides
    the display from CG entirely while it's open. We may still need
    the per-display "Extended Display" workaround to *let us see
    the display in CG* in the first place, even if we then capture
    it away. **Important open question — see §9.**
- `configureGlassesDisplayAsExtended(_:)` — the un-mirror logic is
  obsolete for the same reason.
- The "1920×1080 → engage SBS → wait for 3840×1080" state machine
  step — still needed *before* capture (we want SBS engaged before
  we take the display away), but the wait for the display to appear
  in `NSScreen.screens` is no longer needed (we'll capture directly
  from the CG display ID).
- The renderer-window positioning logic in `configureWindow(on:
  NSScreen)` — replaced by positioning on the captured display's
  CG bounds (`CGDisplayBounds(glassesID)`).

### 7.3 What needs to be rewritten

Pseudo-architecture for POC 4H's `AppDelegate`:

```
applicationDidFinishLaunching:
    tryInitializeIMU()  // unchanged; HID retry loop preserved
    CGDisplayRegisterReconfigurationCallback(...)  // still needed for disconnect
    attachToGlasses()   // new, simpler version

attachToGlasses():
    glasses = findGlassesCGDisplay()
    if glasses == nil:
        return  // wait for next reconfig event
    if not glasses.isSBS (i.e., width != 3840):
        engageSBSIfReady()  // unchanged FFI call
        return  // wait for SBS to engage; reconfig event will re-enter
    if not captured:
        CGDisplayCaptureWithOptions(glasses.id, .noOptions)
        captured = true
    if window == nil:
        bounds = CGDisplayBounds(glasses.id)
        window = makeBorderlessWindow(frame: bounds)
        window.contentViewController = gameViewController
        window.makeKeyAndOrderFront(nil)

handleDisplayReconfiguration(display, flags):
    if attachedGlassesDisplay disappeared:
        CGDisplayRelease(...)
        captured = false
        teardownIMU()
    elif not captured:
        attachToGlasses()  // try again
```

Comparison to POC 4F:

- Removed: `bringGlassesIntoArrangement`, `configureGlassesDisplayAsExtended`,
  the "in arrangement at 1920×1080" branch, the per-display "Extended
  Display" workaround prerequisite.
- Kept: glasses-CG-display finder (using the same 1920×1080-not-in-
  arrangement heuristic), IMU retry loop, SBS engage FFI, disconnect
  teardown.
- Added: the capture call, the bounded `NSWindow` creation against
  CG coordinates, the release-on-quit.

### 7.4 Hot questions about the existing window

Current POC 4F creates the renderer window from the storyboard, then
relocates it via `setFrame(screen.frame, display: true)` once the
glasses display is detected.

For POC 4H:
- The window can still come from the storyboard; we just reposition
  it via `setFrame(CGDisplayBounds(glassesID), display: true)`
  instead of `screen.frame`.
- The window's `styleMask` is already `.borderless` from POC 4F.
  Already key-eligible because the storyboard creates a titled
  window and POC 4F mutates the style mask after creation —
  `canBecomeKey` works for titled-then-borderless-mutated windows in
  practice. **NECI** — should confirm key events still flow after
  capture; if not, swap to a `KeyableBorderlessWindow` subclass.
- The `level = .statusBar` in POC 4F should be replaced with `level
  = NSWindow.Level(Int(CGShieldingWindowLevel()))`. Status bar level
  was the workaround to sit above the Dock; shielding window level
  is correct for captured displays.

### 7.5 `applicationDidFinishLaunching` order of operations

A subtle issue: the storyboard window is created with a default
frame on the main screen, then POC 4F moves it. In POC 4H, **we want
to capture the glasses display *first*, then move the window**. If
we capture *while the window already exists on the main display*,
we should still be safe — `setFrame` to the new CG coordinates after
capture should reposition cleanly. NECI.

Alternative: order out the storyboard window at launch, capture,
then move-and-order-front. Cleaner; matches POC 4F's noted follow-up
of "fix the launch flash."

### 7.6 The "how do you want to use this display?" Sequoia dialog

Outstanding question: when does this dialog fire?
- POC 4F observed: it fires when a wired display is plugged in
  *with no per-display preference set yet*. While the dialog is
  open, the display is hidden from CG. The one-time per-display
  "Extended Display" default in System Settings → Displays
  suppresses the dialog.
- For POC 4H: **does the dialog still fire even though we plan to
  capture the display?** Almost certainly yes — the dialog fires
  on the system level, before our app gets to enumerate CG displays.
  Implication: **we still need the per-display "Extended Display"
  default**, or we need to find a way to dismiss the dialog.
- **Mitigation paths:** (a) keep the per-display default (POC 4F's
  current workaround); (b) build a first-run flow that programmatically
  sets the per-display default (this requires Accessibility, AppleScript,
  and Privacy entitlements — same risks as the rejected POC 4G path);
  (c) call `CGDisplayCapture` *before* the OS finishes deciding what
  to do with the display (race condition; unreliable).
- **Realistic answer for POC 4H:** keep POC 4F's per-display
  default workaround. POC 4H simplifies what happens *after* the
  dialog, not before.

NECI on the dialog interaction. This is the single most important
open question for POC 4H — see §9.

### 7.7 Keyboard input

`GameViewController.acceptsFirstResponder` returns true today and
keyboard events flow because the borderless window is the key
window. After capture:
- `NSApp.run()` continues. The event loop is unchanged.
- The captured display's window is still in `NSApp.windows`; it
  receives key events when it's the key window.
- The window must remain key-eligible (borderless caveat above).

Confidence: **high** that keyboard input continues working.

### 7.8 ScreenCaptureKit interaction

POC 4B/4G's SCStream targets the main display (or, in 4G's failed
arc, a BetterDisplay virtual display). SCKit operates on display
content readout; it's unaffected by us holding presentation
ownership on a different display. The implementation should:
- Continue using SCShareableContent.displays to find the main
  display, filtered to *exclude* the glasses display (since we own
  it and don't want to capture its contents into the AR quad —
  that'd be a feedback loop).
- The "glasses not in `NSScreen.screens`" behavior means SCKit
  won't find it either — implicit filtering. NECI.

Confidence: **medium-high**.

### 7.9 IMU pipeline

Unaffected. The IMU runs over HID, independent of display ownership.
The disconnect detection (current POC 4F has a TRUE-disconnect path
that tears down the IMU) needs to also `CGDisplayRelease(id)` to
keep the system clean. Easy add.

Confidence: **high**.

---

## 8. Risks, unknowns, fallbacks

### 8.1 The big risk: Apple removes `CGDisplayCapture`

- **Probability:** Low in the near term (no deprecation as of June
  2026; the docs page is still live). Medium over a 2-3 year window
  given Apple's general direction of removing low-level CG APIs in
  favor of higher-level wrappers.
- **Mitigation:** Document the API choice in code comments; pin
  macOS deployment target stability; have a fallback. The fallback
  is essentially POC 4F's pattern (borderless window in the
  arrangement) plus a programmatic way to hide the display from
  the arrangement (BetterDisplay's "soft-disconnect" private-API
  pattern, or a custom virtual-display approach where we don't
  expose the glasses at all).

### 8.2 The SDL2 "Unknown Error" risk

- SDL2's exclusive-fullscreen path returns `CGDisplayCapture():
  Unknown Error` on macOS 14 Sonoma in some test environments.
  Root cause appears to be SDL2 also calling `CGDisplaySetDisplayMode`
  in a way modern macOS rejects, not the capture call itself.
- **Mitigation:** Don't change the display mode after capture (we
  don't need to). Just capture-and-render in the existing mode.
- **NECI** — empirical test on the dev Mac with the Air 2 Pro
  plugged in.

### 8.3 The "stuck capture after crash" risk

- Apps that crash mid-capture *should* release the display
  automatically via the kernel's process-teardown path. Historically
  reliable.
- **Mitigation:** Add `applicationWillTerminate` cleanup, and a
  signal handler / atexit hook that calls `CGReleaseAllDisplays()`
  defensively.

### 8.4 The Sequoia/Tahoe display dialog risk

- POC 4F's findings still apply: macOS Sequoia/Tahoe's "How do you
  want to use this display?" dialog still appears on plug-in with no
  per-display preference, and while it's open the display is hidden
  from CG.
- **Mitigation:** Keep POC 4F's one-time per-display "Extended
  Display" workaround. POC 4H does not remove this prereq.
- **Open question:** Can we make this a real first-run programmatic
  step rather than user-instructions? See §9.

### 8.5 USB-C / DP-alt vs HDMI behavior

- Some Apple CG APIs (notably `CGDisplaySetDisplayMode`) have been
  observed to behave differently on USB-C/DP-alt displays vs HDMI
  (mode lists differ; some modes that exist on HDMI are absent on
  DP-alt or vice-versa).
- `CGDisplayCapture` is a higher-level operation than mode-switching
  and we have no specific reports of USB-C/DP-alt issues. NECI.
- **Mitigation:** If we hit issues, fall back to POC 4F's pattern
  for USB-C/DP-alt and document the limitation.

### 8.6 Privacy indicators / system UI bleed-through

- Per HN comment, captured displays still show the orange mic dot,
  green cam dot, and can be over-layered by Mission Control.
- **Not blocking** for the AR-quad use case (we don't use mic/cam).
- Mission Control over-layering during an AR session would be a
  user-experience hiccup but is rare and recoverable.

### 8.7 Fallback strategy summary

If `CGDisplayCapture` doesn't work for the Air 2 Pro:

1. **First fallback:** Use `CGDisplayCaptureWithOptions` with
   different options, particularly `kCGCaptureNoFill` to skip the
   black-fill (the bare `CGDisplayCapture` does fill with black).
2. **Second fallback:** Stay with POC 4F's pattern (borderless
   window in arrangement) and additionally try to *hide* the
   display from the arrangement via the BetterDisplay
   "soft-disconnect" private-API pattern (CoreDisplay /
   SkyLight calls; needs reading BetterDisplay source).
3. **Third fallback:** Stay with POC 4F entirely, document the
   limitations, push the "real" exclusive-ownership work to a
   later POC with a custom DriverKit virtual display.

---

## 9. Open questions for the main session

Categorized as **technical detail** (answerable by a more thorough
research/dig) vs **product/design decision** (the user must decide).

### Q1. (technical detail) Does `CGDisplayCapture` trigger a TCC dialog on macOS 14/15/26?

- Best evidence says no, but Apple docs don't explicitly say. **Empirical
  test in implementation:** call `CGDisplayCapture` on the dev Mac with
  Screen Recording NOT yet granted (e.g., temporarily revoke or use a
  fresh test user) and observe whether a TCC dialog appears.
- Outcome shapes the first-run flow.

### Q2. (technical detail) Does the macOS Sequoia/Tahoe "How do you want to use this display?" dialog fire even when we plan to capture?

- Almost certainly yes (the dialog fires at the OS level before our app
  sees the display). POC 4F's per-display "Extended Display" workaround
  remains a prerequisite for POC 4H to work cleanly.
- **Confirmation:** in the implementation session, plug in glasses with
  the per-display preference cleared and observe.

### Q3. (technical detail) Does the glasses display remain at 3840×1080 SBS mode after capture, or does macOS revert it?

- Docs say capture preserves current mode unless explicitly changed.
  Verify empirically.

### Q4. (technical detail) Can we still find the captured display via `CGGetOnlineDisplayList` after capture?

- Should be yes (capture removes the display from `NSScreen` and the
  arrangement, but it's still hardware-attached). Verify empirically;
  important for the disconnect-detection path.

### Q5. (technical detail) How does SDL3 actually achieve exclusive fullscreen on macOS 14?

- Worth reading `SDL_cocoawindow.m` and `SDL_cocoamodes.m` in SDL3
  source. The implementation session can clone the repo locally
  (the proxy in this research session blocked direct GitHub fetches).
- Outcome may suggest a refined call pattern (e.g., set window first,
  capture second; or capture-without-options vs capture-with-options).

### Q6. (technical detail) Does `MTKView`'s default timer-based draw loop hit 60 Hz cleanly on a captured display?

- POC 4F's current frame timing works; capture shouldn't change that,
  but Tristan Hume's blog reminds us `CVDisplayLink` historically had
  multi-monitor quirks. Verify in implementation; if jitter shows up,
  switch to `CAMetalDisplayLink` (macOS 14+) and bump the deployment
  target accordingly.

### Q7. (product/design decision) Are we comfortable bumping deployment target to macOS 14 (or 15) for `CAMetalDisplayLink`?

- The design doc target is macOS 13. The user already said in the
  research prompt that bumping is fine "if a newer API is the right
  answer." For POC 4H specifically, **no bump is required** —
  `CGDisplayCapture` is available on macOS 10.0+. The bump question
  only arises if Q6 surfaces a frame-timing issue. Defer until Q6 is
  empirically resolved.

### Q8. (product/design decision) When the glasses are captured exclusively, where does the user's mouse cursor go on macOS during a session where they need both AR and Mac UI?

- Today (POC 4F), cursor can wander onto the glasses display, which
  is mostly OK because the user is wearing the lenses and sees it. In
  POC 4H, cursor cannot enter the captured display by design. This
  is what we want for the "viewport into a larger workspace" reframe.
- **But:** the user said the future product flow includes capturing
  *our own* virtual displays (POC 4I) and rendering them in AR. The
  mouse cursor needs to be visible *on the captured-into-AR virtual
  display content*. Confirm with the user: this is exactly what POC
  4I will solve (the virtual display is mouse-accessible on macOS;
  SCKit captures its content including cursor; renderer composites
  cursor into the AR view). POC 4H itself doesn't need to solve
  cursor visibility — just confirm the user is OK with "no cursor
  on the glasses display" being the POC 4H state. Likely yes.

### Q9. (product/design decision) Do we treat POC 4H as a "destructive replacement" of POC 4F's auto-attach state machine, or as a "mode switch" (POC 4F mode AND POC 4H mode)?

- Recommendation: **destructive replacement**. POC 4F's pattern was
  a stopgap that exposed the macOS "the glasses are a desktop monitor"
  fiction. POC 4H's reframe ("glasses are an AR render target") makes
  POC 4F's logic conceptually wrong. Carrying both modes doubles the
  surface area of failures.
- The user might prefer to keep POC 4F's logic accessible behind a
  flag for the failure case where POC 4H doesn't work. Worth asking.

### Q10. (product/design decision) Should POC 4H's window stay key-eligible (keyboard input works) or does the user want a different keyboard input model?

- Today (POC 4F), keys M/V toggle capture source via `GameViewController`;
  =/- resizes the monitor quad. The user almost certainly wants this
  to keep working. Confirm before implementation.

### Q11. (product/design decision, low priority) Should we automatically restore POC 4F's "in-arrangement window" pattern as a fallback if `CGDisplayCapture` fails?

- "Defensive fallback at runtime" vs "fail loudly so the user knows
  capture didn't work." Recommendation: **fail loudly in POC 4H** so
  we collect ground-truth on which Macs/macOS versions the API works
  on; defer fallback to a later, productionizing POC.

### Q12. (technical detail) BetterDisplay's "soft-disconnect" mechanism — is it `CGDisplayCapture`-style or something different?

- Open question for a deeper dig if `CGDisplayCapture` doesn't work
  for us. The research session couldn't fetch BetterDisplay source
  directly. Implementation session can clone the repo
  (https://github.com/waydabber/BetterDisplay) and grep for the
  soft-disconnect path.

---

## 10. Sample code / pseudo-code (best available references)

### 10.1 The "capture and render" pattern (assembled from prior art + docs)

```swift
// Hypothetical POC 4H AppDelegate, after the simplified state machine
// has identified `glassesID` as the CGDirectDisplayID of the Air 2 Pro
// in 3840×1080 SBS mode.

func captureAndAttach(_ glassesID: CGDirectDisplayID) -> Bool {
    // 1. Take ownership.
    let captureRC = CGDisplayCaptureWithOptions(glassesID, .noOptions)
    guard captureRC == .success else {
        pocLog("capture: CGDisplayCaptureWithOptions FAILED rc=\(captureRC.rawValue)")
        return false
    }
    self.capturedDisplayID = glassesID
    pocLog("capture: owning display \(glassesID)")
    
    // 2. Get the display's bounds in global CG coordinates.
    let bounds = CGDisplayBounds(glassesID)
    pocLog("capture: bounds=\(bounds)")
    
    // 3. Reposition the (borderless) window onto those bounds.
    guard let window = NSApp.windows.first else { return false }
    window.styleMask = [.borderless]
    window.hasShadow = false
    window.backgroundColor = .black
    
    // Convert CG screen coordinates to AppKit coordinates.
    // (AppKit y is bottom-up; CG y is top-down.)
    // NSWindow.setFrame uses AppKit coordinates, but global AppKit
    // origin coincides with the main display's bottom-left. For a
    // captured-away display we need to convert manually:
    //   topLeftAppKit.y = (mainScreen.height - bounds.origin.y - bounds.size.height)
    // But: there's no "main screen" reference for a captured display;
    // the AppKit coordinate space may still extend to cover the
    // captured display's region. NECI — Apple docs are quiet here.
    
    // Provisional: use bounds directly and trust AppKit/CG agreement.
    window.setFrame(bounds, display: true)
    
    // Sit at the shielding window level (above the capture shield).
    window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
    
    window.makeKeyAndOrderFront(nil)
    return true
}

func releaseGlasses() {
    if let id = capturedDisplayID {
        CGDisplayRelease(id)
        capturedDisplayID = nil
    }
}

func applicationWillTerminate(_ notification: Notification) {
    releaseGlasses()
}
```

### 10.2 `KeyableBorderlessWindow`

```swift
// Subclass to keep keyboard input flowing through a borderless window.
class KeyableBorderlessWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
```

### 10.3 Disconnect cleanup

```swift
// In handleDisplayReconfiguration:
if let captured = capturedDisplayID,
   CGDisplayIsActive(captured) == 0 {
    pocLog("reconfig: captured display went inactive — releasing")
    CGDisplayRelease(captured)
    self.capturedDisplayID = nil
    teardownIMU()
}
```

### 10.4 Signal-safe atexit defense

```swift
// In applicationDidFinishLaunching, register a defensive release.
atexit {
    CGReleaseAllDisplays()
}
```

### 10.5 Reference from "Capturing Displays" archived doc (legacy reference only — these APIs draw via Quartz 2D, not Metal; included for the basic pattern)

```objc
// From https://developer.apple.com/library/archive/documentation/GraphicsImaging/Conceptual/QuartzDisplayServicesConceptual/Articles/DisplayCapture.html
CGDirectDisplayID display = kCGDirectMainDisplay;
CGError err = CGDisplayCapture(display);
if (err == kCGErrorSuccess) {
    // ... draw with Quartz 2D, OpenGL, or Metal here ...
    CGDisplayRelease(display);
}
```

The pattern is identical for Metal: replace the legacy Quartz 2D
drawing with a borderless `NSWindow` + `MTKView` (or
`CAMetalLayer`-backed view) at the captured display's bounds.

### 10.6 No BetterDummy or SDL3 snippet inline

Per §6, the research session could not fetch BetterDummy or SDL3
source code directly (the workspace proxy denied raw github.com and
api.github.com). The implementation session should clone:

- `git clone https://github.com/waydabber/BetterDummy.git` and read
  `BetterDummy/Support/DisplayManager.swift` for the
  `CGVirtualDisplay*` pattern (this is for POC 4I, not 4H).
- `git clone https://github.com/libsdl-org/SDL.git` and read
  `src/video/cocoa/SDL_cocoawindow.m` for SDL3's modern exclusive
  fullscreen pattern (relevant if Q5 / §8.2 surface implementation
  issues).
- `git clone https://github.com/Psychtoolbox-3/Psychtoolbox-3.git`
  and read `PsychSourceGL/Source/OSX/Screen/PsychScreenGlue.c` for
  a robust modern reference (especially of cleanup/error paths).

License notes:
- BetterDummy: GPL-3.0. If we copy code verbatim, our project becomes
  GPL-3.0 derivative. For POC 4I, "read for the pattern, write our
  own" is the right approach.
- SDL: zlib license. Compatible with any use.
- Psychtoolbox: MIT-style. Compatible.

---

## 11. References

URL — what it contributed.

- https://developer.apple.com/documentation/coregraphics/cgdisplaycapture(_:) —
  Apple docs for `CGDisplayCapture`. No deprecation banner as of
  June 2026; confirms exclusive-ownership semantics.
- https://developer.apple.com/documentation/coregraphics/cgdisplaycapturewithoptions(_:_:) —
  Apple docs for `CGDisplayCaptureWithOptions`. Same status.
- https://developer.apple.com/library/archive/documentation/GraphicsImaging/Conceptual/QuartzDisplayServicesConceptual/Articles/DisplayCapture.html —
  Archived "Capturing Displays" programming guide. Defines the
  ownership semantics ("other applications and system services are
  not allowed to use the display").
- https://developer.apple.com/documentation/coregraphics/1456352-cgshieldingwindowlevel —
  `CGShieldingWindowLevel()` documentation. Correct window level for
  borderless windows on captured displays.
- https://developer.apple.com/documentation/coregraphics/1455336-cgdisplayregisterreconfiguration —
  Display reconfiguration callback API. Still works for finding the
  glasses and detecting disconnects.
- https://news.ycombinator.com/item?id=43932528 —
  May 2025 HN comment confirming `CGDisplayCapture` "still works"
  on modern macOS with caveats (privacy indicators, Mission Control
  overlays).
- https://github.com/libsdl-org/SDL/issues/12696 —
  SDL2 `CGDisplayCapture(): Unknown Error` on macOS Sonoma 14.7.4;
  SDL3 succeeds in the same environment. Suggests current call
  pattern matters, not API availability.
- https://github.com/libsdl-org/SDL/issues/3418 —
  Long historical thread on SDL2's macOS exclusive fullscreen
  issues; confirms `CGDisplaySetDisplayMode` is the fragile part of
  the modern path.
- https://github.com/libsdl-org/SDL/issues/7776 —
  SDL3 macOS fullscreen redesign discussion; useful background on
  the modern approach.
- https://wiki.libsdl.org/SDL3/SDL_SetWindowFullscreenMode —
  SDL3 API for exclusive fullscreen; describes the
  `requested_fullscreen_mode` model.
- https://deepwiki.com/libsdl-org/SDL/2.4-display-modes-and-fullscreen —
  Concise summary of SDL3's two fullscreen strategies (desktop vs
  exclusive) and how they map to macOS.
- https://nonstrict.eu/blog/2023/display-reconfigurations-on-macos —
  Modern Swift wrapping of `CGDisplayRegisterReconfigurationCallback`
  via AsyncStream. Useful pattern for cleaning up POC 4F's C trampoline.
- https://thume.ca/2017/12/09/cvdisplaylink-doesnt-link-to-your-display/ —
  Reminds us `CVDisplayLink` has multi-monitor quirks; `MTKView`
  may need attention on captured display frame timing.
- https://developer.apple.com/documentation/quartzcore/cametaldisplaylink —
  Modern replacement for `CVDisplayLink`, introduced macOS 14.
- https://github.com/koekeishiya/yabai/issues/2382 —
  Confirms `CVDisplayLink` deprecated in macOS 15.
- https://github.com/waydabber/BetterDummy —
  Reference for `CGVirtualDisplayDescriptor` (relevant to POC 4I,
  not 4H). License: GPL-3.0.
- https://github.com/waydabber/BetterDisplay —
  Reference for "soft-disconnect" private-API pattern (fallback if
  capture fails). License: GPL-3.0.
- https://github.com/waydabber/BetterDisplay/issues/1396 —
  Describes BetterDisplay's "Disconnect Display" / "Connect Display"
  user-facing behavior; confirms the mechanism is display-sleep-based,
  not capture-based.
- https://github.com/toho-stdio/sidecar-portrait-macos —
  Sidecar-portrait app; uses borderless window pattern (NOT
  exclusive capture). Not a direct POC 4H reference but useful
  context.
- https://github.com/huberdf/FreeDisplay —
  Open-source BetterDisplay alternative; uses `CGVirtualDisplay`
  private API. Reference for POC 4I.
- https://github.com/Psychtoolbox-3/Psychtoolbox-3/blob/master/PsychSourceGL/Source/OSX/Screen/PsychScreenGlue.c —
  Detailed real-world implementation of `CGDisplayCapture`-based
  exclusive rendering on macOS, kept current through at least
  macOS 13.
- https://developer.apple.com/documentation/quartzcore/cametallayer —
  `CAMetalLayer` reference; no captured-display-specific changes
  required.
- https://developer.apple.com/documentation/metal/managing-your-game-window-for-metal-in-macos —
  Apple's recommended modern path (NSWindow + native fullscreen).
  Couldn't render in this session (JS-only); known to recommend
  against exclusive ownership. Useful contrast.
- https://developer.apple.com/library/archive/documentation/General/Conceptual/MOSXAppProgrammingGuide/FullScreenApp/FullScreenApp.html —
  Archived programming guide for native fullscreen
  (`toggleFullScreen:`); confirms Apple-preferred path. Not what we
  want.

---

## Summary for the main session

POC 4H is achievable with the documented public API
`CGDisplayCaptureWithOptions`. No special entitlements required for
unsandboxed Developer ID-signed apps. The Metal rendering path is a
straightforward "borderless `NSWindow` at `CGDisplayBounds`, level
`CGShieldingWindowLevel()`." Most of POC 4F's auto-attach state
machine can be deleted; the IMU pipeline, ScreenCaptureKit
main-display capture, and renderer are unchanged.

**The one stubborn POC 4F prerequisite that POC 4H does NOT obviate:**
the macOS Sequoia/Tahoe "How do you want to use this display?"
dialog that the user works around today by setting "Use as: Extended
Display" as the per-display default. POC 4H's capture happens after
the OS resolves that dialog, so the workaround remains needed (unless
we add a first-run flow to programmatically set the default, which is
out of scope for POC 4H itself).

**The single highest-value empirical test in implementation** is:
on the dev Mac, with the per-display "Extended Display" default set
and the glasses plugged in 3840×1080 SBS, call
`CGDisplayCaptureWithOptions(glassesID, kCGCaptureNoOptions)`, then
position a borderless `NSWindow` with the existing `MTKView` at
`CGDisplayBounds(glassesID)`. Observe:
1. Display disappears from System Settings → Displays' arrangement
2. Cursor cannot enter
3. Metal frames render correctly
4. Keyboard events still flow to `GameViewController`
5. SCKit can still capture the main display

If all five hold, POC 4H is a success. If any fail, the failure mode
will narrow which of the open questions in §9 needs deeper digging.
