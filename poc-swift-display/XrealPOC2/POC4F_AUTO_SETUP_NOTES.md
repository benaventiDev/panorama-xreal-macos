# POC 4F-Swift — Auto Setup Notes

Goal: eliminate the two manual steps that previously bracketed every
session — pressing the glasses' `+` button to engage SBS, and opening
System Settings → Displays to switch from Mirror to Extended. After
this POC, plugging the glasses in (or having them plugged in at
launch) lands the user in AR within a couple of seconds.

## Outcome: A (with one-time macOS configuration)

End-to-end auto-setup verified by wear test: plug in glasses → display
auto-extends → app launch → SBS engages → window moves onto glasses →
AR live in ~2 seconds.

**One-time, machine-level prerequisite:** the user must set "Use as:
Extended Display" as the per-display default for the Air 2 Pro in
macOS System Settings → Displays. macOS Sequoia introduced a "How do
you want to use this display?" dialog for wired displays which, while
open, hides the display from Core Graphics entirely — making
programmatic activation impossible. Setting the per-display default
to Extend bypasses that dialog on subsequent connects.

This is a true one-time setup, not a per-session step.

## Code changes

### `XrealPOC2/XrealIMU.swift`

- Added `XrealIMUError.notInitialized` to map the FFI's `-1` return.
- Added `XrealDisplayMode` enum (`mode2D = 0`, `modeSBS3D = 1`).
- Added `setDisplayMode(_:)` wrapping `xreal_set_display_mode`.

The `xreal_set_display_mode` symbol was already reachable via the
existing bridging-header chain (`ShaderTypes.h` imports
`xreal_imu.h`); POC 4F-Rust added the declaration upstream. No
bridging-header edit needed.

### `XrealPOC2/AppDelegate.swift`

State machine driven by three event sources: app launch, the Core
Graphics display reconfiguration callback, and IMU-init completion.
Each event re-runs the same idempotent functions:

- **`tryInitializeIMU()`** — opens the HID side via `XrealIMU()`. On
  success, immediately fires `engageSBSIfReady()` (the Rust HID handle
  opening is by itself proof the glasses are connected, so we don't
  need to identify which CG display ID corresponds to the glasses
  before sending the MCU command). On failure (typically
  `glassesNotFound` because HID enumeration lags display enumeration
  by a few hundred ms on plug-in), schedules a delayed retry up to
  10× at 0.5s intervals.

- **`engageSBSIfReady()`** — latched (`sbsEngaged`) so a flurry of
  reconfig events doesn't fire it more than once per session. Sends
  the FFI call on a background queue so the ~250ms Rust block doesn't
  stall main.

- **`attachToGlassesDisplayIfAvailable()`** — state machine:
  1. Find any glasses-shaped CG display (prefer 3840×1080;
     fall back to 1920×1080 not in NSScreen.screens).
  2. If found but not in the desktop arrangement: call
     `bringGlassesIntoArrangement` (CGConfigureDisplayOrigin
     to inject it next to the rightmost arranged display).
     Return; the resulting reconfig event will re-enter.
  3. If in arrangement at 1920×1080: fire `engageSBSIfReady()`.
  4. If in arrangement at 3840×1080: move the renderer window
     onto its NSScreen. Latched (`attachedToGlassesScreen`).

