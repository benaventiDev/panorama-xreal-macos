//
//  EventTapController.swift
//  XrealPOC2
//
//  POC 4J-1 — daily-driver usability. One CGEventTap serving two features
//  that both need the same one-time Accessibility (TCC) grant:
//
//   A. Cursor confinement — keep the pointer OUT of the compositor virtual
//      display's rect. The compositor is invisible to the user (the glasses
//      hardware-mirror it; there's no distinct screen to look at), so a
//      cursor that wanders in is lost and, worse, windows dragged there
//      land UNDER the shield-level render window where they can't be seen
//      or retrieved. Direct user ask from the 4I wear-test: "limit the
//      mouse it can't go there".
//   B. Global hotkeys — resize (⌘⌥=/⌘⌥-), recenter (⌘⌥R), billboard (⌘⌥B)
//      while ANY app has focus. The plain unmodified keys keep working when
//      the AR app itself is focused (GameViewController's local monitor);
//      this tap adds a system-wide path for when the user is working in
//      Chrome on the content monitor and keystrokes would otherwise go
//      there.
//
//  The tap is `.defaultTap` (it must MODIFY/SWALLOW events, so listen-only
//  won't do) on the MAIN run loop — the callback therefore runs on the main
//  thread, where CG queries and renderer calls are safe. It's created at
//  attach (glasses live) and torn down on disconnect/quit so no zombie tap
//  survives the session. If Accessibility is denied, `start()` logs and
//  returns false; the caller must never block attach on it.

import Cocoa
import CoreGraphics

/// The controls exposed as global hotkeys. Mirrors the unmodified keys
/// GameViewController already handles, so both paths drive the same renderer
/// methods. POC 4J-2 added monitor selection (⌘⌥1/2/3) and on-wall nudging
/// (⌘⌥arrows, ⌘⌥⇧arrows for coarse steps); resize/recenter/billboard act on
/// the selected monitor / the whole wall as before.
enum HotkeyAction {
    case scaleUp                       // ⌘⌥=  (keyCode 24)
    case scaleDown                     // ⌘⌥-  (keyCode 27)
    case recenterWall                  // ⌘⌥R  (keyCode 15) — rigid group recenter
    case toggleBillboard               // ⌘⌥B  (keyCode 11)
    case toggleMoveMode                // ⌘⌥M  (keyCode 46)
    case identify                      // ⌘⌥I  (keyCode 34) — identify monitors overlay
    case selectMonitor(Int)            // ⌘⌥1/2/3
    case nudge(dx: Int, dy: Int, coarse: Bool) // ⌘⌥arrows (+⇧ = coarse)
    case rotate(dir: Int, coarse: Bool)        // ⌘⌥[ / ⌘⌥] (+⇧ = coarse) — fine roll
    // BETA 5.2a — per-monitor DISTANCE: ⌘⌥, = closer, ⌘⌥. = farther. ⇧ = pure
    // depth (let it shrink) instead of the default keep-apparent-size dolly.
    case changeDepth(farther: Bool, pure: Bool) // ⌘⌥, / ⌘⌥. (+⇧ = pure depth)
    case resetZoom                     // BETA 5.2y — ⌘⌥X (keyCode 7) release/unlatch gaze zoom
}

/// POC 4J-3a — while Move Mode is active the tap swallows PLAIN (unmodified)
/// keys too, routing them to monitor placement so they never leak to whatever
/// app is focused behind the AR view. Mouse motion + scroll are captured
/// separately (see `moveDeltaHandler` / `scrollHandler`).
enum MoveModeKey {
    case nudge(dx: Int, dy: Int)   // arrows
    case selectMonitor(Int)        // 1/2/3
    case resize(up: Bool)          // = / -
    case depth(farther: Bool)      // BETA 5.2a — ⇧= (+) farther / ⇧- (−) closer
    case exit                      // Esc
}

/// C-callable trampoline for CGEvent.tapCreate. Forwards to the controller
/// instance handed in as `userInfo` (an unretained pointer — AppDelegate
/// owns the controller for the life of the process).
private func eventTapTrampoline(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let controller = Unmanaged<EventTapController>.fromOpaque(userInfo).takeUnretainedValue()
    return controller.handle(type: type, event: event)
}

final class EventTapController {

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    /// The rect (CG global coordinates, top-left origin — the same space as
    /// `CGDisplayBounds` and a mouse `CGEvent`'s `.location`) the cursor is
    /// kept out of. `nil` disables confinement while leaving the hotkeys
    /// live. AppDelegate refreshes this from the compositor's current bounds
    /// on every park/reposition/guardian-settle, and clears it on teardown.
    var forbiddenRect: CGRect?

