# POC 4H — Source-Level Verification Notes

Companion to `POC4H_RESEARCH_NOTES.md`. Read the prior notes first; this
document verifies, refines, and corrects them using **direct source reads**
that the prior session could not perform (its HTTPS proxy blocked
`raw.githubusercontent.com` / `api.github.com`).

Verification date: **2026-06-02**. Environment: clean dev shell with
unrestricted `git clone` over HTTPS to github.com (confirmed: `git ls-remote`
and full clones of all target repos succeeded). Shell environment is **Linux**
(no local Xcode), which affects V5 — see that section for the workaround used.

Repos cloned and pinned commits are listed in §References.

---

## 1. Verification summary

The prior notes' **headline conclusion holds and is now backed by primary
source**: `CGDisplayCapture` / `CGDisplayCaptureWithOptions` is **not
deprecated** — verified verbatim in the **macOS 26.4 SDK** `CGDirectDisplay.h`
header (`API_AVAILABLE(macos(10.0))` / `(macos(10.3))`, no `API_DEPRECATED`),
and byte-for-byte identical to the macOS 15.5 SDK in the capture/release/shield
region. `CGShieldingWindowLevel()` — the window level the prior notes recommend
— is likewise current (`API_AVAILABLE(macos(10.0))`). So the API-availability
spine of the prior notes is **confirmed at the strongest possible evidence
level**.

However, the verification produced **three reversals** the implementation
session must absorb:

1. **SDL3 does NOT use `CGDisplayCapture` at all.** The prior notes (§1, §6.5,
   §10.6) treated SDL3 as a modern `CGDisplayCapture` reference and inferred it
   "does capture differently." Direct source read of SDL3 (v3.5.0, commit
   `cadd6700`, dated 2026-06-01) shows **zero** capture calls anywhere in the
   tree. SDL3's "exclusive fullscreen" is a borderless `NSWindow` at the
   display's bounds + window level `kCGMainMenuWindowLevel + 1` + a separate
   `CGDisplaySetDisplayMode`. **It is SDL2 (v2.33.0) that uses
   `CGDisplayCapture` + `CGShieldingWindowLevel()`.** This *strengthens* the
   prior notes' window-level recommendation (it matches SDL2's real behavior)
   but corrects the attribution and the "what SDL3 does differently" framing.

2. **BetterDisplay is closed-source; its soft-disconnect cannot be source-read
   by anyone.** The `waydabber/BetterDisplay` repo contains only a `README.md`
   (it ships as paid DMG releases). Its `opensource` branch is literally the
   old MIT-licensed BetterDummy source, not BetterDisplay. So the prior notes'
   plan (§6.2, §10.6, Q12, References) to "clone BetterDisplay and grep for
   soft-disconnect" is **impossible** — there is no source. The soft-disconnect
   mechanism remains an inference from public descriptions only.

3. **BetterDummy's readable source is MIT-licensed, not GPL-3.0.** The prior
   notes (§6.1, §10.6, References) repeatedly state GPL-3.0 and warn about
   GPL-derivative risk for POC 4I. The actual `LICENSE` on the `opensource`
   branch is **MIT, "Copyright (c) 2021 Istvan T."** This materially relaxes
   the POC 4I legal posture. (The real virtual-display file is
   `Model/Dummy.swift`, not the guessed `Support/DisplayManager.swift`.)

Everything else verified or refined cleanly. The Apple "Managing your game
window for Metal" page (V4) confirms §2.1's direct-to-display characterization.
V6 surfaced one **new, high-priority** item: a macOS 26 Tahoe OS-level
presentation-timing bug (reported by Psychtoolbox) that halves frame rates —
relevant to Q6 / §4.2.