- **`handleDisplayReconfiguration`** — forwarded from the C-callback
  trampoline (`displayReconfigCallback`) which hops to main and
  calls this with the changed display ID and flags. Re-runs the
  state machine. Tears down only on a TRUE disconnect (we lose a
  display we'd previously fully attached to), to avoid derailing
  the activate→engage transition where the display can transiently
  disappear from CG.

- **CG enumeration helper** (`enumerateCGDisplays`,
  `findGlassesCGDisplay`) replaces `NSScreen.screens` for detection —
  CG sees mirrored and arrangement-pending displays that NSScreen
  hides.

All log lines for this POC are prefixed `POC4F[t=...]` for easy
filtering of the noisy `[draw]`/`[capture]` frame logs.

## What we learned about macOS Sequoia's display flow

This was the most important finding. Macros Sequoia (and likely later
macOS versions) changed how new wired displays are admitted to the
desktop arrangement:

1. On plug-in, the display appears in `CGGetOnlineDisplayList`
   *immediately* — but as 1920×1080 (the glasses' native 2D mode)
   and **not in `NSScreen.screens`**.
2. macOS shows a "How do you want to use Air 2 Pro?" dialog with
   Extend / Mirror / single-window options.
3. **While the dialog is open, the display is *removed* from
   `CGGetOnlineDisplayList` entirely.** Any `CGConfigureDisplay*`
   call against it fails or no-ops.
4. The user must click an option in the dialog. Their choice
   re-admits the display to CG.
5. The chosen option is *not* persisted automatically — by default
   the dialog re-appears on every reconnect.

The dialog is the bottleneck. There is no public API to dismiss it
from an app. We tried `CGConfigureDisplayOrigin` to programmatically
"Extend" the display before SBS engages — that works *only if the
display is already in CG*, which means *only if the dialog isn't
blocking it*.

The macOS workaround the user found (per-display "Use as: Extended
Display" default) is what suppresses the dialog on subsequent
connects. After setting it once, the auto-setup runs cleanly.

## Other findings worth recording

- **SBS engagement on a non-arranged display kills the display
  entirely.** During testing before the macOS default was set, we
  observed that issuing `xreal_set_display_mode(SBS)` while the
  glasses display was outside the desktop arrangement caused macOS
  to emit a `remove|disabled|desktopShapeChanged` event on the
  1920×1080 device — and never add a replacement 3840×1080 device.
  After the macOS default fixed the arrangement issue, the SBS
  engage works cleanly (macOS treats the EDID change as a mode
  update of the in-arrangement display, not a disconnect).

- **HID enumeration lags display enumeration on plug-in.** On a fresh
  replug, the glasses' display side becomes visible to macOS within
  ~1 second, but `XrealIMU()` (which opens HID) can fail with
  `glassesNotFound` for ~1–2 seconds after that. The IMU retry loop
  handles this transparently.

- **The IMU's Rust thread does not survive disconnect.** When the
  user unplugs, we observe `[xreal-imu] read_event error, thread
  exiting: Hidapi error` in the console. The `XrealIMU` instance
  Swift-side stays non-nil even though the underlying thread is
  dead. We detect this in `handleDisplayReconfiguration` (when an
  attached display disappears) and explicitly `teardownIMU`.

- **`NSScreen.screens` ≠ `CGGetOnlineDisplayList`.** Mirrored
  displays and arrangement-pending displays are in CG but not in
  NSScreen. This is why my first implementation, which used
  `NSScreen.screens` for detection, missed the glasses entirely.

## Known cosmetic issue (not a blocker)

When the app launches with the glasses already extended in 2D mode,
there's a ~2-second window where the app's window appears on the
main display before the state machine catches up and jumps it to
the glasses. Fixable by `orderOut`'ing the window at launch and
only `makeKeyAndOrderFront` once attach completes — left as a
follow-up to keep the POC scope tight.

## Wear-test results

### Cold launch with glasses already plugged in

> "It works again." App launches directly onto the glasses, AR live,
> stereo separation correct.

### Hot plug-in (glasses connected after macOS Extend-default was set)

> "I unplugged them waited 5 secs and then plug them again, I see the
> extended display no message yet, I waited for 10 secs and ran the
> app, it initially ran in the main screen for around 2 seconds and
> then it went to the glasses in sbs mode."

This is the end-to-end success state.

## Permission observations

`CGConfigureDisplayMirrorOfDisplay` and `CGConfigureDisplayOrigin`
both ran without requiring additional entitlements. The app is
unsandboxed, which is the relevant prior; would need re-verification
under sandboxing.

## Follow-ups (not in this POC)

- **Window-on-main flash at launch.** Fix by hiding the window until
  attach completes.
- **Programmatic dismissal of macOS's "use this display" dialog.**
  Would need UI scripting (AppleScript via System Events) and the
  Accessibility permission. Worth considering for a "first run"
  setup flow that fires the click once so the user doesn't need to
  know about the System Settings → Displays default.
- **Disconnect re-init.** Currently a clean unplug-then-replug
  works because the reconfig callback fires on disconnect and our
  teardown + retry path handles re-init. Stress-test under rapid
  disconnect/reconnect cycles to confirm robustness.