    /// POC 4J-3c — when set, the cursor is warped HERE on entering the forbidden
    /// rect instead of to "nearest point just outside". Used in the zero-real
    /// (clamshell) state where the compositor is a far isolated island, so
    /// "nearest point outside" would land in empty display space and the cursor
    /// could bounce/get lost. AppDelegate sets it to the main display's centre.
    var confineFallbackPoint: CGPoint?

    /// Invoked on the main thread when a registered global hotkey fires.
    var hotkeyHandler: ((HotkeyAction) -> Void)?

    // MARK: - POC 4J-3a Move Mode

    /// When true, mouse motion / scroll / plain keys are captured for monitor
    /// placement instead of reaching the focused app. Set by AppDelegate when
    /// it enters/exits Move Mode (which also decouples the hardware cursor).
    var moveModeActive = false

    /// Captured pointer delta (points, per event) while Move Mode is active.
    var moveDeltaHandler: ((Double, Double) -> Void)?
    /// Captured scroll-wheel delta while Move Mode is active (vertical axis).
    var scrollHandler: ((Double) -> Void)?
    /// BETA 5.2a — captured Shift+scroll delta while Move Mode is active: drives
    /// per-monitor distance (plain scroll stays resize via `scrollHandler`).
    var depthScrollHandler: ((Double) -> Void)?
    /// A plain-key move-mode control fired (arrows / 1-2-3 / =/- / Esc).
    var moveModeKeyHandler: ((MoveModeKey) -> Void)?

    // MARK: - Beta 5.2y gaze zoom

    /// Trackpad pinch magnification delta (per gesture event). Positive = pinch
    /// open (zoom in), negative = pinch close (release). Observe-only.
    var pinchHandler: ((Double) -> Void)?
    /// ⌘⌥Z key-hold zoom: true = down/held (auto-repeat re-asserts), false = up.
    var zoomKeyHandler: ((Bool) -> Void)?
    /// NSEventTypeMagnify raw value — no named CGEventType exists for it.
    static let magnifyRawType: UInt32 = 30
    /// keyCode for 'z' (the zoom-hold key).
    private static let zoomKeyCode: Int64 = 6

    var isRunning: Bool { tap != nil }

    // MARK: - Lifecycle

