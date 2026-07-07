# POC 4I — Research Notes: Virtual Displays (A) & Hiding a Physical Display (B)

Date: 2026-07-07. Target: Mac Studio M2 Max, macOS 26 (Tahoe) 26.3.x, Xcode 26, unsandboxed signed app distributed outside the App Store (private APIs acceptable).

Confidence tags: **VERIFIED-IN-CODE** (read the actual source), **REPORTED** (credible 2nd-hand / issue tracker / forum), **SPECULATION** (inference, must be probed).

---

## UNKNOWN A — Create large virtual displays programmatically

### A.1 The API pattern (VERIFIED-IN-CODE)

Private classes live in `CoreGraphics.framework` (no public headers). You supply your own Obj-C interface declarations (class-dump'd) and the linker/ObjC runtime resolves them. Three source trees confirm the same shape:

- **DeskPad** (Stengo, MIT) — `DeskPad/Frontend/Screen/ScreenViewController.swift`, `DeskPad/CGVirtualDisplayPrivate.h`
- **FluffyDisplay** (tml1024, Apache-2.0) — `FluffyDisplay/VirtualDisplay.m`, `include/CGVirtualDisplay*.h`
- **force-hidpi** (sammcj, MIT) — `Sources/CPrivateAPI/include/CGVirtualDisplayPrivate.h`, `Sources/ForceHiDPI/DisplayManager.swift`. **Blog + repo updated July 2026, explicitly targets macOS 26 on M4/M5 — this is our best current-era reference.**

Four classes:

| Class | Role | Key members |
|---|---|---|
| `CGVirtualDisplayDescriptor` | Identity + geometry | `name`, `vendorID`, `productID`, `serialNum`/`serialNumber`, `sizeInMillimeters` (CGSize), `maxPixelsWide`, `maxPixelsHigh`, `redPrimary`/`greenPrimary`/`bluePrimary`/`whitePoint` (CGPoint chromaticities), `queue` (dispatch_queue_t), `terminationHandler` (block) |
| `CGVirtualDisplaySettings` | Mode list + HiDPI flag | `modes` (NSArray), `hiDPI` (unsigned int, 0/1), `rotation` (force-hidpi header adds this) |
| `CGVirtualDisplayMode` | One resolution | `initWithWidth:height:refreshRate:` and (force-hidpi/Tahoe) `initWithWidth:height:refreshRate:transferFunction:` |
| `CGVirtualDisplay` | The live display | `initWithDescriptor:`, `applySettings:` (returns BOOL), readonly `displayID` (CGDirectDisplayID) |

**Canonical creation sequence** (from DeskPad — VERIFIED-IN-CODE):

```swift
let descriptor = CGVirtualDisplayDescriptor()
descriptor.setDispatchQueue(DispatchQueue.main)   // or descriptor.queue = ...
descriptor.name = "DeskPad Display"
descriptor.maxPixelsWide = 5120
descriptor.maxPixelsHigh = 2160
descriptor.sizeInMillimeters = CGSize(width: 1600, height: 1000)
descriptor.productID = 0x1234
descriptor.vendorID  = 0x3456
descriptor.serialNum = 0x0001

let display = CGVirtualDisplay(descriptor: descriptor)   // displayID now valid
let settings = CGVirtualDisplaySettings()
settings.hiDPI = 1
settings.modes = [
    CGVirtualDisplayMode(width: 5120, height: 1440, refreshRate: 60),
    CGVirtualDisplayMode(width: 5120, height: 2160, refreshRate: 60),
    // ...more modes...
]
display.apply(settings)   // -applySettings: — must succeed (returns BOOL)
```

**HiDPI semantics (the subtle part):**
- `settings.hiDPI = 1` makes the display Retina/HiDPI-capable.
- **DeskPad** lists modes at *native pixel* dimensions (e.g. `5120x1440`) and lets `hiDPI=1` expose the 2x logical variants. `maxPixelsWide/High` = the largest native pixel mode (5120x2160).
- **FluffyDisplay** (VERIFIED-IN-CODE, `VirtualDisplay.m`) takes the *logical* target and, when hiDPI, halves the mode dimensions while keeping `maxPixelsWide/High` at the full pixel count:
  ```objc
  descriptor.maxPixelsHigh = height;   // full pixel size
  descriptor.maxPixelsWide = width;
  if (settings.hiDPI) { width /= 2; height /= 2; }
  CGVirtualDisplayMode *mode = [[CGVirtualDisplayMode alloc]
      initWithWidth:width height:height refreshRate:60];
  ```
- **force-hidpi** (VERIFIED-IN-CODE) is explicit: for a 2x HiDPI display, `mode = logicalW x logicalH` and `maxPixelsWide = modeW*2`, `maxPixelsHigh = modeH*2`. i.e. **the mode is in points, maxPixels is the backing pixel store = 2x**. This is the cleanest mental model:
  - scale 2.0: mode 3840x2160 pts, backing 7680x4320 px.

**Practical rule for our 5120x1440 HiDPI target:** create `mode = 5120x1440` (points) with `hiDPI=1` and `maxPixelsWide/High = 10240x2880`. (Watch the M-series backing-store width limit — see A.4.)

**Color primaries** matter — pass real chromaticities or the compositor may clamp gamut. DeskPad hardcodes Apple-panel primaries; force-hidpi parses the physical display's ICC (`rXYZ/gXYZ/bXYZ/wtpt`) and copies them. Default Display-P3 fallback: red (0.680,0.320), green (0.265,0.690), blue (0.150,0.060), white (0.3127,0.3290).

**Serial/vendor/product IDs:** force-hidpi note (VERIFIED-IN-CODE comment): *"Uses the physical panel's vendor/product IDs and a fixed serial number so macOS preserves display arrangement between sessions."* For a stable, remembered arrangement pick fixed non-zero IDs and keep them constant across launches.

### A.2 Termination handling (VERIFIED-IN-CODE / REPORTED)

- The virtual display lives exactly as long as the `CGVirtualDisplay` **object is retained**. Release it → the display disappears. DeskPad holds it in a property (`private var display: CGVirtualDisplay!`). FluffyDisplay stores it in a dictionary; `deleteDisplay` just drops the reference.
- `descriptor.terminationHandler` is a block `(id, CGVirtualDisplay*)` called when the display is torn down by the system. Optional; none of the three set it in the hot path, but it exists for cleanup.
- force-hidpi ordering note (VERIFIED-IN-CODE): when tearing down a mirror, **remove the mirror config first, release the CGVirtualDisplay last** ("so the mirror config transaction commits before the backing display object is deallocated"). Relevant to Unknown B.

### A.3 Compatibility: Sequoia (15) and Tahoe (26) — REPORTED, strong

- **Works on macOS 26 Tahoe.** force-hidpi's entire reason for existing is a macOS 26 / M4-M5 workaround; its README says "macOS 26+", blog dated March 2026, repo last touched July 2026, tested on 26.4. So `CGVirtualDisplay` + `applySettings` + mirror is **live on Tahoe** (REPORTED, but from a detailed technical author who disassembled DCP firmware — high credibility).
- **BetterDisplay** maintainer (waydabber) states the stable app "works fine on Tahoe" (Discussion #4418, Jun 2025) and shipped Tahoe-adapted pre-releases; virtual screens continue to function. (REPORTED)
- **Known Tahoe regressions around virtual displays** (REPORTED, issue tracker):
  - *Slow virtual display refresh* on early Tahoe betas — mirrored HiDPI virtual display observed ~20fps (BetterDisplay #4619). May be beta-only; must re-measure on 26.3.x.
  - *Spaces focus / keyboard Space-switching breaks* when a virtual display mirrored to iPad participates in the hierarchy (BetterDisplay #4999).
  - *ColorSync hang* (colorsyncd high CPU) when enabling multiple virtual monitors on 26.3.1 (BetterDisplay #5357) — workaround was disabling colorsyncd/colorsync.useragent.
- **API stability caveat:** it is a private API. force-hidpi frames it as "semi-public / stable" because DisplayLink and other HW vendors depend on it, which is a real argument that Apple is unlikely to remove it casually — but no guarantee. (REPORTED/SPECULATION)

### A.4 Constraints

- **Max resolution / backing-store width (VERIFIED-IN-CODE analysis, M-series):** On **M4/M5** the DCP caps single-stream sub-pipe 0 backing width at **6720 px** (`MaxSrcRectWidthForPipe[0]=6720`), which blocks 3840x2160 *native-panel* HiDPI. **This is an M4/M5 firmware constant; the M2 Max target uses a flat 7680 budget** (`MaxSrcRectWidth=7680`), so M2 Max is *less* constrained. Our Mac Studio M2 Max is on the good side of this regression. BUT a 5120x1440 HiDPI virtual display needs a 10240-wide backing store — **that exceeds even 7680.** → **Must probe:** does a virtual display accept `maxPixelsWide=10240` on M2 Max, or does the compositor silently cap / refuse the HiDPI mode? (See probe list.) Note: for *virtual* displays the backing store is composited, not scanned out over a wire, so the pipe budget may or may not apply the same way — unknown.
- **Refresh rate:** set per-mode via `initWithWidth:height:refreshRate:`. All three repos hardcode 60. Higher values untested here — probe if needed.
- **HDR / transfer function (VERIFIED-IN-CODE, force-hidpi, Tahoe):** `CGVirtualDisplayMode(width:height:refreshRate:transferFunction:)` with `transferFunction:1` enables a 16-bit PQ (ST 2084) compositor pipeline. Optional for us.
- **Appears in System Settings > Displays:** YES (VERIFIED — DeskPad README: "behaves like any other display… change resolution through system preferences"; force-hidpi README: "An extra 'display' appears in System Settings"). This is expected and, for Unknown A, fine.
- **Appears in ScreenCaptureKit `SCShareableContent.displays`:** YES — DeskPad/BetterDisplay/force-hidpi all capture virtual displays. BUT see the multi-virtual-display bug in A.5.

### A.5 ScreenCaptureKit capture of a virtual display (REPORTED — important gotcha)

Apple DTS-confirmed **longstanding bug** (Forum thread 786829, FB17797423, Jun 2025, still open): when **multiple virtual displays** exist and any of them is (re)connected/disconnected while `SCStream`s are running, a newly created `SCStream` streams the content of the **last-connected virtual display regardless of the `SCContentFilter`'s displayID.** Recovery only when *all* virtual displays are disconnected and reconnected. Affects both SCStream and the older CGDisplayStream. If different sizes, content is clipped to the wrong display's dimensions.
- Implication for us: if we run **exactly one** virtual display we likely avoid it. If we ever have >1 (e.g. the glasses-mirror virtual + a separate work virtual), capture routing can bind to the wrong one. **Probe with our exact display count.**
- Cursor in capture: `SCContentFilter` + `SCStreamConfiguration.showsCursor = true` is the standard path; nothing in sources suggests virtual displays break cursor capture, but it's unverified for our setup (probe).

---

## UNKNOWN B — Hide/disable the glasses display while still driving it

Goal: glasses NOT in System Settings, NOT in app display enumeration, cursor cannot enter — but our app still renders to them.

### B.0 Key reframing from the research

Two fundamentally different levers exist, and they trade off against each other:

1. **"Disconnect" (remove from arrangement)** — makes the display go dark/sleep and leaves the arrangement. This *removes our ability to draw normal windows to it* (no valid frame in global space). Good for *tucking a display away*, bad for *still rendering to it*.
2. **Mirror the glasses onto a hidden virtual display** — the glasses show the virtual display's pixels; the cursor/enumeration "surface area" collapses onto the mirror source. We render our AR compositor output to the virtual display, and the glasses hardware-mirror it. **This is the approach that actually preserves "drive it" + "hide it".**

### B.1 Option (a): Disconnect the display from the arrangement — POOR FIT

- **Mechanism (REPORTED / SPECULATION):** BetterDisplay's "Disconnect Display / Connect Display" (Pro feature, issue #1396) fully turns off a display and removes it from the layout; on Apple Silicon the internal panel enters a clamshell-like state. BetterDisplay is **closed source**, so the exact private call is not confirmed. Candidates named in the wild: `CGSConfigureDisplayEnabled` (SkyLight/CGS), IOKit power/registry toggles, CoreDisplay. **No source-level confirmation found** — mark SPECULATION.
- **Critical downside (SPECULATION, needs probe):** once disconnected, the display is out of the global display space. A normal `NSWindow`/`CAMetalLayer` needs to live on a display that is in the arrangement, so **disconnecting likely kills our normal rendering path.** BetterDisplay's own framing is "turn off / tuck away," i.e. they do NOT use it to keep drawing. To keep driving a disconnected display you'd need a lower path (IOMobileFramebuffer / DCP-level direct scanout, or `CGDisplayCapture`-style exclusive drawing) — and we already verified `CGDisplayCapture` does NOT hide the display from enumeration/cursor. So (a) alone doesn't meet the goal.
- **On Tahoe:** the disconnect toggle exists but had teething issues (grayed-out unless Pro enabled; #4418). REPORTED working when licensed.
- **Verdict:** Not the primary path. Useful only as a "hide the built-in laptop panel" trick, not for "hide-yet-render."

### B.2 Option (b): Mirror the glasses onto a hidden virtual display — RECOMMENDED

This is the force-hidpi pattern, VERIFIED-IN-CODE and Tahoe-current, repurposed:

```swift
// 1. Create a virtual display sized/【refresh】 to match the glasses' needs.
// 2. Make the PHYSICAL display a hardware mirror OF the virtual display:
var config: CGDisplayConfigRef?
CGBeginDisplayConfiguration(&config)
CGConfigureDisplayMirrorOfDisplay(config, physicalDisplayID, virtualDisplayID) // target mirrors source
CGConfigureDisplayOrigin(config, virtualDisplayID, 0, 0)
CGCompleteDisplayConfiguration(config, .forSession)
```

(All of `CGBeginDisplayConfiguration`, `CGConfigureDisplayMirrorOfDisplay`, `CGCompleteDisplayConfiguration` are **public** CoreGraphics — VERIFIED-IN-CODE in force-hidpi `configureMirror`.)

What this buys us (REPORTED + VERIFIED-IN-CODE inference):
- **macOS collapses mirror sets in many enumerations.** When display B mirrors A, the mirror set is often reported under one displayID; `system_profiler` shows "Hardware Mirror: Yes" and the mirrored panel is not an independent arrangement target. The cursor lives on the *source* (virtual) display's coordinate space, not a separate glasses rectangle. → satisfies "cursor cannot enter the glasses as a distinct region" and reduces the glasses' separate presence. (REPORTED; exact enumeration behavior must be probed.)
- **We keep driving it:** we render our AR compositor output to the **virtual** display (normal windows / CAMetalLayer on a display that IS in the arrangement), and the glasses hardware-mirror it. The DCP hardware scaler does the mirror (force-hidpi: "mirrored displays receive pre-composited frames from the compositor").

Tradeoffs / open questions (SPECULATION → probe):
- **Latency:** this inserts a window-server composition + hardware-mirror step vs our current **direct CAMetalLayer** scanout to the glasses. Our current pipeline draws AR directly; mirroring means: our layer → WindowServer composite of virtual display → DCP mirror → glasses. Extra frame(s) of latency and no longer frame-perfect control. For head-locked AR this may be unacceptable. **Must measure end-to-end latency on device.** This is the single biggest risk of option (b) for an AR viewport.
- **The glasses are a 3840x1080 side-by-side stereo panel.** Mirroring means the virtual display must be 3840x1080 (or the glasses' native timing) and we composite stereo into it ourselves. Fine conceptually; but we lose the exclusive `CGDisplayCapture` direct-draw we currently rely on — mirror and CGDisplayCapture are mutually exclusive (capture takes the display out of the mirror/arrangement system).
- **Does mirroring actually remove the glasses from `NSScreen.screens` / SCShareableContent?** Mirror sets sometimes still list both displays. Needs probe. If it does NOT fully hide it, option (b) gives us "cursor collapses" but not "invisible in enumeration."

### B.3 Option (c): Other approaches seen in the wild

- **"Soft-disconnect" then draw via the virtual display only** (hybrid): disconnect the glasses from arrangement (B.1) AND drive them via a mirror/virtual — contradictory; skip.
- **VirtualDrivers / DisplayLink-style DriverKit virtual display** — requires a system extension. **Excluded by our constraints** (no system extension).
- **`CGDisplayCapture` (current approach)** — VERIFIED by us: display stays enumerated, cursor still enters. Does not meet Unknown B. But it's the low-latency direct path we'd give up under option (b).
- **Cursor confinement without hiding** (fallback, VERIFIED-IN-CODE pattern from DeskPad): poll `NSEvent.mouseLocation`; if the cursor enters the glasses rect, `CGDisplayMoveCursorToPoint` it back. Crude, adds jitter, doesn't hide from enumeration, but is a zero-private-API safety net if (b)'s enumeration-hiding is incomplete. Also `CGDisplayHideCursor(displayID)` / associate-mouse-to-display tricks exist.

### B.4 Verdict for B

Primary: **Option (b) mirror-onto-hidden-virtual**, *contingent on the latency probe*. If the added composition latency breaks head-locked AR, fall back to: keep current direct CAMetalLayer + `CGDisplayCapture`, and add **cursor confinement (B.3 fallback)** + accept the glasses remaining enumerated. There is **no confirmed private-API path** to "fully hidden from enumeration AND still directly renderable via normal windows" — that combination appears to be inherently contradictory in macOS's display model (SPECULATION, but consistent across all sources).

---

## Sequencing constraint: CGVirtualDisplay creation vs. CGDisplayCapture held (error 1004)

- We observed: while `CGDisplayCapture` is held, **all** display reconfiguration is blocked system-wide with CGError **1004** (`kCGErrorFailure` region / more precisely the "configuration in progress / not permitted" family). This is consistent with `CGDisplayCapture`'s documented behavior: it "prevents other applications and system services from … changing its configuration." (REPORTED, Apple docs + our observation.)
- **Implication:** creating a `CGVirtualDisplay` and, especially, calling `CGBeginDisplayConfiguration`/`CGConfigureDisplayMirrorOfDisplay`/`CGCompleteDisplayConfiguration` will fail (or 1004) while capture is held.
- **Required sequencing (SPECULATION → probe):**
  1. Create the virtual display and configure the mirror **before** taking `CGDisplayCapture`, OR
  2. Release capture → reconfigure → re-take capture, OR
  3. Under option (b) **don't use CGDisplayCapture at all** (mirror path renders via WindowServer, so capture is unnecessary — this is actually a point in favor of option (b): it sidesteps the 1004 conflict entirely).
- force-hidpi does its mirror config with **no capture held**, and waits `asyncAfter(0.5s)` after creating the virtual display before configuring the mirror ("wait briefly for the virtual display to register"). We should replicate that settle delay. (VERIFIED-IN-CODE.)

---

## WHAT MUST BE PROBED ON THE REAL MACHINE

Each probe = a tiny Swift CLI (or menu-bar app) linking CoreGraphics + the class-dump'd private headers. Build unsandboxed, signed.

1. **Create a 5120x1440 HiDPI virtual display on M2 Max.**
   - How: descriptor with `maxPixelsWide=10240, maxPixelsHigh=2880`, `hiDPI=1`, mode `5120x1440@60`; `apply(settings)`.
   - Expected: `applySettings` returns true; `CGDisplayCopyDisplayMode` shows a 2x/HiDPI mode; the display appears in System Settings as 5120x1440 Retina.
   - Watch: whether HiDPI is silently dropped to LoDPI because 10240 backing width exceeds the DCP budget. Check `CGDisplayPixelsWide == 10240` and that scaled 5120x1440 is offered. If dropped, try 5120x1440 with `maxPixels=5120x1440` (LoDPI) and a separate super-sample, or reduce to a width that fits.

2. **Max resolution ceiling.** Loop maxPixelsWide upward (7680, 10240, 11520, 15360) and record the largest that yields a usable HiDPI mode.
   - Expected: find the practical cap on M2 Max for virtual (composited) displays; compare to the 7680 wire budget to learn whether virtual displays bypass it.

3. **Virtual display in ScreenCaptureKit.** Enumerate `SCShareableContent.displays`; confirm the virtual displayID is present; start one `SCStream` on it with `showsCursor=true`; verify frames + cursor.
   - Expected: present and capturable. Then repeat with TWO virtual displays and reconnect one to reproduce (or rule out) the FB17797423 mis-routing bug for our count.

4. **Sequencing vs CGDisplayCapture.** (a) Hold `CGDisplayCapture` on the glasses, then attempt `CGBeginDisplayConfiguration`/virtual-display create → expect **error 1004 / failure**. (b) Do config first, then capture → expect success. Record exact error codes and which operations are blocked.

5. **Mirror the glasses onto the virtual display.** Create virtual display; `CGConfigureDisplayMirrorOfDisplay(config, glassesID, virtualID)`; complete `.forSession`.
   - Expected: `system_profiler SPDisplaysDataType` shows glasses "Hardware Mirror: Yes", source = virtual. Glasses show virtual content.
   - Then measure: does `NSScreen.screens` still list the glasses as a separate screen? Does `CGGetOnlineDisplayList` / `SCShareableContent` still list it? Record which enumerations collapse the mirror and which don't. (This decides whether option (b) truly "hides" the glasses.)

6. **Cursor behavior under mirror.** With mirror active, move cursor toward the glasses region.
   - Expected: cursor cannot occupy a separate glasses rectangle (it lives on the virtual source). Confirm the cursor never "enters the glasses" as an independent display.

7. **END-TO-END LATENCY of option (b) — the make-or-break probe.** Render a known pattern / timestamp to the virtual display via CAMetalLayer; capture what the glasses actually display; measure added latency vs current direct-CAMetalLayer+CGDisplayCapture path.
   - Expected: quantify extra latency (target: is it within head-locked-AR tolerance, ~<20ms added?). If too high, option (b) is rejected for AR and we fall back to direct-draw + cursor confinement.

8. **Refresh-rate control on the virtual display.** Create modes at 60/90/120; confirm which the system accepts and reports via `CGDisplayCopyDisplayMode().refreshRate`.

9. **Stable arrangement / identity across relaunch.** Create with fixed vendor/product/serial; quit; relaunch; confirm macOS restores the same arrangement position (validates force-hidpi's identity claim).

10. **Termination cleanliness.** Release the `CGVirtualDisplay` (and, if mirrored, remove mirror first per force-hidpi ordering); confirm the display disappears cleanly, no ghost entries in System Settings, windows migrate back.

---

## SOURCES

- FluffyDisplay (Apache-2.0), VERIFIED-IN-CODE `VirtualDisplay.m`, `AppDelegate.swift`, `include/CGVirtualDisplay*.h`: https://github.com/tml1024/FluffyDisplay
- DeskPad (MIT), VERIFIED-IN-CODE `ScreenViewController.swift`, `CGVirtualDisplayPrivate.h`: https://github.com/Stengo/DeskPad
- force-hidpi (MIT, updated Jul 2026, macOS 26 / M4-M5), VERIFIED-IN-CODE `DisplayManager.swift`, `CGVirtualDisplayPrivate.h`: https://github.com/sammcj/force-hidpi
- Sam McLeod blog — M4/M5 HiDPI limitation, DCP firmware disassembly, virtual-display mirror workaround (Mar–Jul 2026): https://smcleod.net/2026/03/new-apple-silicon-m4-m5-hidpi-limitation-on-4k-external-displays/
- KhaosT CGVirtualDisplay example (original class-dump reference): https://github.com/KhaosT/CGVirtualDisplay
- Apple Developer Forums 786829 — "ScreenCaptureKit confuses virtual displays" (FB17797423, DTS-confirmed, Jun 2025): https://developer.apple.com/forums/thread/786829
- BetterDisplay Discussion #4418 — macOS 26 Tahoe compatibility (waydabber, Jun 2025): https://github.com/waydabber/BetterDisplay/discussions/4418
- BetterDisplay Issue #1396 — "Disconnect Display / Connect Display" feature: https://github.com/waydabber/BetterDisplay/issues/1396
- BetterDisplay Issue #4619 — Tahoe slow virtual display: https://github.com/waydabber/BetterDisplay/issues/4619
- BetterDisplay Discussion #5357 — ColorSync hang on Tahoe 26.3.1: https://github.com/waydabber/BetterDisplay/discussions/5357
- BetterDisplay Issue #4999 — virtual-display mirror breaks Spaces/keyboard on Tahoe: https://github.com/waydabber/BetterDisplay/issues/4999
- BetterDisplay Discussion #4215 — waydabber on M4-gen framebuffer allocation: https://github.com/waydabber/BetterDisplay/discussions/4215
- Apple docs — CGDisplayCapture (exclusive use / blocks reconfig): https://developer.apple.com/documentation/coregraphics/1456259-cgdisplaycapture
- Apple docs — CGBeginDisplayConfiguration: https://developer.apple.com/documentation/coregraphics/1455235-cgbegindisplayconfiguration