I have applied inline `> **CORRECTED [2026-06-02]…**` blocks to the prior notes
for the three reversals above (they are factual errors the implementation
session shouldn't read uncorrected). All supporting detail lives here.

---

## 2. V1 — SDL3 exclusive-fullscreen path (with corrections)

**Sources (direct read):**
- SDL3 `libsdl-org/SDL` default branch, commit `cadd67007ca5` (v3.5.0,
  2026-06-01).
- SDL2 `libsdl-org/SDL` branch `SDL2`, v2.33.0 (for the comparison the prior
  notes' caveat actually hinges on).

### 2.1 Does SDL3 call `CGDisplayCapture` / `CGDisplayCaptureWithOptions`?

**No. Not anywhere.** A full-tree grep across `src/` and `include/`:

```
$ grep -rn "CGDisplayCapture\|CGCaptureAllDisplays\|CGShieldingWindowLevel" src/ include/
(no matches — "NONE IN SDL3")
```

This is a **refutation** of the prior notes' framing in §1 ("This is the
pattern SDL3, Psychtoolbox, and older OS X games used", referring to
`CGDisplayCapture` + borderless `NSWindow` at `CGShieldingWindowLevel()`) and
in §10.6 ("read `SDL_cocoawindow.m` for SDL3's modern exclusive fullscreen
pattern [using CGDisplayCapture]"). SDL3 abandoned display capture entirely.

### 2.2 What SDL3 actually does for exclusive fullscreen

The exclusive-fullscreen path is split between the cross-platform layer and the
Cocoa driver:

**Cross-platform mode switch** — `src/video/SDL_video.c`,
`SDL_UpdateFullscreenMode()` (line 1921). For an exclusive-fullscreen window it
sets `window->fullscreen_exclusive = true` (line 1960), sets
`display->fullscreen_active` (line 2026), and calls
`SDL_SetDisplayModeForDisplay(display, mode)` (line 2028), which dispatches to
the Cocoa driver's `SetDisplayMode`.

**Cocoa mode switch** — `src/video/cocoa/SDL_cocoamodes.m`,
`Cocoa_SetDisplayMode()` (line 677). It:
- acquires a fade reservation and fades to black (`CGDisplayFade`, lines
  688/701) to hide the resolution-switch flicker;
- calls `SetDisplayModeForDisplay()` → `CGDisplaySetDisplayMode(display,
  moderef, NULL)` (line 665);
- on failure returns the error string **`"CGDisplaySwitchToMode()"`** (line
  708) — note: **not** `"CGDisplayCapture()"`.

There is **no `CGDisplayCapture` call before or after the mode set.** The mode
object passed to `CGDisplaySetDisplayMode` is a plain `CGDisplayModeRef` taken
from `CGDisplayCopyAllDisplayModes` (it tries each candidate ref in
`SetDisplayModeForDisplay`, line ~657).

**Cocoa window placement** — `src/video/cocoa/SDL_cocoawindow.m`,
`Cocoa_SetWindowFullscreen()` (line 2986). On entering fullscreen it:
- computes the target display's bounds via `Cocoa_GetDisplayBounds` and sets
  the window frame origin/content size to them (≈ lines 3009–3065);
- sets `[nswindow setStyleMask:NSWindowStyleMaskBorderless]` (line 3026);
- disables the shadow (`nswindow.hasShadow = !fullscreen…`, line 3067);
- sets the window **level to `kCGMainMenuWindowLevel + 1`** (line 3081) when
  topmost is allowed — **not** `CGShieldingWindowLevel()`;
- `[nswindow makeKeyAndOrderFront:nil]` (line 3090).

Exclusive fullscreen explicitly is *not* given a macOS Space:
`setFullscreenSpace:` returns `NO` when `window->fullscreen_exclusive` is set
(`SDL_cocoawindow.m` lines 922–923).

### 2.3 Window level / style / cleanup

- **Window level:** `kCGMainMenuWindowLevel + 1` (SDL3). Style:
  `NSWindowStyleMaskBorderless`.
- **Cleanup:** Because SDL3 never captures, there is no
  `CGDisplayRelease` / `CGReleaseAllDisplays` in the tree. "Cleanup" is simply
  restoring the desktop display mode: `SDL_UpdateFullscreenMode(...,
  SDL_FULLSCREEN_OP_LEAVE, ...)` → `SDL_SetDisplayModeForDisplay(last_display,
  NULL)` (`SDL_video.c` line 1989), which re-applies the desktop mode in
  `Cocoa_SetDisplayMode`.

### 2.4 Does SDL3 avoid the SDL2 "Unknown Error" by avoiding a call, or by reordering?

**By avoiding the call entirely.** Direct read of the SDL2 branch
(`src/video/cocoa/SDL_cocoamodes.m`, `Cocoa_SetDisplayMode`, line 601) shows
SDL2's path:

```objc
} else {
    /* Put up the blanking window (a window above all other windows) */
    if (CGDisplayIsMain(displaydata->display)) {
        /* If we don't capture all displays, Cocoa tries to rearrange windows... *sigh* */
        result = CGCaptureAllDisplays();              // line 626
    } else {
        result = CGDisplayCapture(displaydata->display); // line 628
    }
    if (result != kCGErrorSuccess) {
        CG_SetError("CGDisplayCapture()", result);    // line 631  <-- the issue's error string
        goto ERR_NO_CAPTURE;
    }
    /* Do the physical switch */
    result = SetDisplayModeForDisplay(displaydata->display, data);  // CGDisplaySetDisplayMode
    ...
}
```

Three load-bearing facts fall out of this:

1. **The `"CGDisplayCapture(): Unknown Error"` in
   [SDL issue #12696](https://github.com/libsdl-org/SDL/issues/12696) came from
   the `CGDisplayCapture` call itself** (line 628 → 631), *not* from the
   subsequent mode switch. This **refines** the prior notes §1/§8.2 claim that
   "the error surfaced specifically when SDL2 tried to also change the display
   *mode* — not on capture alone." More precisely: capture is only *attempted*
   as part of a mode change, but the call that *failed* was `CGDisplayCapture`,
   not `CGDisplaySetDisplayMode`. For POC 4H this is the slightly *less*
   reassuring reading — it was capture that errored in that RDP environment.
   Mitigation unchanged (POC 4H calls capture directly and never changes the
   mode), but the risk that capture itself can fail in some configs is real and
   stays NECI.

2. **SDL2 only captures as a side-effect of a mode change.** If the requested
   mode equals the desktop mode, SDL2 takes the `data == desktop_mode` branch
   and does *not* capture (it only releases when restoring). So SDL2 is **not**
   a clean "capture without mode change" template either. POC 4H wants
   capture-without-mode-change, which matches neither SDL version exactly —
   the closest faithful reference is the archived Quartz "Capturing Displays"
   doc and Psychtoolbox (not re-read here; see Open Questions).

3. **The comment at SDL2 `SDL_cocoamodes.m:625` is the clearest statement of
   *why* POC 4H wants capture:** *"If we don't capture all displays, Cocoa
   tries to rearrange windows."* Capture's documented purpose — suppressing the
   window-server's rearrange-on-reconfigure behavior — is exactly POC 4H's
   goal of removing the glasses from the desktop arrangement.

### 2.5 Confirmation of the prior notes' window-level recommendation

The prior notes §4.1 / §4.4 / §10.1 recommend
`NSWindow.Level(Int(CGShieldingWindowLevel()))` for the borderless render
window. **SDL2 does exactly this** — `SDL_cocoawindow.m:2218` and `:2374`:
`[nswindow setLevel:CGShieldingWindowLevel()]` for fullscreen/topmost windows.
Since POC 4H follows the SDL2 *capture* model (not the SDL3 *no-capture* model),
**`CGShieldingWindowLevel()` is the correct pairing and the prior notes got it
right.** Do not switch to SDL3's `kCGMainMenuWindowLevel + 1` — that level
belongs to SDL3's non-capturing approach.

**V1 verdict:** prior headline (capture works) intact; SDL3 attribution
**refuted** (SDL3 never captures); SDL2 is the real capture reference and
**confirms** the `CGShieldingWindowLevel()` recommendation; the "Unknown Error"
provenance **refined** (it was the capture call). Confidence: **high**
(primary source, both SDL versions read).

---

## 3. V2 — BetterDummy `CGVirtualDisplay*` pattern (with one correction)

**Source (direct read):** `waydabber/BetterDummy`, branch `opensource`
(the default `landing` branch is just a marketing page — the source lives on
`opensource`, matching the prior notes' "v1.0.x" note). Real file:
`BetterDummy/Model/Dummy.swift` and `BetterDummy/Bridging-Header.h`.

> Correction to prior notes §6.1: the file is `Model/Dummy.swift`, **not**
> `Support/DisplayManager.swift` (that file exists but only does read-only
> mirror queries on real displays).

### 3.1 Private symbols used

Declared in `BetterDummy/Bridging-Header.h` (Objective-C interfaces for
otherwise-private CoreGraphics classes), used from `Model/Dummy.swift`:

- `CGVirtualDisplayDescriptor` (header line 59) — `init` (line 89).
- `CGVirtualDisplay` (header line 13) — `-initWithDescriptor:` (line 55),
  `-applySettings:` (line 53), readonly `displayID` (line 39).
- `CGVirtualDisplayMode` (header line 96) —
  `-initWithWidth:height:refreshRate:` (line 106).
- `CGVirtualDisplaySettings` (header line 110) — `modes`, `hiDPI` (lines
  116–119).
- Also declared (CoreDisplay/CGS private surface, for completeness): `extern
  CFDictionaryRef CoreDisplay_DisplayCreateInfoDictionary(CGDirectDisplayID)`
  (header line 11); and CGS mode helpers
  `CGSGetCurrentDisplayMode` / `CGSConfigureDisplayMode` /
  `CGSGetNumberOfDisplayModes` / `CGSGetDisplayModeDescriptionOfLength`
  (header lines 137–139), plus a `CGSDisplayMode` struct layout (lines
  125–135).

### 3.2 Minimal call sequence to create a virtual display

From `Dummy.createVirtualDisplay(...)`, `Model/Dummy.swift:92`:

```swift
let descriptor = CGVirtualDisplayDescriptor()            // line 94
descriptor.queue = DispatchQueue.global(qos: .userInteractive)
descriptor.name = name
descriptor.whitePoint = CGPoint(x: 0.950, y: 1.000)      // lines 98–101: color primaries
descriptor.redPrimary   = CGPoint(x: 0.454, y: 0.242)
descriptor.greenPrimary = CGPoint(x: 0.353, y: 0.674)
descriptor.bluePrimary  = CGPoint(x: 0.157, y: 0.084)
descriptor.maxPixelsWide = UInt32(...)                   // lines 102–103
descriptor.maxPixelsHigh = UInt32(...)
descriptor.sizeInMillimeters = CGSize(...)               // lines 105–106
descriptor.serialNum = serialNum
descriptor.productID = UInt32(...)                       // line 108
descriptor.vendorID  = UInt32(0xF0F0)                    // line 109

let display = CGVirtualDisplay(descriptor: descriptor)   // line 110
// build [CGVirtualDisplayMode(width:height:refreshRate:)]  lines 112–119
let settings = CGVirtualDisplaySettings()                // line 120
settings.hiDPI = hiDPI ? 1 : 0                            // line 122
settings.modes = modes as [Any]                          // line 123
display.applySettings(settings)                          // line 124  -> returns Bool
// display.displayID is the resulting CGDirectDisplayID   (used at Dummy.swift:61)
```

**For a 5120×1440 virtual display** (the question's example): set the
descriptor `maxPixelsWide/High` to at least 5120×1440 and add a
`CGVirtualDisplayMode(width: 5120, height: 1440, refreshRate: 60)` to
`settings.modes`. BetterDummy parameterizes this via aspect ratio ×
multiplier; a fixed implementation just hard-codes the target dimensions. Note
`hiDPI = 1` doubles the backing scale, so for a *native* 5120×1440 (not
HiDPI-scaled) set `hiDPI = 0`.

### 3.3 Does BetterDummy take exclusive ownership of any real display?

**No — confirmed by source.** Full-tree grep:

```
$ grep -rn "CGDisplayCapture\|CGCaptureAllDisplays" BetterDummy/
(no matches — "NONE FOUND")
```

BetterDummy only *creates* `CGVirtualDisplay` objects. Its only interaction
with *real* displays is read-only mirror introspection in
`Support/DisplayManager.swift:114–115`
(`CGDisplayIsInHWMirrorSet` / `CGDisplayIsInMirrorSet` /
`CGDisplayMirrorsDisplay`). This **confirms** the prior notes' guess (§6.1)
that BetterDummy never touches real-display ownership. "Disconnecting" a dummy
is just deallocating the `CGVirtualDisplay` (`Dummy.disconnect()` sets
`self.virtualDisplay = nil`, `Model/Dummy.swift:86`); a `sleepTempVirtualDisplay`
(`DummyManager.swift:18`) keeps a placeholder alive across sleep so the
arrangement doesn't collapse.

### 3.4 License — **CORRECTION**

`LICENSE` (root of `opensource` branch) is verbatim:

```
MIT License
Copyright (c) 2021 Istvan T.
```

This **refutes** the prior notes' repeated claim of GPL-3.0 (§6.1, §10.6
license notes, References). For POC 4I this is materially good news: the
readable BetterDummy source is **MIT**, so copying/adapting it does **not**
create a GPL obligation. Caveat: this applies to the v1.x `opensource` branch
only; later BetterDummy/BetterDisplay builds are closed-source and their terms
differ — but the code you can actually read and reuse is MIT.

**V2 verdict:** pattern, symbols, and "doesn't own real displays" all
**confirmed**; file path and **license corrected** (MIT, not GPL-3.0).
Confidence: **high** (primary source).

---

## 4. V3 — BetterDisplay "soft-disconnect" — **CANNOT be source-verified (reversal)**

**Finding: there is no BetterDisplay source to read.** The
`waydabber/BetterDisplay` repository's default branch contains a single file,
`README.md` (it advertises "BetterDisplay Pro" and links to DMG releases —
e.g. v4.3.4 "for macOS Tahoe 26"). Its only other branches are
`external`, `github-pages`, `landing`, and `opensource` — and the `opensource`
branch hashes are **identical** to BetterDummy's
(`opensource` = `0aa8394…` in both repos). Cloning
`BetterDisplay@opensource` yields the **BetterDummy** project
(`BetterDummy.xcodeproj`, `Model/Dummy.swift`, MIT `LICENSE`), not BetterDisplay.

So:

- The prior notes' instruction (§6.2, §10.6, Q12, References) to *"clone
  BetterDisplay and grep for soft-disconnect"* is **not actionable** — no
  implementation session will be able to do it either. This corrects an
  assumption that recurs throughout the prior notes.
- The soft-disconnect mechanism therefore **remains an inference from public
  descriptions only**, exactly as in the prior notes — verification could not
  upgrade its confidence, and the implementation session should not expect to.

**What can still be said (clearly marked as NOT source-verified):**

- Public/issue-tracker descriptions (prior notes' [issue
  #1396](https://github.com/waydabber/BetterDisplay/issues/1396)) characterize
  soft-disconnect as the external display going to sleep / the internal display
  entering a clamshell-like mode — i.e. a **power/arrangement-state change**,
  conceptually distinct from `CGDisplayCapture`. **Uncertainty: medium-low**
  on the exact API (no source; candidates remain private CoreDisplay /
  SkyLight(CGS) calls — unconfirmed).
- The MIT BetterDummy source provides one *adjacent* data point: removing a
  display from the arrangement *without* capture is achievable for **virtual**
  displays by tearing down the `CGVirtualDisplay`. That does not transfer to a
  **real** display like the Air 2 Pro. So BetterDummy is not a usable
  soft-disconnect fallback for a real display.

**Is soft-disconnect reusable as a POC 4H fallback?** Unknown and
un-source-verifiable. If `CGDisplayCapture` fails for the Air 2 Pro, the
realistic fallbacks are (a) POC 4F's in-arrangement window, or (b) a
DriverKit/virtual-display approach — *not* "copy BetterDisplay's
soft-disconnect," because that code is not available to copy.

> License note: BetterDisplay Pro is proprietary (paid). Even if its mechanism
> were discoverable via disassembly, it is not license-clean to reuse. Treat
> soft-disconnect as conceptual prior art only.

**V3 verdict:** prior notes' soft-disconnect description is **neither confirmed
nor refuted** — it is **unverifiable** because BetterDisplay is closed-source.
The actionable correction is that the repo cannot be source-read at all.
Confidence on the mechanism: unchanged (**low**, public-description-only).

---

## 5. V4 — Apple "Managing your game window for Metal in macOS"

**Source:** the page is JS-rendered (WebFetch returns only "This page requires
JavaScript"), and no Chrome browser is connected to this session, so the
rendered DOM was unavailable. **Workaround:** I fetched Apple's own
documentation JSON backing the page
(`…/tutorials/data/documentation/metal/managing-your-game-window-for-metal-in-macos.json`),
which is static and returned the full prose. Extracted verbatim text fields
below.

### 5.1 Apple's official recommendation for fullscreen Metal windows

- *"Lastly, set your window to full-screen mode by calling the
  [`toggleFullScreen:`]…"* and *"use [`toggleFullScreen:`] to switch to full
  screen so your app's full-screen mode works in a way consistent with other
  apps that use full-screen mode. This keeps control over the window in the
  user's hands, and AppKit takes responsibility for finding the optimal
  position and size for your window on the screen that you selected. **Avoid
  customizing any aspects of what [`toggleFullScreen` does].**"*

So Apple's explicit recommendation is **native AppKit fullscreen
(`NSWindow.toggleFullScreen:`)** — the same path the prior notes §2.1 ("NSWindow
toggleFullScreen / native fullscreen spaces") and §6.4/§6.5 describe Apple as
preferring.

### 5.2 "Direct-to-display" / compositor bypass

- *"By configuring your window correctly, your app can achieve optimal results
  by engaging **direct-to-display** for its Metal drawable."*
- *"When a Metal drawable is direct-to-display, **the hardware composites it
  directly to the display at a very low performance cost** with a high-quality
  upscaling or downscaling algorithm."*
- *"To enable direct-to-display, your app needs to run in **full-screen mode**,
  displaying an **opaque** [CAMetalLayer] layer and **RGB content**, and run on
  a **Mac with Apple silicon.** … you can enable the Metal HUD or use
  instruments to verify that your drawable goes direct-to-display."*
- *"Regardless, the macOS compositor efficiently sends the drawable directly to
  the display, even if the drawable size doesn't match the monitor size."*

### 5.3 Any explicit warning against `CGDisplayCapture`?

**No.** The page **never mentions `CGDisplayCapture`, "exclusive," or display
capture at all.** It references the lower-level CoreGraphics surface only
neutrally — *"a lower-level API that provides direct access to features in the
macOS window server for configuring and controlling display hardware"* (a
generic pointer to Quartz Display Services / `CGDirectDisplay`). It neither
endorses nor warns against capture; it simply routes developers to native
fullscreen + direct-to-display.

### 5.4 Code samples

The page's guidance is prose + API links (`toggleFullScreen:`, opaque
`CAMetalLayer`, full-screen mode) rather than a copy-pasteable capture snippet.
No exclusive-ownership sample is present.

### 5.5 Cross-reference to prior notes §2.1 (Direct-to-display CAMetalLayer)

**Confirmed and refined.** The prior notes characterized direct-to-display as a
"composited-path-vs-direct-path optimization, not exclusive ownership… the
display still shows up in `NSScreen.screens`." The page's own wording supports
this exactly: direct-to-display is a **hardware compositing/perf optimization**
gated on (full-screen + opaque layer + RGB + Apple silicon); it is about the
*pixel pipeline*, not removing the display from the desktop. **Refinement:** the
prior notes guessed the page "is known to recommend against exclusive
ownership" — that's slightly too strong. The page does **not** argue against
capture; it just doesn't discuss it and positively recommends
`toggleFullScreen:`. The distinction matters: Apple's stance here is "prefer
native fullscreen," not "do not use capture."

**V4 verdict:** §2.1's direct-to-display analysis **confirmed**; the "warns
against exclusive ownership" gloss **refined** to "doesn't mention capture;
recommends native fullscreen." Confidence: **high** (Apple's own doc JSON).

---

## 6. V5 — `CGDirectDisplay.h` SDK header annotations

**Environment note:** the shell here is Linux, so there is no local Xcode/SDK
to read (the prior notes anticipated this). **Workaround:** I read the header
from a faithful public SDK-headers mirror (`alexey-lysiuk/macos-sdk`), which
ships complete Apple SDK headers including **`MacOSX26.4.sdk`** (newer than the
user's macOS 26.3.1) and `MacOSX15.5.sdk`. This is third-party-hosted but is a
verbatim copy of Apple's headers; the implementation session should still
spot-confirm against the user's installed Xcode, but the content below is the
real Apple annotation set.

### 6.1 Verbatim annotations (macOS 26.4 SDK)

From `MacOSX26.4.sdk/System/Library/Frameworks/CoreGraphics.framework/Versions/A/Headers/CGDirectDisplay.h`:

```objc
typedef CF_OPTIONS(uint32_t, CGCaptureOptions) {
    kCGCaptureNoOptions = 0,                                // line 321
    kCGCaptureNoFill __CG_DEPRECATED_ENUMERATOR = (1 << 0)  // line 322  <-- DEPRECATED
};

CG_EXTERN boolean_t CGDisplayIsCaptured(CGDirectDisplayID display)
    API_DEPRECATED("No longer supported", macos(10.0,10.9));   // deprecated since 10.9

CG_EXTERN CGError CGDisplayCapture(CGDirectDisplayID display)
    API_AVAILABLE(macos(10.0));                                // lines 332–333  NO deprecation

CG_EXTERN CGError CGDisplayCaptureWithOptions(CGDirectDisplayID display,
    CGCaptureOptions options)
    API_AVAILABLE(macos(10.3));                                // lines 338–340  NO deprecation

CG_EXTERN CGError CGDisplayRelease(CGDirectDisplayID display)
    API_AVAILABLE(macos(10.0));                                // lines 344–345

CG_EXTERN CGError CGCaptureAllDisplays(void)
    API_AVAILABLE(macos(10.0));                                // lines 351–352

CG_EXTERN CGError CGCaptureAllDisplaysWithOptions(CGCaptureOptions options)
    API_AVAILABLE(macos(10.3));                                // line 358

CG_EXTERN CGError CGReleaseAllDisplays(void)
    API_AVAILABLE(macos(10.0));                                // line 365

CG_EXTERN CGWindowLevel CGShieldingWindowLevel(void)
    API_AVAILABLE(macos(10.0));                                // line 377  current

CG_EXTERN CGImageRef __nullable CGDisplayCreateImage(CGDirectDisplayID displayID)
    SCREEN_CAPTURE_OBSOLETE(10.6,14.4,15.0);                   // readout: OBSOLETE @ 15.0
```

### 6.2 Findings

- **`CGDisplayCapture` — `API_AVAILABLE(macos(10.0))`, no `API_DEPRECATED`.**
  **`CGDisplayCaptureWithOptions` — `API_AVAILABLE(macos(10.3))`, no
  deprecation.** This is the direct primary-source confirmation the prior
  session lacked (its §2.1 "Header annotations" bullet was NECI). **The headline
  is verified: capture is not deprecated, even in the macOS 26.4 SDK.**
- **No change from 15.5 → 26.4.** A `diff` of the capture/release/shield region
  between the macOS 15.5 and 26.4 SDK headers reports **no difference**. Tahoe
  did not touch these declarations.
- **`CGShieldingWindowLevel()` is current** (`macos(10.0)`, no deprecation) —
  confirms the prior notes' recommended window level is a supported API.
- **`CGDisplayCreateImage` is `SCREEN_CAPTURE_OBSOLETE(10.6,14.4,15.0)`** —
  confirms the prior notes' core thesis that the *readout* APIs are
  obsolete/deprecated while the *ownership* API is not. The two are annotated
  completely differently in the same header.

### 6.3 Corrections surfaced by the header

1. **`kCGCaptureNoFill` is deprecated** (`__CG_DEPRECATED_ENUMERATOR`, line
   322). The prior notes §8.7 "First fallback" suggests *"use
   `CGDisplayCaptureWithOptions` with… `kCGCaptureNoFill` to skip the
   black-fill."* That option is now deprecated; **`kCGCaptureNoOptions` (= 0) is
   the only non-deprecated option.** Practically, the prior notes' main
   recommendation already uses `kCGCaptureNoOptions` / `.noOptions` (§2.2,
   §4.4, §10.1), which is correct and current; only the §8.7 fallback bullet is
   stale. (The black-fill flash, if it matters, is overwritten by the first
   Metal frame anyway.)
2. **`CGDisplayIsCaptured` is deprecated since 10.9** ("No longer supported").
   Do not use it to detect capture state. The prior notes' disconnect path
   (§10.3) correctly uses `CGDisplayIsActive(...)` instead — no change needed,
   but worth flagging so nobody reaches for `CGDisplayIsCaptured`.

**V5 verdict:** headline **confirmed at SDK-header level** (best evidence,
macOS 26.4); two minor stale options/queries flagged. Confidence: **high**
(verbatim Apple header via faithful mirror; recommend a 30-second confirm
against the user's own Xcode in implementation).

---

## 7. V6 — Anything postdating the prior research

**One new, high-priority finding; otherwise consistent with the prior notes.**

### 7.1 NEW — macOS 26 Tahoe presentation-timing / frame-rate bug (Psychtoolbox)

Psychtoolbox is **actively advising against upgrading Apple Silicon Macs to
macOS 26 Tahoe**, citing *"severe Tahoe operating system performance bugs,
caused by Apple,"* that affect *"any software that tries to achieve robust,
reliable, trustworthy and accurate visual stimulus presentation timing and
timestamping,"* and that *"cut framerates in half."* Reported for **macOS
26.0–26.2; status of 26.3+ stated as unknown** (the user is on 26.3.1).
Source: psychtoolbox.org news/requirements pages (2026).

**Why this matters for POC 4H/4J:** this is an **OS-level timing bug
independent of `CGDisplayCapture`** that directly bears on prior notes §4.2 and
**Q6** ("does `MTKView`'s draw loop hit 60 Hz cleanly?"). If POC 4H sees frame
pacing problems on the Air 2 Pro, the first hypothesis should be *Tahoe's
timing bug*, not the capture path. This does **not** change the headline
(capture still works), but it **raises the priority** of empirically measuring
frame timing on the user's exact 26.3.1 build, and means a deployment-target
bump to `CAMetalDisplayLink` (Q7) may not help if the underlying bug is in the
compositor's pacing. **Loudly flagged.**

### 7.2 No `CGDisplayCapture` deprecation in any macOS 26 material

Searches of macOS 26 / 26.5 / 26.6-beta release notes and WWDC 2026 material
surfaced **no deprecation, removal, or behavioral change to
`CGDisplayCapture` / Quartz Display Services.** The Quartz Display Services doc
page is still live. The recurring search-engine gloss that *"CoreGraphics is
deprecated in favor of ScreenCaptureKit"* refers to the **readout** APIs
(`CGDisplayStream`, `CGWindowList`, `CGDisplayCreateImage`) — confirmed obsolete
in the header (§6.2) — and **not** to `CGDisplayCapture` (ownership), exactly
the distinction the prior notes draw. No conflation should be allowed to leak
into the implementation session.

### 7.3 SDL on Tahoe — still the no-capture model

[SDL issue #15071](https://github.com/libsdl-org/SDL/issues/15071) (Feb 2026,
SDL 3.4.0 on macOS Tahoe) reports notch/safe-area fullscreen positioning
quirks — consistent with SDL3's borderless-window-at-bounds model (no capture).
Nothing here changes the capture story.

**V6 verdict:** headline **unchanged and reinforced** (no capture deprecation).
**One new must-track item:** the Tahoe presentation-timing bug (Q6-adjacent).
Confidence: **high** on "no deprecation"; the Tahoe timing bug is **medium**
(well-reported by a credible source, but its exact effect on a captured
external display at 60 Hz is NECI).

---

## 8. Sample code extracted from source

Concrete, license-attributed snippets the implementation session can use as
starting patterns.

### 8.1 SDL2 — `CGDisplayCapture` + shield level (the real capture reference) — zlib

`libsdl-org/SDL@SDL2`, `src/video/cocoa/SDL_cocoamodes.m:601–656` (capture is
non-main per-display, released symmetrically):

```objc
// Capture (non-main display == our glasses case):
result = CGDisplayCapture(displaydata->display);          // :628
if (result != kCGErrorSuccess) {
    CG_SetError("CGDisplayCapture()", result);            // :631
    goto ERR_NO_CAPTURE;
}
// ... render ...
// Release (restoring desktop / teardown):
if (CGDisplayIsMain(displaydata->display)) CGReleaseAllDisplays(); // :654
else                                       CGDisplayRelease(displaydata->display); // :656
```

`src/video/cocoa/SDL_cocoawindow.m:2218` — window level for the fullscreen
window:

```objc
[nswindow setLevel:CGShieldingWindowLevel()];             // :2218 (also :2374)
```

License: **zlib** (`libsdl-org/SDL`). Freely reusable, including verbatim.
**This is the closest faithful template for POC 4H's
capture-and-render-borderless-window**, with the caveat that SDL2 captures only
inside a mode change — POC 4H should call `CGDisplayCaptureWithOptions(id,
kCGCaptureNoOptions)` directly, then place the `CGShieldingWindowLevel()`
borderless window, then *not* change the mode.

### 8.2 SDL3 — borderless fullscreen WITHOUT capture (contrast reference) — zlib

`libsdl-org/SDL@cadd6700`, `src/video/cocoa/SDL_cocoawindow.m`,
`Cocoa_SetWindowFullscreen` (line 2986):

```objc
Cocoa_GetDisplayBounds(_this, display, &bounds);          // window frame = display bounds
[nswindow setStyleMask:NSWindowStyleMaskBorderless];      // :3026
nswindow.hasShadow = !fullscreen ? ... : NO;              // :3067 (no shadow in FS)
[nswindow setLevel:kCGMainMenuWindowLevel + 1];           // :3081 (NOT CGShieldingWindowLevel)
[nswindow makeKeyAndOrderFront:nil];                      // :3090
```

…and the mode switch lives separately in `SDL_cocoamodes.m:677`
(`CGDisplaySetDisplayMode` at `:665`, fades at `:688/:701`, error string
`"CGDisplaySwitchToMode()"` at `:708`). License: zlib. Use this only as a
contrast — it does **not** remove the display from the arrangement, so it does
**not** meet POC 4H's goal.

### 8.3 BetterDummy — `CGVirtualDisplay` creation (for POC 4I) — MIT

`waydabber/BetterDummy@opensource`, `Model/Dummy.swift:92–131` and
`Bridging-Header.h:13–121`. See §3.2 for the call sequence. License: **MIT,
Copyright (c) 2021 Istvan T.** — reusable without GPL obligation. The private
`CGVirtualDisplay*` ObjC interfaces in `Bridging-Header.h` are the part worth
copying verbatim (they're just header declarations of Apple-private classes).

### 8.4 POC 4H direct-capture skeleton (corrected from prior §10.1)

Distilling V1 + V5 — capture directly, never change the mode, shield level:

```swift
// glassesID: CGDirectDisplayID of the Air 2 Pro, already in 3840x1080 SBS.
let rc = CGDisplayCaptureWithOptions(glassesID, .noOptions)  // kCGCaptureNoFill is DEPRECATED — don't use it
guard rc == .success else { /* log rc; bail (NECI: capture can fail in some configs, cf. SDL2 RDP) */ return }
let bounds = CGDisplayBounds(glassesID)
let window = KeyableBorderlessWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))   // matches SDL2's capture model
window.backgroundColor = .black
window.hasShadow = false
window.contentViewController = gameViewController
window.makeKeyAndOrderFront(nil)
// teardown: CGDisplayRelease(glassesID)   // do NOT rely on CGDisplayIsCaptured (deprecated since 10.9)
```

---

## 9. Updated open questions for the main session

Prior Q1–Q12 updated; new questions appended. Tag: **[tech]** = answerable by
further research/implementation; **[product]** = user must decide.

- **Q1 [tech] — TCC dialog on capture?** Unchanged; still NECI (empirical test
  with Screen Recording not granted). Verification added nothing here.
- **Q2 [tech] — "How do you want to use this display?" dialog still fires?**
  Unchanged; NECI. (Source verification can't answer an OS-runtime dialog.)
- **Q3 [tech] — mode preserved at 3840×1080 after capture?** Unchanged; NECI.
  Note: POC 4H should *not* call `CGDisplaySetDisplayMode` (that's the fragile
  path in both SDL versions), so the mode should simply persist.
- **Q4 [tech] — `CGGetOnlineDisplayList` still finds the captured display?**
  Unchanged; NECI. (Use `CGDisplayIsActive`, not the deprecated
  `CGDisplayIsCaptured`, for liveness — see §6.3.)
- **Q5 [tech] — How does SDL3 achieve exclusive fullscreen on macOS 14?**
  **ANSWERED (V1).** SDL3 does **not** use `CGDisplayCapture`. It uses a
  borderless `NSWindow` at the display bounds + level `kCGMainMenuWindowLevel +
  1` + `CGDisplaySetDisplayMode` (no capture, no release). The capturing
  reference is **SDL2**, which pairs `CGDisplayCapture` with
  `CGShieldingWindowLevel()` and only captures as part of a mode change; the
  "Unknown Error" was the capture call failing under RDP. **Implication for
  POC 4H:** follow the SDL2 capture model + `CGShieldingWindowLevel()`, but
  call capture directly and skip the mode change.
- **Q6 [tech] — `MTKView` 60 Hz on captured display?** **Elevated by V6.** Now
  entangled with a reported **macOS 26 Tahoe OS-level frame-pacing bug
  (halved framerates)** affecting presentation timing on Apple Silicon
  (§7.1). Measure frame timing on the user's exact 26.3.1 build early; if it's
  bad, isolate whether it's the Tahoe bug (would affect non-captured rendering
  too) vs the capture path.
- **Q7 [product] — bump deployment target for `CAMetalDisplayLink`?** Unchanged
  (no bump needed for capture). Caveat from V6: if frame pacing is bad due to
  the Tahoe OS bug, `CAMetalDisplayLink` may not rescue it — defer until Q6 is
  measured.
- **Q8 [product] — cursor location during a mixed AR + Mac session?**
  Unchanged. Verification doesn't bear on this product decision.
- **Q9 [product] — destructive replacement vs mode-switch for POC 4F's state
  machine?** Unchanged.
- **Q10 [product] — keep the render window key-eligible?** Unchanged. (SDL2/3
  both `makeKeyAndOrderFront` the fullscreen window — keyboard flow is
  standard.)
- **Q11 [product] — auto-fallback to POC 4F if capture fails?** Unchanged
  recommendation (fail loudly). Note from V3: the BetterDisplay "soft-disconnect"
  fallback floated in §8.7 is **not implementable** (no source) — so the only
  real fallbacks are POC 4F's in-arrangement window or a future DriverKit path.
- **Q12 [tech] — BetterDisplay soft-disconnect mechanism?** **ANSWERED, with a
  reversal:** BetterDisplay is **closed-source**; its soft-disconnect cannot be
  read by anyone (the repo is README-only; its `opensource` branch is just
  BetterDummy). The mechanism stays an unverifiable public-description inference
  (likely a power/arrangement-state change via private CoreDisplay/SkyLight).
  **Drop this as a planned fallback** unless someone is willing to disassemble a
  proprietary app (not license-clean).

**New questions surfaced by verification:**

- **Q13 [tech] — Does direct capture (no mode change) succeed reliably on the
  Air 2 Pro over USB-C/DP-alt?** SDL2's only attested capture failures came
  *coupled with* a mode change and over RDP. POC 4H's capture-without-mode-
  change is a different, cleaner call — but still NECI on real hardware.
- **Q14 [tech] — Is the macOS 26 Tahoe presentation-timing bug (§7.1) present
  on 26.3.1, and does it affect a captured external display at 60 Hz?**
  Psychtoolbox lists 26.3+ as "unknown." This gates the perceived smoothness of
  the whole POC. High priority to measure.
- **Q15 [product] — For POC 4I, adopt the MIT BetterDummy `CGVirtualDisplay`
  pattern directly?** Now that the license is confirmed MIT (not GPL), verbatim
  reuse of the private-API header + creation sequence is legally clean. Decide
  whether to vendor it or reimplement.

---

## 10. References

**Repos cloned (direct source reads):**

- `libsdl-org/SDL` — default branch, commit `cadd67007ca5c9ac20c3416deb3d3ba395a24157`
  (v3.5.0, 2026-06-01). Files: `src/video/cocoa/SDL_cocoawindow.m`,
  `SDL_cocoamodes.m`, `SDL_cocoavideo.m`; `src/video/SDL_video.c`. License: zlib.
- `libsdl-org/SDL` — branch `SDL2` (v2.33.0). Files:
  `src/video/cocoa/SDL_cocoamodes.m`, `SDL_cocoawindow.m`. License: zlib.
- `waydabber/BetterDummy` — branch `opensource` (commit `0aa8394…`). Files:
  `BetterDummy/Model/Dummy.swift`, `BetterDummy/Bridging-Header.h`,
  `BetterDummy/Support/DummyManager.swift`, `Support/DisplayManager.swift`,
  `LICENSE`. License: **MIT** (Copyright 2021 Istvan T.).
- `waydabber/BetterDisplay` — default branch (README-only) and branch
  `opensource` (== BetterDummy). **No BetterDisplay source exists in the repo.**
- `alexey-lysiuk/macos-sdk` — `main`. Files:
  `MacOSX26.4.sdk/.../CoreGraphics.framework/Headers/CGDirectDisplay.h` and the
  `MacOSX15.5.sdk` equivalent (third-party mirror of Apple SDK headers).

**URLs consulted:**

- Apple docs JSON (static backing of the JS page):
  `https://developer.apple.com/tutorials/data/documentation/metal/managing-your-game-window-for-metal-in-macos.json`
  — Apple's recommendation (native `toggleFullScreen:` + direct-to-display);
  no mention of `CGDisplayCapture`.
- `https://github.com/libsdl-org/SDL/issues/12696` — SDL2 "CGDisplayCapture():
  Unknown Error"; now traced to the capture call at `SDL_cocoamodes.m:628`.
- `https://github.com/libsdl-org/SDL/issues/15071` — SDL 3.4.0 fullscreen on
  macOS Tahoe (notch/safe-area), Feb 2026; consistent with the no-capture model.
- `https://psychtoolbox.org/` and `https://psychtoolbox.org/requirements` —
  macOS 26 Tahoe presentation-timing / frame-rate-halving warning (26.0–26.2;
  26.3+ unknown).
- `https://developer.apple.com/documentation/CoreGraphics/quartz-display-services`
  — Quartz Display Services still live; no deprecation.
- `https://developer.apple.com/documentation/macos-release-notes/macos-26-release-notes`
  (and 26.5 / 26.6-beta) — no `CGDisplayCapture` / Quartz Display Services
  deprecation found.
- `https://github.com/waydabber/BetterDisplay` — repo is README-only (Pro is
  paid/closed). `https://github.com/waydabber/BetterDisplay/issues/1396` —
  public soft-disconnect behavior description (not source).

**Verification environment confirmation:** `git --version` 2.34.1; `git
ls-remote https://github.com/libsdl-org/SDL.git HEAD` succeeded; full clones of
all repos above succeeded — confirming the unrestricted-HTTPS precondition this
session required (the prior session lacked it).