    /// Create and enable the tap. Idempotent. Returns false (after logging)
    /// if Accessibility isn't granted or the tap can't be created — the
    /// caller degrades gracefully and never blocks attach.
    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }

        // One-time Accessibility (TCC) grant. `.defaultTap` taps can't be
        // created without it. Prompting is harmless when already trusted;
        // when not, macOS shows the system dialog once and remembers the
        // grant for this signed binary across launches.
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let trusted = AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)

        let mask: CGEventMask =
            (1 << CGEventType.mouseMoved.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) |
            (1 << CGEventType.rightMouseDragged.rawValue) |
            (1 << CGEventType.otherMouseDragged.rawValue) |
            (1 << CGEventType.scrollWheel.rawValue) |
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |   // Beta 5.2y zoom key-hold release
            // Beta 5.2y — trackpad pinch (NSEventTypeMagnify = 30) has no named
            // CGEventType; tap it by raw bit and read magnification via NSEvent
            // in the callback. Gesture-event tapping is best-effort — the zoom
            // has a ⌘⌥Z key-hold fallback if these don't arrive.
            (1 << EventTapController.magnifyRawType)

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let newTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: eventTapTrampoline,
            userInfo: refcon
        ) else {
            Log.info(.config, tag: "tap", "*** CGEvent.tapCreate FAILED (Accessibility not granted, trusted=\(trusted)) " +
                            "— cursor confinement + global hotkeys DISABLED. Grant in " +
                            "System Settings › Privacy & Security › Accessibility, then relaunch. ***")
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, newTap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: newTap, enable: true)
        tap = newTap
        runLoopSource = source
        Log.info(.config, tag: "tap", "event tap LIVE (trusted=\(trusted)) — cursor confinement + global hotkeys active")
        return true
    }

    /// Disable, unhook, and release the tap. Idempotent. Clears the
    /// forbidden rect so a stale confinement can't outlive the compositor.
    func stop() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        CFMachPortInvalidate(tap)
        self.tap = nil
        self.runLoopSource = nil
        forbiddenRect = nil
        Log.info(.config, tag: "tap", "event tap torn down")
    }

    // MARK: - Event handling (main thread)

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // Beta 5.2y — trackpad pinch (raw type 30, no named CGEventType case).
        // Observe only: never swallow, so normal app pinch still works when the
        // user isn't using the AR magnifier.
        if type.rawValue == EventTapController.magnifyRawType {
            if let ns = NSEvent(cgEvent: event) {
                pinchHandler?(ns.magnification)
            }
            return Unmanaged.passUnretained(event)
        }
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // The system disables a tap whose callback ran too long, or on
            // certain user input. Re-enable it so the features survive.
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
                Log.info(.config, tag: "tap", "tap disabled (\(type == .tapDisabledByTimeout ? "timeout" : "userInput")) — re-enabled")
            }
            return Unmanaged.passUnretained(event)

        case .keyDown:
            // Beta 5.2y — ⌘⌥Z held drives the zoom (auto-repeat keyDowns
            // re-assert "held"; keyUp releases). Handle before the generic
            // hotkey path and swallow so it doesn't leak to the focused app.
            if isZoomHoldKey(event) { zoomKeyHandler?(true); return nil }
            // Move Mode owns plain keys first so they can't leak to the app
            // behind the AR view; ⌘⌥ hotkeys (incl. ⌘⌥M to exit) still work.
            if moveModeActive, handleMoveModeKey(event) { return nil }
            if handleHotkey(event) { return nil } // swallow — don't let the focused app also see it
            return Unmanaged.passUnretained(event)

        case .keyUp:
            // Beta 5.2y — release of the zoom-hold key (match keyCode only;
            // modifiers may already be up). Springs the zoom back.
            if event.getIntegerValueField(.keyboardEventKeycode) == EventTapController.zoomKeyCode {
                zoomKeyHandler?(false)
            }
            return Unmanaged.passUnretained(event)

        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            if moveModeActive {
                // Captured: drive placement from the pointer delta and swallow
                // so the pointer never moves the desktops behind the AR view.
                let dx = event.getIntegerValueField(.mouseEventDeltaX)
                let dy = event.getIntegerValueField(.mouseEventDeltaY)
                moveDeltaHandler?(Double(dx), Double(dy))
                return nil
            }
            if confineCursor(event) { return nil } // swallowed: we already warped the pointer out
            return Unmanaged.passUnretained(event)

        case .scrollWheel:
            if moveModeActive {
                let d = event.getDoubleValueField(.scrollWheelEventDeltaAxis1)
                // BETA 5.2a — Shift+scroll changes DISTANCE; plain scroll resizes.
                if event.flags.contains(.maskShift) {
                    depthScrollHandler?(d)
                } else {
                    scrollHandler?(d)
                }
                return nil
            }
            return Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    /// POC 4J-3a — map a PLAIN (unmodified) keyDown to a Move Mode control.
    /// Returns true (swallow) only for keys the mode owns; anything else falls
    /// through to the normal ⌘⌥ hotkey path. Modified keys are never treated
    /// as move-mode controls, so ⌘⌥R / ⌘⌥M etc. keep working during the mode.
    private func handleMoveModeKey(_ event: CGEvent) -> Bool {
        let flags = event.flags
        guard !flags.contains(.maskCommand), !flags.contains(.maskAlternate),
              !flags.contains(.maskControl) else {
            return false
        }
        let shift = flags.contains(.maskShift)
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let key: MoveModeKey
        switch keyCode {
        case 123: key = .nudge(dx: -1, dy: 0)  // ←
        case 124: key = .nudge(dx: 1, dy: 0)   // →
        case 125: key = .nudge(dx: 0, dy: -1)  // ↓
        case 126: key = .nudge(dx: 0, dy: 1)   // ↑
        case 18:  key = .selectMonitor(1)
        case 19:  key = .selectMonitor(2)
        case 20:  key = .selectMonitor(3)
        // BETA 5.2a — ⇧ overloads the resize keys to DISTANCE: "+" (⇧=) farther,
        // "−" (⇧-) closer; plain = / − still resize.
        case 24:  key = shift ? .depth(farther: true)  : .resize(up: true)   // = / +
        case 27:  key = shift ? .depth(farther: false) : .resize(up: false)  // - / −
        case 53:  key = .exit                  // Esc
        default:  return false
        }
        let handler = moveModeKeyHandler
        DispatchQueue.main.async { handler?(key) }
        Log.debug(.tracking, tag: "move", "move-mode key keyCode=\(keyCode) -> \(key) (swallowed)")
        return true
    }

    // MARK: - Task A: cursor confinement

    /// If the event's location falls inside the forbidden rect, warp the
    /// pointer to the nearest point just outside and report that we handled
    /// it (caller swallows the event so the cursor never visibly enters).
    /// The warp lands OUTSIDE the rect, so the event it generates can't
    /// re-trigger this branch — no warp-fighting loop.
    private func confineCursor(_ event: CGEvent) -> Bool {
        guard let rect = forbiddenRect else { return false }
        let loc = event.location // CG global, top-left origin — matches CGDisplayBounds
        guard rect.contains(loc) else { return false }
        // A fixed fallback (main-display centre) when the forbidden rect is a far
        // isolated island (zero-real / clamshell); otherwise push to the nearest
        // edge just outside (lands on an adjacent real/content display).
        let out = confineFallbackPoint ?? Self.nearestPointOutside(loc, rect: rect)
        CGWarpMouseCursorPosition(out)
        return true
    }

    /// Nearest point just outside `rect` from an interior point `p`: push out
    /// along whichever edge is closest. A 1 pt margin keeps it off the
    /// boundary. If the pushed-out point lands in empty display space, the
    /// OS re-clamps the cursor to the nearest valid display — an acceptable
    /// bounce for the far-corner-parked compositor.
    static func nearestPointOutside(_ p: CGPoint, rect: CGRect) -> CGPoint {
        let margin: CGFloat = 1
        let dLeft = p.x - rect.minX
        let dRight = rect.maxX - p.x
        let dTop = p.y - rect.minY
        let dBottom = rect.maxY - p.y
        let minD = min(dLeft, dRight, dTop, dBottom)
        var out = p
        if minD == dLeft {
            out.x = rect.minX - margin
        } else if minD == dRight {
            out.x = rect.maxX + margin
        } else if minD == dTop {
            out.y = rect.minY - margin
        } else {
            out.y = rect.maxY + margin
        }
        return out
    }

    // MARK: - Task B: global hotkeys

    /// Beta 5.2y — is this a ⌘⌥Z keyDown (the zoom-hold key)?
    private func isZoomHoldKey(_ event: CGEvent) -> Bool {
        let flags = event.flags
        return event.getIntegerValueField(.keyboardEventKeycode) == EventTapController.zoomKeyCode
            && flags.contains(.maskCommand) && flags.contains(.maskAlternate)
            && !flags.contains(.maskControl)
    }

    /// Match ⌘⌥ + {= - R B 1 2 3 arrows}. Returns true (swallow) only on an
    /// exact match; any other key or modifier combo passes through untouched
    /// so we never steal a plain keystroke from the focused app. Shift is
    /// allowed ONLY for the arrow keys (coarse nudge); for every other key a
    /// Shift rejects the match, leaving ⌘⌥⇧<key> free for other apps.
    private func handleHotkey(_ event: CGEvent) -> Bool {
        let flags = event.flags
        // Require BOTH Command and Option, and reject Control (which would be
        // a different combo). Shift is handled per-key below.
        guard flags.contains(.maskCommand), flags.contains(.maskAlternate),
              !flags.contains(.maskControl) else {
            return false
        }
        let shift = flags.contains(.maskShift)
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

        let action: HotkeyAction
        switch keyCode {
        // Arrow keys: on-wall nudge; Shift = coarse step.
        case 123: action = .nudge(dx: -1, dy: 0, coarse: shift) // ←
        case 124: action = .nudge(dx: 1, dy: 0, coarse: shift)  // →
        case 125: action = .nudge(dx: 0, dy: -1, coarse: shift) // ↓
        case 126: action = .nudge(dx: 0, dy: 1, coarse: shift)  // ↑
        // Roll the selected monitor (POC 4J-3d); Shift = coarse (5°) step. Plain
        // [ / ] stay the AR-focused debug IPD keys — these are the ⌘⌥ globals.
        case 33: action = .rotate(dir: -1, coarse: shift)       // [ — roll left
        case 30: action = .rotate(dir: 1, coarse: shift)        // ] — roll right
        // Distance (BETA 5.2a): , = closer, . = farther. Shift = pure depth (shrink)
        // rather than the default keep-apparent-size dolly — so ⌘⌥⇧,/. stay ours.
        case 43: action = .changeDepth(farther: false, pure: shift) // , — closer
        case 47: action = .changeDepth(farther: true, pure: shift)  // . — farther
        // Everything else rejects Shift so ⌘⌥⇧<key> passes through.
        case 24 where !shift: action = .scaleUp         // =
        case 27 where !shift: action = .scaleDown       // -
        case 15 where !shift: action = .recenterWall    // R — rigid group recenter
        case 11 where !shift: action = .toggleBillboard // B
        case 46 where !shift: action = .toggleMoveMode  // M
        case 34 where !shift: action = .identify        // I
        case 7 where !shift: action = .resetZoom        // X — BETA 5.2y release/unlatch zoom
        case 18 where !shift: action = .selectMonitor(1) // 1
        case 19 where !shift: action = .selectMonitor(2) // 2
        case 20 where !shift: action = .selectMonitor(3) // 3
        default: return false
        }
        // Already on the main thread (tap is on the main run loop), but hop
        // async so the renderer work never stretches the tap callback toward
        // the disable-by-timeout threshold.
        let handler = hotkeyHandler
        DispatchQueue.main.async { handler?(action) }
        Log.info(.config, tag: "hotkey", "⌘⌥\(shift ? "⇧" : "") keyCode=\(keyCode) -> \(action) (swallowed)")
        return true
    }
}
