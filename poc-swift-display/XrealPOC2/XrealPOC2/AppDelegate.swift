//
//  AppDelegate.swift
//  XrealPOC2
//

import Cocoa
import CoreGraphics
import IOKit
import IOKit.pwr_mgt
import ServiceManagement
import SwiftUI
import simd

// Beta 5.0a — all logging now routes through the unified `Log` wrapper
// (see Log.swift): `Log.debug/info/warn/error(.category, tag:, message)`.
// This replaces the old poc4jLog / poc4iLog / poc4hLog / pocLog / fix1Log /
// av6Log / pocEmit / pocPrint family. The legacy prefixes (POC4F/H/I/J,
// FIX1, AV6) now map onto categories — see the migration table in
// BETA50A_NOTES.md. The FIX-1 never-block rule is preserved: the file sink
// is a serial async queue in Log.swift, and nothing writes stdout directly.

/// Render CGDisplayChangeSummaryFlags as a pipe-separated string so the
/// console makes it obvious which kind of event fired (.addFlag is the
/// one we care most about — that's a fresh plug-in).
private func describeFlags(_ flags: CGDisplayChangeSummaryFlags) -> String {
    var parts: [String] = []
    if flags.contains(.beginConfigurationFlag) { parts.append("begin") }
    if flags.contains(.movedFlag) { parts.append("moved") }
    if flags.contains(.setMainFlag) { parts.append("setMain") }
    if flags.contains(.setModeFlag) { parts.append("setMode") }
    if flags.contains(.addFlag) { parts.append("add") }
    if flags.contains(.removeFlag) { parts.append("remove") }
    if flags.contains(.enabledFlag) { parts.append("enabled") }
    if flags.contains(.disabledFlag) { parts.append("disabled") }
    if flags.contains(.mirrorFlag) { parts.append("mirror") }
    if flags.contains(.unMirrorFlag) { parts.append("unMirror") }
    if flags.contains(.desktopShapeChangedFlag) { parts.append("desktopShapeChanged") }
    return parts.isEmpty ? "(none)" : parts.joined(separator: "|")
}

/// C-callable trampoline for CGDisplayRegisterReconfigurationCallback.
/// Forwards to the shared AppDelegate instance, which owns the window
/// and renderer state we need to mutate.
private func displayReconfigCallback(
    display: CGDirectDisplayID,
    flags: CGDisplayChangeSummaryFlags,
    userInfo: UnsafeMutableRawPointer?
) {
    Log.info(.topology, tag: "reconfig", "callback display=\(display) flags=[\(describeFlags(flags))]")
    DispatchQueue.main.async {
        (NSApp.delegate as? AppDelegate)?.handleDisplayReconfiguration(
            display: display, flags: flags
        )
    }
}

/// Borderless NSWindows are not key-eligible by default, which would block
/// GameViewController's keyDown monitor (Esc, =/-, B, [/], arrows, R) from
/// receiving events once we install it on the captured display. Subclassing
/// to override canBecomeKey/canBecomeMain is the documented SDL2 pattern
/// for exclusive-capture render windows (see SDL_cocoawindow.m and POC 4H
/// verification §8.4).
final class KeyableBorderlessWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// AV-1 C3 crash fix (2026-07-06): one immortal worker thread for the FFI
/// calls that drive hidapi's IOHIDManager. hidapi schedules its manager on
/// the run loop of the thread that first initializes it and keeps that
/// reference for the life of the process. xreal_init used to run on
/// DispatchQueue.global(), whose worker threads get recycled when idle —
/// after a 2-minute unplugged wait the captured CFRunLoop was freed, and
/// the next replug trapped with EXC_BREAKPOINT (PAC check) inside
/// IOHIDDeviceScheduleWithRunLoop → CFRunLoopAddSource when the manager
/// scheduled the newly matched glasses on the dead run loop. Running every
/// xreal_init here guarantees the run loop hidapi captures outlives it.
final class FFIWorkThread: NSObject {
    private var thread: Thread!

    private final class Work: NSObject {
        let block: () -> Void
        init(_ block: @escaping () -> Void) { self.block = block }
    }

    override init() {
        super.init()
        let t = Thread {
            // A port source keeps the run loop from returning immediately
            // so perform(on:) can deliver work; hidapi also spins this
            // run loop internally while enumerating devices.
            RunLoop.current.add(NSMachPort(), forMode: .default)
            while true {
                RunLoop.current.run(mode: .default, before: .distantFuture)
            }
        }
        t.name = "xreal-ffi"
        t.qualityOfService = .userInitiated
        thread = t
        t.start()
    }

    func async(_ block: @escaping () -> Void) {
        perform(#selector(run(_:)), on: thread, with: Work(block), waitUntilDone: false)
    }

    @objc private func run(_ work: Work) {
        work.block()
    }
}

/// POC 4J-3c — a display's fixed EDID fingerprint (vendor/model/serial). Stable
/// across replug and the 2D↔SBS mode switch (FIX1_NOTES); the CG display ID is
/// NOT stable, so a mirror-source choice is keyed to this and resolved to a live
/// CGDirectDisplayID on demand.
struct DisplayFingerprint: Equatable {
    let vendor: UInt32
    let model: UInt32
    let serial: UInt32
    init(vendor: UInt32, model: UInt32, serial: UInt32) {
        self.vendor = vendor; self.model = model; self.serial = serial
    }
    init(displayID id: CGDirectDisplayID) {
        self.init(vendor: CGDisplayVendorNumber(id),
                  model: CGDisplayModelNumber(id),
                  serial: CGDisplaySerialNumber(id))
    }
}

/// POC 4J-3c — where an AR monitor gets its pixels.
enum MonitorSource: Equatable {
    case own                          // captures its OWN content virtual display
    case mirror(DisplayFingerprint)   // captures a REAL display's live content
}

/// POC 4J-3c — one AR content monitor. Replaces the old index-position-aligned
/// `contentDisplays` / `screenCaptures` parallel arrays with a single dense,
/// index-ordered model so a monitor can exist with NO virtual display (mirror
/// mode). `index` is the identity (1-based, matches "Xreal Monitor <index>" and
/// the renderer quad) — read it instead of the array offset. The array stays
/// dense 1…N with tail-only add/remove; a mirror monitor is a present element
/// with `virtualDisplay == nil`, not a gap.
final class ContentMonitor {
    let index: Int
    var source: MonitorSource
    var virtualDisplay: CGVirtualDisplay?   // non-nil iff source == .own
    var capture: ScreenCapture?
    init(index: Int, source: MonitorSource) {
        self.index = index
        self.source = source
    }
    var isOwn: Bool { if case .own = source { return true }; return false }
}

/// Bridge the persisted mirror fingerprint (three optional UInt32s on
/// MonitorConfig) to the runtime `MonitorSource`.
extension MonitorConfig {
    var mirrorFingerprint: DisplayFingerprint? {
        guard let v = mirrorVendor, let m = mirrorModel, let s = mirrorSerial else { return nil }
        return DisplayFingerprint(vendor: v, model: m, serial: s)
    }
    var monitorSource: MonitorSource {
        mirrorFingerprint.map { .mirror($0) } ?? .own
    }
}

@main
class AppDelegate: NSObject, NSApplicationDelegate {

    private var imu: XrealIMU?
    // All xreal_init calls run on this thread — see FFIWorkThread doc.
    private let ffiThread = FFIWorkThread()
    private var pollTimer: Timer?
    private var startTime: CFAbsoluteTime = 0

    // POC 4I/4J-2 mirror architecture. One compositor + N content virtual
    // displays, all with fixed identities (probe 9: macOS keys arrangement
    // memory to vendor/product/serial — non-zero, stable, distinct per
    // display):
    //
    //  - "Xreal Compositor": 3840×1080@60 LoDPI. The glasses hardware-
    //    mirror it; our stereo render window lives on it. (product 0x0001)
    //  - "Xreal Monitor 1/2/3": 2560×1440@60 HiDPI (5120×2880 backing).
    //    The content monitors the user drags real app windows onto; each has
    //    its own SCK stream → its own AR quad. Distinct serial per monitor
    //    (1/2/3) so macOS remembers each one's arrangement independently.
    //
    // Probe 10 sharp edge: these references ARE the displays' lifetimes.
    // Scope deliberately — teardown drops them inside an autoreleasepool.
    private let virtualVendorID: UInt32 = 0x5852 // "XR" — also the fingerprint for isOwnVirtualDisplay
    private let compositorProductID: UInt32 = 0x0001
    private let contentProductID: UInt32 = 0x0002
    private let compositorSerialNum: UInt32 = 0x0001
    /// Distinct serial per content monitor → distinct vendor/product/serial
    /// identity → macOS keeps each monitor's arrangement side separately.
    private func contentSerial(forIndex index: Int) -> UInt32 { UInt32(index) }
    private var compositorDisplay: CGVirtualDisplay?
    // POC 4J-3c: one dense, index-ordered model per AR content monitor (monitor 1
    // == [0]). Replaces the old parallel `contentDisplays`/`screenCaptures` arrays
    // so a monitor can be in mirror mode with no virtual display. Each element
    // owns its (optional) virtual display + (optional) SCK stream.
    private var contentMonitors: [ContentMonitor] = []

    // POC 4J-2 arrangement memory (headline). The world-side layout persists
    // to JSON; the macOS-side arrangement persists via the fixed identities +
    // the FIX-1 guardian. `arrangement` is always kept current in memory so a
    // teardown/quit flush can't lose the last change.
    private let arrangementStore = ArrangementStore()
    private var arrangement: Arrangement!
    private let defaultMonitorCount = 3
    private let maxMonitors = 3            // SCK-routing cap (verified in 4J2_NOTES)
    private var targetMonitorCount = 3     // resolved from saved config at launch
    private var rendererConfigured = false // one-shot: renderer monitors set up

    // Default content-monitor resolution + world geometry. captureScale 2 =
    // native HiDPI pixels (4I-proven for sharp text); drop to 1 if 3
    // simultaneous streams overrun bandwidth (recorded in 4J2_NOTES). The
    // metres constants must match Renderer.baseMonitorHeight / the wall depth
    // so the DEFAULT layout the renderer draws matches what we persist.
    private let defaultMonitorWidthPoints = 2560
    private let defaultMonitorHeightPoints = 1440
    private let contentCaptureScale = 2
    // 4J-3e: cap the captured backing dimension so a large own display (e.g.
    // 5120×1440, or 1440×5120 in portrait) doesn't ask ScreenCaptureKit for a
    // stream bigger than it will start. Above this (in either axis) an own capture
    // drops from 2× to 1×. 8192 is the safe common max; 10240 was observed to fail.
    private let maxCaptureBackingDimension = 8192
    private let wallDepth: Float = -2.0
    private let monitorBaseHeightMeters: Float = 0.45

    // POC 4J-1: one CGEventTap for cursor confinement (keep the pointer out
    // of the invisible compositor rect) + global hotkeys (⌘⌥=/-/R/B). Owned
    // here for the process lifetime; started when the mirror path goes live
    // and stopped on teardown so no tap outlives the session. Its
    // forbiddenRect is refreshed from the compositor's bounds whenever they
    // can change (park / reposition / guardian settle).
    private let eventTap = EventTapController()

    // Beta 5.2y — trackpad pinch drives gaze zoom. Magnify is an NSEvent gesture,
    // NOT a low-level CGEvent, so the CGEventTap never sees it — observe it with
    // NSEvent monitors instead (global = pinches sent to OTHER apps while the AR
    // wall is up; local = when our own window is key). Observe-only, never consume.
    private var pinchGlobalMonitor: Any?
    private var pinchLocalMonitor: Any?

    // POC 4J-3a: the single command layer every input surface dispatches into
    // (global hotkeys, in-app keys, menu-bar items). Created at launch.
    private(set) var commands: AppCommands!

    // POC 4J-3a: the menu-bar status item + menu. The daily surface (design
    // reference §B2). Live-updates from the attach state machine.
    private var menuBar: MenuBarController?

    // POC 4J-3b: the tabbed Settings window (SwiftUI, hosted). Held so it isn't
    // deallocated while open; the model is kept in sync via reload().
    private var settingsWindow: NSWindow?
    private var settingsModel: SettingsModel?

    // POC 4J-3b (Task 3): the first-run welcome window + a latch so attach can
    // defer to the onboarding flow.
    private var firstRunWindow: NSWindow?
    private var pendingFirstRun = false

    // POC 4J-3a Move Mode. While active the mouse is captured (decoupled from
    // the cursor) and drives the selected monitor; the renderer draws an
    // intensified border. MUST be released on every exit path — a stuck
    // captured mouse is a system-hostage bug, so exitMoveMode is idempotent and
    // called from teardown/quit as well as the explicit toggles.
    private var moveModeActive = false
    /// Pointer sensitivity: world metres per point of captured mouse motion.
    /// POC 4J-3b — user-adjustable from Settings (Tracking tab), persisted.
    private let moveSensitivityKey = "moveModeSensitivity"
    private let defaultMoveSensitivity: Float = 0.0016
    var moveModeSensitivity: Float {
        get {
            (UserDefaults.standard.object(forKey: moveSensitivityKey) as? Double)
                .map(Float.init) ?? defaultMoveSensitivity
        }
        set { UserDefaults.standard.set(Double(newValue), forKey: moveSensitivityKey) }
    }

    /// BETA 5.2y — the gaze-zoom "feel" (analog / fixed-hold / fixed-toggle),
    /// chosen in Settings. The ONLY persisted zoom state — the live zoom
    /// progress/target stay transient on the renderer, so release always
    /// restores the layout. Default = .analog.
    private let gazeZoomModeKey = "gazeZoomMode"
    var gazeZoomMode: Renderer.GazeZoomMode {
        get { Renderer.GazeZoomMode(rawValue: UserDefaults.standard.string(forKey: gazeZoomModeKey) ?? "") ?? .analog }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: gazeZoomModeKey)
            activeRenderer?.zoomMode = newValue
        }
    }

    // POC 4J-3b (Task 2) — named layout slots, persisted beside arrangement.json.
    private let layoutStore = LayoutStore()
    private var layouts: [Layout] = []

    // Attach state-machine latches. virtualsParked: the post-creation
    // normalization/parking transaction ran (26.5 hijacks the Samsung into
    // mirroring every new virtual — probe unplanned finding). mirrorConfigured:
    // the glasses currently hardware-mirror the compositor.
    private var virtualsParked = false
    private var mirrorConfigured = false

    // 2026-11-02 Air incident — a saved WindowServer display config replayed
    // on a topology change can drop the glasses from the online list for a
    // moment (glasses `[remove|disabled]`, then re-added ~1–2 s later) while
    // their USB side never left. Tearing everything down on that blip is what
    // escalated into the connect/drop loop. While the glasses' USB device is
    // still present we hold the architecture for `displayDropGrace` seconds and
    // only tear down if the display hasn't come back. `displayDropGeneration`
    // invalidates a pending grace check when a newer drop or teardown supersedes it.
    private let displayDropGrace: TimeInterval = 2.5
    private var displayDropPending = false
    private var displayDropGeneration = 0

    // Set at the top of applicationWillTerminate. The quit path pumps the run
    // loop, and a reconfig event landing there re-entered attach and created a
    // fresh compositor mid-exit (Air, 2026-11-02 23:07) — handing WindowServer
    // one more un-mirrored display set to save. Attach is a no-op once set.
    private var terminating = false

    // Stereo "keep your head still" cover held over the glasses for the whole
    // gap of a full resolution rebuild (see RebuildCoverWindow). Closed shortly
    // after the new render window is up, or by the safety timeout.
    private var rebuildCover: RebuildCoverWindow?
    private var rebuildCoverGeneration = 0
    private let rebuildCoverTimeout: TimeInterval = 20

    // Mirror tug-of-war breaker (same incident): WindowServer kept re-applying a
    // saved "glasses NOT mirrored" config for the current display set ~1×/s and
    // the guard kept re-pointing. Our `.forSession` mirror never reaches the
    // persistent store, so the stale entry wins every replay. After
    // `mirrorFightThreshold` re-points inside `mirrorFightWindow` seconds, the
    // next re-point is committed `.permanently` so the store learns the mirror.
    private var mirrorRepointTimes: [CFAbsoluteTime] = []
    private let mirrorFightThreshold = 3
    private let mirrorFightWindow: TimeInterval = 10

    // POC 4J-3c (Feature A) — zero-real-display / clamshell handling. When the
    // last real display leaves the topology (lid closes, monitors unplugged) the
    // guardian promotes Xreal Monitor 1 to main so the desktop lands in the
    // glasses; on real-display return the previous main is restored and the layout
    // re-parked. `zeroRealActive` tracks the edge so we act once per transition.
    // `lastRealMainFingerprint` remembers which REAL display was main before a
    // transition so we can put it back. `pmAssertionID` holds an IOPMAssertion
    // (prevent display sleep) so a closed-lid Mac keeps compositing.
    private var zeroRealActive = false
    private var lastRealMainFingerprint: DisplayFingerprint?
    private var pmAssertionID: IOPMAssertionID = IOPMAssertionID(0)
    private var pmAssertionHeld = false
    // Wear-test 2026-07-09: macOS REVERTS main back to the compositor within the
    // guardian settle window every time we promote Xreal Monitor 1, so the
    // guardian fired a .permanently reconfig ~1×/s forever (livelock) — which
    // scrambled the cursor + windows. Back-off: after `zeroRealPromoteMax`
    // attempts that don't stick, SUSPEND the promotion until a real display
    // returns, so the guardian goes quiet instead of thrashing.
    private var zeroRealPromoteAttempts = 0
    private let zeroRealPromoteMax = 3
    private var zeroRealPromoteSuspended = false

    // POC 4J-3c: the stereo render window is a shield-level window on the
    // compositor. macOS window-management gestures (Mission Control, "show
    // desktop", a Spaces switch) can push it out of the front z-order WITHOUT
    // firing a display-reconfig event — leaving the compositor's bare desktop
    // showing in the glasses until a reconnect. This timer + the active-Space
    // observer re-assert the window to the front (without stealing key focus) so
    // it self-recovers. Started when the render window is built, stopped on teardown.
    private var renderWindowGuardTimer: Timer?
    private var activeSpaceObserver: NSObjectProtocol?
    // Beta 5.0a Task W — sleep/wake observer tokens. Both open wake-path bugs
    // are "broke after being idle overnight," so these lines (with wall-clock
    // timestamps) are what let the next session line a failure up against a
    // real sleep/wake event.
    private var powerObservers: [NSObjectProtocol] = []

    // POC 4J-2b: true while OUR own display-origin transaction (park / restore)
    // is settling. CGCompleteDisplayConfiguration emits .moved events for the
    // displays we just placed; without this latch the reconfig callback would
    // misread them as the user rearranging monitors in System Settings and
    // re-save. Cleared on a settle timer, mirroring guardianInFlight.
    private var originWriteInFlight = false
    // Convergence backstop: if the park transaction keeps failing WITH saved
    // desktop origins applied (a stale origin macOS won't accept), drop the
    // saved origins after this many attempts and park fresh so attach can't
    // loop forever over a bad restore.
    private var parkAttempts = 0
    private let parkAttemptsMax = 3

    // Not-before gate for topology steps past creation. Creating a virtual
    // display fires reconfig events that re-enter attach within
    // milliseconds — before WindowServer has fully registered the display.
    // Configuring its origin in that window fails with rc=1001 (wear test
    // 2026-07-07: park ran 1 ms after content creation because a queued
    // reconfig event raced the settle timer). Each topology step pushes
    // the gate forward; a scheduled recheck re-enters after it opens.
    private var topologyStepNotBefore: CFAbsoluteTime = 0

    // The borderless stereo render window on the compositor virtual display.
    // The storyboard's original titled window is orderOut'd at launch and
    // never re-shown; its contentViewController gets re-parented onto this
    // window once the mirror path is live.
    private var renderWindow: KeyableBorderlessWindow?

    // The GameViewController migrates between windows during the app's
    // lifecycle (storyboard window at launch → renderWindow once the
    // mirror path is live → back on disconnect), so any code that needs it
    // must search all windows instead of guessing NSApp.windows.first —
    // that guess is what left the IMU unwired when attach won the race
    // against IMU init (audit bug C1, reproduced 2026-07-01).
    private var currentGameViewController: GameViewController? {
        for window in NSApp.windows {
            if let vc = window.contentViewController as? GameViewController {
                return vc
            }
        }
        return nil
    }

    // True while a background IMU-init attempt is in flight. The reconfig
    // callback fires many events per plug-in; we serialize attempts so we
    // don't kick off ten xreal_init calls in parallel.
    private var imuInitInFlight = false

    // Latch so we only fire the SBS engage FFI once per app session
    // (or until reset on disconnect). The Rust call blocks ~250ms and
    // causes a flurry of display reconfig events; multiple parallel
    // calls would be wasteful and could confuse the EDID handshake.
    private var sbsEngaged = false

    // Counter for delayed IMU-init retries. When the user plugs in the
    // glasses while the app is already running, the macOS display side
    // can be visible before the HID side has finished enumerating —
    // tryInit will then fail with `glassesNotFound` and there'll be no
    // further reconfig events to retrigger it. A short retry loop
    // covers that window.
    private var imuRetryCount = 0
    private let imuRetryMax = 10
    private let imuRetryInterval: TimeInterval = 0.5

    func applicationWillFinishLaunching(_ notification: Notification) {
        // POC 4J-3a: run as a menu-bar agent — no Dock icon, no app-switcher
        // entry (the LSUIElement behavior). Set at runtime in willFinishLaunching
        // (before the Dock would show an icon) so no edit to the generated
        // Info.plist build settings is needed. The menu-bar status item is the
        // app's face from here on.
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Beta 5.0a — bring up the logger FIRST: restore the persisted verbosity
        // (or the build default — debug in Debug, info in Release, Task C), open
        // the file sink, and write the dated header. Everything below is then
        // captured to the file with wall-clock timestamps.
        Log.bootstrap()
        // Diagnostic: disable stdout buffering so prints flush immediately.
        // When Xcode runs the app, stdout can be block-buffered, hiding
        // streaming output behind a multi-KB flush threshold.
        setbuf(stdout, nil)
        Log.info(.system, "applicationDidFinishLaunching")

        // POC 4J-3a: the command layer — every input surface (global hotkeys,
        // in-app keys, menu-bar items) dispatches into this one place.
        commands = AppCommands(app: self)

        // POC 4J-1/4J-3a: route global hotkeys through the command layer. The
        // tap itself is started later, once the mirror path is live (see
        // buildRenderWindow). Move Mode's captured mouse/scroll/plain-key input
        // routes through the same command layer.
        eventTap.hotkeyHandler = { [weak self] action in
            self?.handleGlobalHotkey(action)
        }
        eventTap.moveDeltaHandler = { [weak self] dx, dy in
            guard let self else { return }
            let k = self.moveModeSensitivity
            // Pointer: +x right, +y DOWN (screen space). Wall: +y UP → negate.
            self.commands.moveSelected(dx: Float(dx) * k, dy: Float(-dy) * k)
        }
        eventTap.scrollHandler = { [weak self] delta in
            guard let self else { return }
            let clamped = max(-3.0, min(3.0, delta))
            self.commands.resizeSelectedContinuous(Float(1.0 + clamped * 0.03))
        }
        // BETA 5.2a: Shift+scroll in Move Mode drives per-monitor distance.
        eventTap.depthScrollHandler = { [weak self] delta in
            self?.commands.changeDepthContinuous(delta)
        }
        eventTap.moveModeKeyHandler = { [weak self] key in
            self?.handleMoveModeKey(key)
        }
        // Beta 5.2y — gaze zoom ("magnifier"): trackpad pinch is the primary
        // driver; ⌘⌥Z held is the guaranteed fallback. Both route straight to
        // the renderer (drift-free, transient — no persisted runtime state).
        eventTap.pinchHandler = { [weak self] mag in
            self?.activeRenderer?.zoomPinch(magnification: mag)
        }
        eventTap.zoomKeyHandler = { [weak self] down in
            self?.activeRenderer?.zoomKeyHold(down)
        }
        // Real pinch source: NSEvent magnify monitors (the CGEventTap can't see
        // gesture events). Global catches pinches while another app is focused
        // (the normal AR case); local catches them when our window is key.
        pinchGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .magnify) { [weak self] event in
            self?.handleZoomPinch(event)
        }
        pinchLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .magnify) { [weak self] event in
            self?.handleZoomPinch(event)
            return event   // observe only — don't swallow
        }

        // POC 4J-3a: the menu-bar status item — the daily surface. Present from
        // launch (LSUIElement app, no Dock icon); its state live-updates as the
        // attach state machine changes (see refreshMenuState()).
        menuBar = MenuBarController(commands: commands, app: self)

        // Beta 5.0a Task W — instrument the wake path (info level, timestamped).
        registerPowerNotifications()

        // 2026-11-02 Air SBS-drop hunt — environment, macOS system-log stream,
        // memory/thermal/power watch, and hardware snapshots (Diagnostics.swift).
        Diagnostics.start()

        // POC 4J-2: load the saved arrangement (or fall back to a default
        // side-by-side layout) BEFORE attach so the virtual-display count and
        // per-monitor resolutions are known when creation begins. The count is
        // capped at what SCK routing supports (maxMonitors).
        layouts = layoutStore.load()

        // "Restore last layout on connect" (Settings, default on) gates whether
        // the saved arrangement is applied at launch.
        let savedOnDisk = arrangementStore.load()
        let loaded = restoreOnConnect ? savedOnDisk : nil

        // POC 4J-3b (Task 3) — first run = nothing saved on disk AND onboarding
        // not completed. Auto-create just Monitor 1 and show the welcome flow;
        // otherwise honour the saved/target count.
        let isFirstRun = (savedOnDisk == nil) && !firstRunComplete
        let count = isFirstRun ? 1
            : min(maxMonitors, max(1, loaded?.monitorCount ?? defaultMonitorCount))
        targetMonitorCount = count
        arrangement = normalizedArrangement(loaded, count: count)
        Log.info(.config, "target monitor count = \(targetMonitorCount) " +
            "(firstRun=\(isFirstRun) restoreOnConnect=\(restoreOnConnect))")
        pendingFirstRun = isFirstRun

        // FIX-1 Step 1 — baseline fingerprint of every display at launch,
        // before any guardian/attach activity touches the arrangement.
        logDisplayInventory(context: "launch")

        // PACE-1 companion: MTKView paces to the MAIN display's refresh, so
        // the LG silently reverting to 50 Hz puts a 33 ms hitch on the
        // glasses 10×/s (AV-6). Detect and restore 60 Hz at launch.
        enforceMainDisplaySixtyHz()

        // Hide the macOS menu bar and Dock while this app is foregrounded.
        // `.hideMenuBar` requires `.hideDock` to be set in the same options
        // set — passing it alone throws NSInvalidArgumentException. Both
        // bars return automatically when the app loses focus or quits.
        NSApplication.shared.presentationOptions = [.hideMenuBar, .hideDock]

        // Hide the storyboard's default titled window immediately. POC 4H
        // builds its own KeyableBorderlessWindow on the captured display
        // after capture succeeds, and the GameViewController gets
        // re-hosted on that window. Leaving the storyboard window visible
        // would flash a 480×270 titled window on the main display for the
        // ~1–2 s between launch and capture.
        if let storyboardWindow = NSApp.windows.first {
            // Touch the contentView so viewDidLoad on GameViewController
            // fires (the Renderer + MTKView need to be alive before
            // attach() tries to wire SCKit into them).
            _ = storyboardWindow.contentView
            storyboardWindow.orderOut(nil)
        }

        // Kick off the first IMU init attempt. If the glasses are already
        // plugged in this will succeed immediately; if they're not, the
        // display reconfig callback will retry on the next add event.
        tryInitializeIMU()

        // POC 4F — listen for display add/remove/reconfigure events so we
        // can react when the glasses appear (SBS engaging takes 500-1500
        // ms after the HID command is issued). The initial sweep below
        // covers the case where the glasses were already in SBS at launch.
        CGDisplayRegisterReconfigurationCallback(displayReconfigCallback, nil)
        Log.info(.attach, "registered display reconfig callback")
        attachToGlasses()

        // POC 4J-3b (Task 3) — show onboarding after everything else is wired.
        if pendingFirstRun {
            showFirstRunWindow()
        }
    }

    /// Beta 5.2y — forward a trackpad pinch to gaze zoom ONLY when the gate
    /// modifier (⌥ Option) is held. Plain pinches stay owned by whatever app is
    /// focused, so we never double-fire on a pinch meant for Preview/Safari/etc.
    private func handleZoomPinch(_ event: NSEvent) {
        guard event.modifierFlags.contains(.option) else { return }
        activeRenderer?.zoomPinch(magnification: Double(event.magnification))
    }

    func applicationWillTerminate(_ notification: Notification) {
        terminating = true
        closeRebuildCover()
        if let m = pinchGlobalMonitor { NSEvent.removeMonitor(m); pinchGlobalMonitor = nil }
        if let m = pinchLocalMonitor { NSEvent.removeMonitor(m); pinchLocalMonitor = nil }
        teardownMirrorArchitecture(reason: "applicationWillTerminate")
        // Hand the glasses back in plain 2D — left in SBS they show a squashed
        // double-wide desktop until replugged. Blocks ~250 ms; fine at quit,
        // and the run-loop pump below absorbs the resulting reconfig.
        if let imu, sbsEngaged {
            do {
                try imu.setDisplayMode(.mode2D)
                Log.info(.attach, tag: "teardown", "glasses restored to 2D")
            } catch {
                Log.info(.attach, tag: "teardown", "restore 2D FAILED — error=\(error)")
            }
        }
        // The 26.5 scramble replay fires on our OWN teardown too (probe
        // extra finding 1 — the glasses re-mirrored the LG right after the
        // probe-7 app quit). Pump the run loop briefly so WindowServer's
        // post-teardown reconfig lands, then run one final guardian pass so
        // the user's real displays are left exactly as before launch.
        let deadline = Date(timeIntervalSinceNow: 1.2)
        while Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
        }
        guardianInFlight = false
        let fixed = normalizeDisplayConfigurationIfNeeded()
        Log.info(.attach, tag: "teardown", "final normalization pass ran (submittedFix=\(fixed)) — exiting")
    }

    // MARK: - Screen capture (POC 4B, retargeted at the content virtual in 4I)

    /// Wire one SCK stream per content virtual display into the renderer.
    /// Called from the attach state machine once the whole topology chain
    /// (virtuals + parking + mirror + render window) is up — probe 4 rule:
    /// all topology work strictly before any capture.
    private func startContentCaptures() {
        // Self-limiting: only starts streams for monitors that don't yet have one.
        // Safe to call repeatedly — the first attach starts all of them; a
        // menu-bar "Add Monitor" or a source switch starts just the new one.
        for m in contentMonitors where m.capture == nil {
            startCapture(for: m)
        }
    }

    /// Wire ONE SCK stream into the renderer for a single content monitor. The
    /// capture TARGET depends on the monitor's source: `.own` captures its own
    /// content virtual display at native pixels (scale 2, 4I-proven for sharp
    /// text); `.mirror` captures the chosen REAL display at logical points
    /// (scale 1 — real sources are already high-res, and 2× a 4K source would be
    /// an 8K stream). A mirror source that's gone offline auto-reverts to own.
    private func startCapture(for m: ContentMonitor) {
        guard let renderer = currentGameViewController?.renderer else {
            Log.info(.capture, "skipped — renderer not available")
            return
        }
        let index = m.index
        let label: String
        let displayID: CGDirectDisplayID
        let scale: Int
        switch m.source {
        case .own:
            guard let vd = m.virtualDisplay else {
                Log.info(.capture, "[Monitor \(index)] skipped — own monitor has no virtual display yet")
                return
            }
            label = "Monitor \(index)"
            displayID = vd.displayID
            // 4J-3e follow-up: an own display normally captures at 2× (native
            // HiDPI, sharp text). But a large preset — esp. 5120×1440 in PORTRAIT
            // (→ 1440×5120, a 2880×10240 backing) — makes a 2× stream exceed
            // ScreenCaptureKit's max dimension → "Start stream failed", leaving the
            // monitor on the fallback image (wear-test 2026-07-09). Drop to 1× when
            // the 2× backing would cross maxCaptureBackingDimension so the stream
            // stays valid; smaller presets keep 2×.
            let (wPts, hPts) = physicalPoints(forIndex: index)
            if max(wPts, hPts) * contentCaptureScale > maxCaptureBackingDimension {
                scale = 1
                Log.info(.capture, "[Monitor \(index)] large display \(wPts)×\(hPts) pts — " +
                    "capturing at 1× (2× backing would exceed \(maxCaptureBackingDimension) px)")
            } else {
                scale = contentCaptureScale
            }
        case .mirror(let fp):
            guard let realID = resolveFingerprint(fp) else {
                Log.info(.capture, "[Monitor \(index)] mirror source " +
                    "(vendor=\(fp.vendor) model=\(fp.model)) not online — reverting to own")
                revertMonitorToOwn(index: index, reason: "mirror source offline at capture")
                return
            }
            label = "Monitor \(index) (mirror id=\(realID))"
            displayID = realID
            scale = 1
        }
        do {
            let capture = try ScreenCapture(device: renderer.device)
            m.capture = capture
            // POC 4J-3f (B): if this monitor is the one being rebuilt behind the
            // "Adjusting resolution…" cover, end the cover on its FIRST captured
            // frame — i.e. exactly when the correct content is on screen, not on a
            // fixed timer. Fires once, on the main queue.
            if coverEndMonitorIndex == index {
                capture.onFirstFrame = { [weak self] in
                    guard let self else { return }
                    guard self.coverEndMonitorIndex == index else { return }
                    self.coverEndMonitorIndex = nil
                    self.activeRenderer?.hideAdjustingResolution()
                    Log.info(.config, "monitor #\(index) first frame after resolution rebuild — ending wait cover")
                }
            }
            renderer.attachCapture(capture, toMonitorIndex: index)
            // start() is async (TCC checks, SCK enumeration). On failure the
            // renderer keeps the POC 4A test image for that monitor — the app
            // stays functional.
            Task {
                do {
                    try await capture.start(contentDisplayID: displayID,
                                            captureScale: scale, label: label)
                } catch {
                    Log.info(.capture, "[\(label)] SCK start FAILED: \(error.localizedDescription)")
                }
            }
            Log.info(.capture, "[\(label)] SCK start dispatched — target display id=\(displayID) scale=\(scale)")
        } catch {
            Log.info(.capture, "[\(label)] SCK init FAILED: \(error.localizedDescription)")
        }
    }

    // MARK: - POC 4J-2 arrangement (world-side layout persistence)

    /// Build a default side-by-side layout for `count` monitors: monitor 1
    /// centered on the wall, the rest fanned right/left in index order, all at
    /// the same fixed depth with a small gap (plan's design feedback).
    private func defaultArrangement(count: Int) -> Arrangement {
        let aspect = Float(defaultMonitorWidthPoints) / Float(defaultMonitorHeightPoints)
        let widthM = monitorBaseHeightMeters * aspect     // at scale 1.0
        let gap: Float = 0.12
        let span = widthM + gap
        var monitors: [MonitorConfig] = []
        for i in 1...count {
            // slot: 1→0 (center), 2→+1, 3→−1, 4→+2, 5→−2, …
            let slot: Int
            if i == 1 { slot = 0 }
            else if i % 2 == 0 { slot = i / 2 } else { slot = -(i / 2) }
            monitors.append(MonitorConfig(
                index: i, serial: contentSerial(forIndex: i),
                widthPoints: defaultMonitorWidthPoints, heightPoints: defaultMonitorHeightPoints,
                x: Float(slot) * span, y: 0, z: wallDepth, scale: 1.0))
        }
        return Arrangement(version: Arrangement.currentVersion, monitorCount: count,
                           billboardYawOnly: true, monitors: monitors,
                           distanceKeepsApparentSize: false)
    }

    /// Reconcile a loaded arrangement (possibly nil, or with a different count)
    /// down to exactly `count` monitors, filling any gaps from the default
    /// layout. Guarantees `arrangement.monitors` covers indices 1…count.
    private func normalizedArrangement(_ base: Arrangement?, count: Int) -> Arrangement {
        let def = defaultArrangement(count: count)
        guard let base else { return def }
        var monitors: [MonitorConfig] = []
        for i in 1...count {
            // Preserve the whole MonitorConfig (incl. the 4J-2b macOS desktop
            // origin) when the identity is known; fall back to the default
            // (unparked → nil origin) for a monitor that's new this launch.
            monitors.append(base.monitors.first { $0.index == i } ?? def.monitors[i - 1])
        }
        return Arrangement(version: Arrangement.currentVersion, monitorCount: count,
                           billboardYawOnly: base.billboardYawOnly, monitors: monitors,
                           compositorOriginX: base.compositorOriginX,
                           compositorOriginY: base.compositorOriginY,
                           distanceKeepsApparentSize: base.distanceKeepsApparentSize)
    }

    /// Apply the arrangement to the renderer's monitor quads. Aspect comes
    /// from each monitor's resolution; position/scale from the saved layout;
    /// billboard mode is global. Wires the change callback so subsequent
    /// nudges/resizes/toggles persist (debounced).
    private func configureRendererMonitors() {
        guard let renderer = currentGameViewController?.renderer else { return }
        let specs: [(index: Int, aspect: Float, position: SIMD3<Float>, scale: Float, roll: Float, curvature: Float)] =
            contentMonitors.map { m in
                let index = m.index
                let cfg = arrangement.monitors.first { $0.index == index }
                return (index: index,
                        aspect: monitorAspect(index: index, source: m.source),
                        position: SIMD3<Float>(cfg?.x ?? 0, cfg?.y ?? 0, cfg?.z ?? wallDepth),
                        scale: cfg?.scale ?? 1.0,
                        roll: cfg?.rollDegrees ?? 0,
                        curvature: cfg?.curvature ?? 0)
            }
        renderer.setMonitors(specs)
        renderer.billboardMode = arrangement.billboardYawOnly ? .yawOnly : .full
        // BETA 5.2a: restore the global apparent-size mode (pre-v6 file / unset →
        // natural pure depth, the wear-test default).
        renderer.distanceKeepsApparentSize = arrangement.distanceKeepsApparentSize ?? false
        renderer.zoomMode = gazeZoomMode        // BETA 5.2y — apply persisted feel
        renderer.selectMonitor(1)
        renderer.onArrangementChanged = { [weak self] in self?.scheduleArrangementSave() }
        rendererConfigured = true
        Log.info(.config, "renderer configured with \(specs.count) monitor(s), " +
            "billboard=\(arrangement.billboardYawOnly ? "yawOnly" : "full")")
    }

    /// Build a fresh Arrangement from the renderer's live state + the displays'
    /// identities, carrying the macOS desktop origins + resolutions through from
    /// the current `arrangement`. nil if the renderer isn't up. Used both for the
    /// debounced save and for capturing the current layout into a slot.
    private func rebuildArrangementFromRenderer() -> Arrangement? {
        guard let renderer = currentGameViewController?.renderer else { return nil }
        let snapshot = renderer.arrangementSnapshot()
        var monitors: [MonitorConfig] = []
        for m in contentMonitors {
            let index = m.index
            let snap = snapshot.first { $0.index == index }
            let base = arrangement.monitors.first { $0.index == index }
            let pos = snap?.position
            let (mv, mm, ms) = mirrorFields(for: m.source)
            // Pre-resolve each field into a typed local — one giant MonitorConfig
            // literal with this many ?? chains blows the SwiftUI/Swift type-checker
            // budget (build 2026-07-09).
            let wPts: Int = base?.widthPoints ?? defaultMonitorWidthPoints
            let hPts: Int = base?.heightPoints ?? defaultMonitorHeightPoints
            let px: Float = pos?.x ?? base?.x ?? 0
            let py: Float = pos?.y ?? base?.y ?? 0
            let pz: Float = pos?.z ?? base?.z ?? wallDepth
            let sc: Float = snap?.scale ?? base?.scale ?? 1.0
            // 4J-2b: WORLD-side save — carry the macOS desktop origin through
            // untouched (a mirror monitor owns no desktop rect → nil).
            let ox: Int? = m.isOwn ? base?.macOSOriginX : nil
            let oy: Int? = m.isOwn ? base?.macOSOriginY : nil
            // 4J-3d/e: roll + curvature are live renderer values (snapshot);
            // portrait is a display-level flag owned by the arrangement.
            let rollD: Float = snap?.roll ?? base?.rollDegrees ?? 0
            let curv: Float = snap?.curvature ?? base?.curvature ?? 0
            monitors.append(MonitorConfig(
                index: index, serial: contentSerial(forIndex: index),
                widthPoints: wPts, heightPoints: hPts,
                x: px, y: py, z: pz, scale: sc,
                macOSOriginX: ox, macOSOriginY: oy,
                mirrorVendor: mv, mirrorModel: mm, mirrorSerial: ms,
                rollDegrees: rollD, curvature: curv, portrait: base?.portrait))
        }
        return Arrangement(version: Arrangement.currentVersion,
            monitorCount: monitors.count, billboardYawOnly: renderer.isBillboardYawOnly,
            monitors: monitors,
            compositorOriginX: arrangement.compositorOriginX,
            compositorOriginY: arrangement.compositorOriginY,
            distanceKeepsApparentSize: renderer.distanceKeepsApparentSize)
    }

    /// Rebuild `arrangement` from the renderer's live state + the displays'
    /// identities and save it (debounced). Invoked on every persistable change.
    private func scheduleArrangementSave() {
        guard let a = rebuildArrangementFromRenderer() else { return }
        arrangement = a
        arrangementStore.save(arrangement)
    }

    /// Force an immediate write of the current arrangement (teardown/quit) so
    /// a pending debounce timer can't drop the user's last change.
    private func flushArrangement() {
        if let arrangement { arrangementStore.flush(arrangement) }
    }

    // POC 4H — must be false. The storyboard window is orderOut'd in
    // applicationDidFinishLaunching, so AppKit immediately sees "last
    // window closed" and would terminate the app ~40ms after launch,
    // before the IMU init / SBS engage / capture flow ever runs
    // (verified empirically 2026-07-01). Quit still works: Esc calls
    // NSApp.terminate directly in GameViewController.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    // MARK: - IMU lifecycle (POC 3A / 4F)

    /// Initialize the IMU (HID side). On success, immediately fire the
    /// SBS engage FFI — we know the glasses are physically connected
    /// because xreal_init opened their HID handle, so it's safe to send
    /// the MCU command without first identifying which CG display ID
    /// they correspond to. The resulting EDID change triggers a reconfig
    /// callback, after which `attachToGlasses()` can find the 3840×1080
    /// display, capture it, and bring up the borderless window. On
    /// failure, schedule a delayed retry — the HID side can lag the
    /// display side by a few hundred ms on plug-in.
    private func tryInitializeIMU() {
        guard imu == nil else {
            Log.info(.attach, "tryInit: skipped (imu already initialized)")
            return
        }
        guard !imuInitInFlight else {
            Log.info(.attach, "tryInit: skipped (init already in flight)")
            return
        }
        Log.info(.attach, "tryInit: dispatching XrealIMU() to ffi thread (attempt #\(imuRetryCount + 1))")
        imuInitInFlight = true
        ffiThread.async { [weak self] in
            let initStart = CFAbsoluteTimeGetCurrent()
            let newIMU: XrealIMU
            do {
                newIMU = try XrealIMU()
            } catch {
                let dt = CFAbsoluteTimeGetCurrent() - initStart
                Log.info(.attach, String(format: "tryInit: XrealIMU() FAILED after %.3fs — error=\(error)", dt))
                DispatchQueue.main.async {
                    self?.imuInitInFlight = false
                    self?.scheduleIMURetry()
                }
                return
            }
            let initDt = CFAbsoluteTimeGetCurrent() - initStart
            Log.info(.attach, String(format: "tryInit: XrealIMU() succeeded in %.3fs", initDt))

            DispatchQueue.main.async {
                guard let self = self else { return }
                self.imu = newIMU
                self.startTime = CFAbsoluteTimeGetCurrent()
                self.startIMUPolling()
                if let vc = self.currentGameViewController {
                    vc.renderer?.imu = newIMU
                    Log.info(.attach, "tryInit: published IMU on main, wired into renderer")
                } else {
                    Log.info(.attach, "tryInit: published IMU on main (no renderer view yet)")
                }
                self.imuInitInFlight = false
                self.imuRetryCount = 0
                // Fire SBS engage now that we know the glasses are present.
                // We don't need to wait for attach to identify the right
                // CG display — IMU success is itself the signal.
                self.engageSBSIfReady()
                // Also re-run attach in case glasses are already in SBS
                // (e.g. saved state from prior session).
                self.attachToGlasses()
            }
        }
    }

    private func scheduleIMURetry() {
        guard imu == nil else { return }
        guard imuRetryCount < imuRetryMax else {
            Log.info(.attach, "tryInit: retry budget exhausted (\(imuRetryCount) attempts) — giving up until next reconfig event")
            return
        }
        imuRetryCount += 1
        Log.info(.attach, "tryInit: scheduling retry #\(imuRetryCount) in \(imuRetryInterval)s")
        DispatchQueue.main.asyncAfter(deadline: .now() + imuRetryInterval) { [weak self] in
            guard let self = self, self.imu == nil else { return }
            self.tryInitializeIMU()
        }
    }

    /// Idempotent SBS engage. Issues the HID MCU command on a background
    /// queue (blocks ~250ms in Rust). Latched via `sbsEngaged` so a flurry
    /// of reconfig events doesn't fire it repeatedly.
    private func engageSBSIfReady() {
        guard !sbsEngaged else {
            Log.info(.attach, "engageSBS: skipped (already engaged this session)")
            return
        }
        guard let imu = imu else {
            Log.info(.attach, "engageSBS: deferred (IMU not yet initialized) — will retry when IMU comes up")
            return
        }
        sbsEngaged = true
        Log.info(.attach, "engageSBS: dispatching xreal_set_display_mode(SBS) to background")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let start = CFAbsoluteTimeGetCurrent()
            do {
                try imu.setDisplayMode(.modeSBS3D)
                let dt = CFAbsoluteTimeGetCurrent() - start
                Log.info(.attach, String(format: "engageSBS: returned OK in %.3fs (OLED will switch in ~500-1500ms)", dt))
                Diagnostics.snapshot(reason: "4s after SBS engage", after: 4)
            } catch {
                let dt = CFAbsoluteTimeGetCurrent() - start
                Log.info(.attach, String(format: "engageSBS: FAILED after %.3fs — error=\(error)", dt))
                DispatchQueue.main.async { self?.sbsEngaged = false }
            }
        }
    }

    private func startIMUPolling() {
        pollTimer?.invalidate()
        let t = Timer.scheduledTimer(
            timeInterval: 0.1,
            target: self,
            selector: #selector(pollIMU),
            userInfo: nil,
            repeats: true
        )
        pollTimer = t
        // Explicitly add to common modes so the timer fires regardless of
        // event-tracking / modal RunLoop modes.
        RunLoop.main.add(t, forMode: .common)
    }

    /// Tear down the IMU on disconnect so a reconnect can re-init cleanly.
    /// Setting `self.imu = nil` triggers XrealIMU.deinit, which calls
    /// xreal_shutdown — idempotent per the Rust header.
    private func teardownIMU() {
        Log.info(.attach, "teardownIMU: invoked (imu was \(imu != nil ? "set" : "nil"))")
        pollTimer?.invalidate()
        pollTimer = nil
        imu = nil
        imuRetryCount = 0
        // Drop the renderer's reference too so it doesn't hold the old IMU
        // alive through its weak/strong path and so polling stops cleanly.
        if let vc = currentGameViewController {
            vc.renderer?.imu = nil
        }
    }

    @objc private func pollIMU() {
        guard let imu = imu else { return }
        let t = CFAbsoluteTimeGetCurrent() - startTime
        let q = imu.latestQuaternion()
        let w = imu.latestAngularVelocity()

        if let q = q {
            var line = String(
                format: "t=%.1fs q=[%+.3f, %+.3f, %+.3f, %+.3f]",
                t, q.real, q.imag.x, q.imag.y, q.imag.z
            )
            if let w = w {
                line += String(format: " \u{03C9}=[%+.3f, %+.3f, %+.3f]", w.x, w.y, w.z)
            }
            Log.debug(.tracking, tag: "imu", line)
        } else {
            // Diagnostic: surface when latestQuaternion() returns nil (rc=-4).
            // Per xreal_imu.h, -4 means "no samples received yet" and should be
            // transient. Persistent nils indicate the IMU thread stalled.
            Log.debug(.tracking, tag: "imu", String(format: "t=%.1fs q=nil (rc=-4 no fresh sample)", t))
        }
    }

    // MARK: - Display detection (POC 4F enumeration helpers, retained)

    private struct GlassesCGInfo {
        let id: CGDirectDisplayID
        let width: Int
        let height: Int
        let isActive: Bool
    }

    /// CG-level enumeration of every online display. Unlike `NSScreen.screens`,
    /// this includes displays that are slaved as mirror destinations or are
    /// otherwise hidden from AppKit's screen list — and per POC 4H verification
    /// §6, `CGDisplayIsActive` is the right liveness check (the older
    /// per-display capture-state predicate has been deprecated since 10.9).
    private func enumerateCGDisplays() -> [GlassesCGInfo] {
        var count: UInt32 = 0
        var rc = CGGetOnlineDisplayList(0, nil, &count)
        guard rc == .success, count > 0 else {
            Log.info(.attach, "CGGetOnlineDisplayList (count) failed rc=\(rc.rawValue) count=\(count)")
            return []
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        rc = CGGetOnlineDisplayList(count, &ids, &count)
        guard rc == .success else {
            Log.info(.attach, "CGGetOnlineDisplayList (fill) failed rc=\(rc.rawValue)")
            return []
        }
        return ids.prefix(Int(count)).map { id in
            GlassesCGInfo(
                id: id,
                width: CGDisplayPixelsWide(id),
                height: CGDisplayPixelsHigh(id),
                isActive: CGDisplayIsActive(id) != 0
            )
        }
    }

    /// Find the glasses among the online displays by EDID fingerprint
    /// (vendor 13895 / model 12597), never by resolution. Resolution lies:
    /// a mirror-slave reports its master's mode, and CG mode queries return
    /// stale values after mirror transactions (probe extra finding 3). The
    /// fingerprint is stable across replug and the 2D↔SBS EDID switch
    /// (FIX1_NOTES). Width/height in the returned info are advisory only.
    private func findGlassesCGDisplay() -> GlassesCGInfo? {
        let displays = enumerateCGDisplays()
        for d in displays {
            Log.info(.attach, "CG display id=\(d.id) \(d.width)x\(d.height) active=\(d.isActive)")
        }
        return displays.first { isGlassesDisplay($0.id) }
    }

    // MARK: - FIX-1 display-arrangement guardian

    // True while a guardian-submitted configuration change is settling.
    // CGCompleteDisplayConfiguration fires the reconfig callback for our
    // own changes; without this flag the guardian would re-enter on its
    // own events. Cleared on a timer (one transaction emits many events,
    // so there is no single "last" callback to clear it on), followed by
    // one attachToGlasses re-check of the settled state.
    private var guardianInFlight = false
    private let guardianSettleDelay: TimeInterval = 1.0

    // The glasses' EDID fingerprint, observed stable across replug and the
    // 2D↔SBS mode switch (FIX1_NOTES, 2026-07-06). Used where resolution
    // can't identify the glasses — a display slaved as a mirror reports
    // the mirror master's mode, not its own.
    private let glassesVendorNumber: UInt32 = 13895
    private let glassesModelNumber: UInt32 = 12597

    private func isGlassesDisplay(_ id: CGDirectDisplayID) -> Bool {
        CGDisplayVendorNumber(id) == glassesVendorNumber
            && CGDisplayModelNumber(id) == glassesModelNumber
    }

    /// One of the two virtual displays this app creates ("Xreal Compositor"
    /// / "Xreal Monitor 1"). Fingerprinted by our vendor ID rather than the
    /// live CGVirtualDisplay refs so the check also works mid-transaction,
    /// when CG queries can be stale (probe extra finding 3).
    private func isOwnVirtualDisplay(_ id: CGDirectDisplayID) -> Bool {
        CGDisplayVendorNumber(id) == virtualVendorID
    }

    /// The display's factory-default desktop mode (kDisplayModeDefaultFlag
    /// in the mode's I/O Kit flags), used to restore a real monitor after
    /// macOS mirrored it to the glasses and left it in the glasses' mode.
    private func defaultDisplayMode(for id: CGDirectDisplayID) -> CGDisplayMode? {
        guard let modes = CGDisplayCopyAllDisplayModes(id, nil) as? [CGDisplayMode] else {
            return nil
        }
        return modes.first { $0.ioFlags & UInt32(kDisplayModeDefaultFlag) != 0 }
    }

    /// Real displays stuck in the glasses' SBS pixel format (3840×1080)
    /// when that isn't their default mode — the residue of a dissolved
    /// "monitor mirrors the glasses" set (observed 2026-07-06: breaking
    /// the mirror does NOT restore the slave's own mode; the Samsung kept
    /// running at 3840×1080 and showed a squished SBS-looking desktop).
    /// The pixel-dimension match makes this safe for the LG's scaled
    /// HiDPI modes (3840×2160 pixels regardless of the point size), and a
    /// hypothetical native-3840×1080 ultrawide would have it as its
    /// default mode and be skipped.
    private func staleMirrorModeDisplays(
        in displays: [GlassesCGInfo]
    ) -> [(display: GlassesCGInfo, defaultMode: CGDisplayMode)] {
        displays.compactMap { d in
            // Skip our own virtuals too: the compositor is a REAL
            // 3840×1080 display — exactly the pixel signature this check
            // hunts — and must never be "healed" to another mode.
            guard !isGlassesDisplay(d.id), !isOwnVirtualDisplay(d.id),
                  let current = CGDisplayCopyDisplayMode(d.id),
                  current.pixelWidth == 3840, current.pixelHeight == 1080,
                  let def = defaultDisplayMode(for: d.id),
                  def.ioDisplayModeID != current.ioDisplayModeID
            else { return nil }
            return (d, def)
        }
    }

    /// FIX-1 Step 1 — print every online display's identity fingerprint so
    /// the log shows whether the glasses' UUID/vendor/model stay stable
    /// across unplug/replug and SBS cycles (the "shifting identity"
    /// hypothesis for why macOS forgets the arrangement).
    private func logDisplayInventory(context: String) {
        var count: UInt32 = 0
        var rc = CGGetOnlineDisplayList(0, nil, &count)
        guard rc == .success, count > 0 else { return }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        rc = CGGetOnlineDisplayList(count, &ids, &count)
        guard rc == .success else { return }
        for id in ids.prefix(Int(count)) {
            let uuid: String
            if let cfUUID = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() {
                uuid = CFUUIDCreateString(nil, cfUUID) as String
            } else {
                uuid = "(nil)"
            }
            // 2026-11-02: + current mode (refresh, backing pixels, IO flags),
            // builtin/asleep/mirror-set and desktop origin, to compare the
            // Air's glasses link against the Studio's.
            let b = CGDisplayBounds(id)
            let mode = CGDisplayCopyDisplayMode(id).map {
                String(format: "mode=%ldx%ld@%.2fHz px=%ldx%ld io=0x%x",
                       $0.width, $0.height, $0.refreshRate, $0.pixelWidth, $0.pixelHeight, $0.ioFlags)
            } ?? "mode=nil"
            Log.info(.topology, tag: "guardian", "[inventory:\(context)] id=\(id) uuid=\(uuid) " +
                "vendor=\(CGDisplayVendorNumber(id)) model=\(CGDisplayModelNumber(id)) " +
                "serial=\(CGDisplaySerialNumber(id)) " +
                "\(CGDisplayPixelsWide(id))x\(CGDisplayPixelsHigh(id)) " +
                "main=\(CGDisplayIsMain(id)) mirrors=\(CGDisplayMirrorsDisplay(id)) " +
                "active=\(CGDisplayIsActive(id)) builtin=\(CGDisplayIsBuiltin(id)) " +
                "asleep=\(CGDisplayIsAsleep(id)) inMirrorSet=\(CGDisplayIsInMirrorSet(id)) " +
                "origin=(\(Int(b.origin.x)),\(Int(b.origin.y))) \(mode)")
        }
    }

    /// FIX-1 Step 2 — normalize the display arrangement before capture, in
    /// ONE CGBeginDisplayConfiguration/CGCompleteDisplayConfiguration
    /// transaction, persisted with `.permanently` so the correction
    /// overwrites the scrambled per-topology preference macOS keeps
    /// restoring:
    ///
    ///  1. Dissolve every mirror set. Both scramble directions land here
    ///     (glasses mirroring a monitor, or a monitor mirroring the
    ///     glasses — either way one display is a mirror slave). We dissolve
    ///     ALL sets, not just glasses-involved ones, because a glasses
    ///     display slaved as a mirror reports the *master's* resolution
    ///     (observed 2026-07-01: glasses mirroring the LG 4K enumerate as
    ///     3840×2160 inactive) and therefore can't be identified until the
    ///     set is dissolved. Mirroring is never intentional on this
    ///     dev machine.
    ///  2. Ensure the user's intended main display is main: the current
    ///     main if it isn't the glasses, otherwise the largest non-glasses
    ///     active display, moved to origin (0,0).
    ///  3. Park the glasses as an extended display to the right of all
    ///     real displays so the cursor path is predictable until POC 4H
    ///     capture removes them from the arrangement.
    ///
    /// When the glasses are hidden inside a mirror set, one pass can't do
    /// steps 2–3 (the glasses aren't identifiable yet); that pass only
    /// dissolves mirrors, and the settle re-check runs the next pass on
    /// the un-mirrored state until nothing needs fixing.
    ///
    /// Returns true if attach must wait: either a change was submitted
    /// (reconfig + settle re-check will re-enter) or a previous change is
    /// still settling.
    private func normalizeDisplayConfigurationIfNeeded() -> Bool {
        guard !guardianInFlight else {
            Log.info(.topology, tag: "guardian", "guardian: own change still settling — deferring attach to re-check")
            return true
        }

        let displays = enumerateCGDisplays()
        let mirrorSlaves = displays.filter { d in
            let master = CGDisplayMirrorsDisplay(d.id)
            guard master != kCGNullDirectDisplay else { return false }
            // The glasses hardware-mirroring one of OUR virtuals is never a
            // scramble to dissolve: during creation 26.5 transiently hijacks
            // the glasses onto whatever virtual was just made (compositor or a
            // content display), and step 6 authoritatively (re)points them at
            // the compositor at the end of attach — with the self-heal block
            // re-asserting it if anything scrambles it later. Matched by
            // FINGERPRINT (glasses ← vendor-0x5852), not by our live ref: a
            // second app instance has compositorDisplay == nil and would
            // otherwise dissolve the running instance's mirror (observed
            // 2026-07-07). Everything else (incl. a real monitor hijacked into
            // mirroring our virtuals — the Samsung, systematically) is dissolved.
            if isGlassesDisplay(d.id), isOwnVirtualDisplay(master) {
                return false
            }
            return true
        }
        let staleModes = staleMirrorModeDisplays(in: displays)
        let glasses = findGlassesCGDisplay() // nil while glasses are a mirror slave
        let glassesIsMain = glasses.map { CGDisplayIsMain($0.id) != 0 } ?? false
        let mainID = CGMainDisplayID()

        // POC 4J-3c (Feature A): the REAL displays (active, not glasses, not our
        // virtuals). With ≥1 real, main must be a REAL display (never the glasses,
        // never a virtual — a scramble replay could promote either). With ZERO
        // real displays (clamshell / everything unplugged) macOS promotes a
        // virtual to main; we make sure that's Xreal Monitor 1 so the desktop +
        // menu bar land in the glasses.
        let reals = displays.filter {
            $0.isActive && !isGlassesDisplay($0.id) && !isOwnVirtualDisplay($0.id)
        }
        let zeroReal = reals.isEmpty
        // Remember which real display is main so it can be restored when the real
        // displays return after a zero-real spell.
        if !zeroReal, !isGlassesDisplay(mainID), !isOwnVirtualDisplay(mainID) {
            lastRealMainFingerprint = DisplayFingerprint(displayID: mainID)
        }
        let intendedMainID: CGDirectDisplayID?
        let mainIsWrong: Bool
        if zeroReal {
            let intended = zeroRealIntendedMainID()   // Xreal Monitor 1's virtual
            intendedMainID = intended
            if let intended, mainID == intended {
                // Promotion took — reset the back-off so a later revert gets fresh
                // attempts, and don't re-fix.
                zeroRealPromoteAttempts = 0
                zeroRealPromoteSuspended = false
                mainIsWrong = false
            } else {
                // Only keep trying until the back-off suspends us (macOS reverts
                // main to the compositor otherwise — a ~1×/s livelock, 2026-07-09).
                mainIsWrong = intended != nil && !zeroRealPromoteSuspended
            }
        } else {
            mainIsWrong = isGlassesDisplay(mainID) || isOwnVirtualDisplay(mainID)
            let remembered = lastRealMainFingerprint.flatMap { fp in
                reals.first { DisplayFingerprint(displayID: $0.id) == fp }
            }
            intendedMainID = (remembered
                ?? reals.max { $0.width * $0.height < $1.width * $1.height })?.id
        }

        guard !mirrorSlaves.isEmpty || mainIsWrong || !staleModes.isEmpty else { return false }

        // Snapshot the scrambled state BEFORE fixing it — this is the
        // Step 1 evidence of what macOS restored on this plug-in.
        logDisplayInventory(context: "pre-normalize")
        Log.info(.topology, tag: "guardian", "guardian: fixing — mirrorSlaves=\(mirrorSlaves.map(\.id)) " +
            "staleModes=\(staleModes.map(\.display.id)) " +
            "mainIsWrong=\(mainIsWrong) glassesIsMain=\(glassesIsMain) " +
            "glassesID=\(glasses.map { String($0.id) } ?? "unidentified")")

        var configRef: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configRef) == .success, let config = configRef else {
            Log.info(.topology, tag: "guardian", "guardian: CGBeginDisplayConfiguration FAILED — leaving arrangement as-is")
            return false
        }

        for slave in mirrorSlaves {
            let rc = CGConfigureDisplayMirrorOfDisplay(config, slave.id, kCGNullDirectDisplay)
            Log.info(.topology, tag: "guardian", "guardian: un-mirror id=\(slave.id) rc=\(rc.rawValue)")
            // Breaking the mirror does not restore the slave's own video
            // mode — it stays in the master's mode (the Samsung was left
            // at the glasses' 3840×1080 after un-mirroring, 2026-07-06).
            // Restore the default mode in the same transaction. Skip the
            // glasses: their mode is EDID/SBS-controlled, not ours to set.
            if !isGlassesDisplay(slave.id), let def = defaultDisplayMode(for: slave.id) {
                let rcMode = CGConfigureDisplayWithDisplayMode(config, slave.id, def, nil)
                Log.info(.topology, tag: "guardian", "guardian: restore default mode id=\(slave.id) " +
                    "-> \(def.pixelWidth)x\(def.pixelHeight)@\(def.refreshRate) rc=\(rcMode.rawValue)")
            }
        }

        // Heal displays already left stale by an earlier dissolved mirror
        // (e.g. the state persisted from before this app launch).
        for (stale, def) in staleModes where !mirrorSlaves.contains(where: { $0.id == stale.id }) {
            let rc = CGConfigureDisplayWithDisplayMode(config, stale.id, def, nil)
            Log.info(.topology, tag: "guardian", "guardian: reset stale mirror-mode id=\(stale.id) " +
                "-> \(def.pixelWidth)x\(def.pixelHeight)@\(def.refreshRate) rc=\(rc.rawValue)")
        }

        if mainIsWrong, zeroReal {
            // Zero-real (clamshell): lay the content monitors CONTIGUOUSLY from
            // (0,0) so Monitor 1 is main (at the origin) AND the cursor can traverse
            // all of them, and shove the compositor to a far isolated corner so
            // macOS picks Monitor 1 as main (2026-07-09 wear-test: shoving the
            // compositor is what let Monitor 1 win). The glasses mirror the
            // compositor by ID (position-independent); the render window re-frames
            // on the guardian settle; the real-topology layout is restored by the
            // re-park when a display returns.
            zeroRealPromoteAttempts += 1
            var x: Int32 = 0
            for m in contentMonitors where m.virtualDisplay != nil {
                let vd = m.virtualDisplay!
                let rc = CGConfigureDisplayOrigin(config, vd.displayID, x, 0)
                Log.info(.topology, tag: "guardian", "guardian: zero-real content #\(m.index) -> (\(x),0) rc=\(rc.rawValue) " +
                    "(attempt \(zeroRealPromoteAttempts)/\(zeroRealPromoteMax))")
                x += Int32(CGDisplayPixelsWide(vd.displayID))
            }
            if let comp = compositorDisplay {
                let rcComp = CGConfigureDisplayOrigin(config, comp.displayID, 6000, 4000)
                Log.info(.topology, tag: "guardian", "guardian: zero-real compositor -> far corner (6000,4000) rc=\(rcComp.rawValue)")
            }
            // If macOS still reverts main to the compositor, stop after a few tries
            // (no livelock). Compositor stays main; the confinement fallback keeps
            // the cursor recoverable until a real display returns.
            if zeroRealPromoteAttempts >= zeroRealPromoteMax {
                zeroRealPromoteSuspended = true
                Log.info(.topology, tag: "guardian", "guardian: *** zero-real promotion did not stick after " +
                    "\(zeroRealPromoteMax) attempts — SUSPENDING to avoid a livelock. ***")
            }
        } else if mainIsWrong, let intendedMainID {
            // ≥1 real display: restore the intended (remembered/largest) real main.
            let rcMain = CGConfigureDisplayOrigin(config, intendedMainID, 0, 0)
            Log.info(.topology, tag: "guardian", "guardian: main -> id=\(intendedMainID) (largest/remembered real) rc=\(rcMain.rawValue)")
            if let glasses, glassesIsMain {
                // Right of ALL real displays: the sum of their widths is a
                // guaranteed-clear x even if their exact post-transaction origins
                // shift (CG places origins as close as possible without overlap).
                let rightEdge = reals.reduce(Int32(0)) { $0 + Int32($1.width) }
                let rcGlasses = CGConfigureDisplayOrigin(config, glasses.id, rightEdge, 0)
                Log.info(.topology, tag: "guardian", "guardian: glasses origin -> (\(rightEdge),0) rc=\(rcGlasses.rawValue)")
            }
        } else if mainIsWrong {
            Log.info(.topology, tag: "guardian", "guardian: main is wrong but no intended-main display found — skipping main fix")
        }

        guardianInFlight = true
        let rc = CGCompleteDisplayConfiguration(config, .permanently)
        Log.info(.topology, tag: "guardian", "guardian: CGCompleteDisplayConfiguration(.permanently) rc=\(rc.rawValue)")
        if rc != .success {
            guardianInFlight = false
            return false
        }
        // Our transaction's reconfig callbacks arrive over the next few
        // hundred ms; suppress guardian re-entry until they settle, then
        // re-run attach once against the settled state (this is also what
        // drives the second guardian pass in the mirrored-glasses case).
        DispatchQueue.main.asyncAfter(deadline: .now() + guardianSettleDelay) { [weak self] in
            guard let self = self else { return }
            self.guardianInFlight = false
            Log.info(.topology, tag: "guardian", "guardian: settle window over — re-checking arrangement")
            self.logDisplayInventory(context: "post-normalize")
            // A guardian fix can shift the global coordinate space (moving
            // main back to (0,0) re-bases every display's bounds), leaving
            // the render window's cached frame pointing at the wrong spot.
            self.repositionRenderWindowIfNeeded()
            self.attachToGlasses()
        }
        return true
    }

    // MARK: - POC 4I mirror-architecture attach flow

    /// Attach state machine for the mirror architecture. Replaces POC 4H's
    /// exclusive-capture flow — CGDisplayCapture is gone entirely (git
    /// history and POC4H_NOTES.md preserve it). Driven by app launch,
    /// reconfig callbacks, IMU-init completion, and its own settle timers;
    /// each call performs at most one step, strictly in this order (probe 4
    /// rule: ALL topology work before any capture):
    ///
    ///   0. FIX-1 guardian normalization (scramble-replay repair loop)
    ///   1. glasses online (vendor/model fingerprint) — else wait
    ///   2. SBS engaged (3840 px wide) — else engage and wait
    ///   3. create "Xreal Compositor" (3840×1080@60 LoDPI)
    ///   4. create "Xreal Monitor 1"  (5120×1440@60 HiDPI)
    ///   5. park both + un-hijack (post-creation normalization, .permanently)
    ///   6. glasses hardware-mirror the compositor (.forSession)
    ///   7. stereo render window on the compositor virtual
    ///   8. SCK capture of the content virtual at native pixels
    fileprivate func attachToGlasses() {
        if terminating { return }
        // Step 0 (FIX-1 guardian): undo macOS's scrambled per-topology
        // restore before anything else touches the displays. If a change
        // was submitted — or one is still settling — bail; the settle
        // re-check re-enters this function against a sane arrangement.
        if normalizeDisplayConfigurationIfNeeded() {
            return
        }
        guard let glasses = findGlassesCGDisplay() else {
            Log.info(.attach, "attach: no glasses online (fingerprint 13895/12597) — waiting")
            return
        }
        Log.info(.attach, "attach: glasses CG id=\(glasses.id) \(glasses.width)x\(glasses.height) active=\(glasses.isActive)")

        // Step 2: not yet SBS → engage; the EDID-change reconfig event
        // re-enters this function. Gated on compositorDisplay == nil: the
        // width check is ONLY meaningful before we start creating virtuals.
        // Once creation begins, 26.5 can transiently mirror-slave the glasses
        // onto a 2560px content display, making them read 2560 — which used to
        // wedge attach here forever (POC 4J-2). By that point SBS is already
        // engaged, so the gate is no longer needed.
        if compositorDisplay == nil && CGDisplayPixelsWide(glasses.id) != 3840 {
            // Already SBS, just in the HiDPI duplicate mode → fix the mode
            // instead of re-requesting an engage that's latched as done.
            if repairScaledSBSModeIfNeeded(glasses.id) {
                advanceTopologyGate(by: 1.0)
                return
            }
            Log.info(.attach, "attach: glasses at \(CGDisplayPixelsWide(glasses.id))px — requesting SBS engage")
            engageSBSIfReady()
            return
        }

        // Not-before gate: WindowServer needs time to register topology we
        // just changed (see topologyStepNotBefore doc). A recheck is always
        // scheduled past the gate, so bailing here never strands the flow.
        if CFAbsoluteTimeGetCurrent() < topologyStepNotBefore {
            return
        }

        // Steps 3/4: create the virtual displays, one per pass with a
        // settle delay — each creation fires reconfig events, and on 26.5
        // can hijack a real monitor into mirroring the new virtual (step 5
        // and the guardian both cure that).
        if compositorDisplay == nil {
            guard let vd = makeVirtualDisplay(
                name: "Xreal Compositor", productID: compositorProductID,
                serialNum: compositorSerialNum,
                widthPoints: 3840, heightPoints: 1080, hiDPI: false,
                sizeInMillimeters: CGSize(width: 895, height: 252)
            ) else {
                Log.info(.topology, "compositor virtual creation FAILED — stopping attach")
                return
            }
            compositorDisplay = vd
            Log.info(.topology, "compositor virtual created id=\(vd.displayID) (3840x1080@60 LoDPI)")
            advanceTopologyGate(by: 0.6)
            return
        }

        // Self-heal: an external actor can dissolve our mirror without any
        // display disappearing — a second app instance's guardian did
        // exactly that (2026-07-07), and a scramble replay could too. The
        // gate above keeps this from misfiring on stale reads during our
        // own mirror transaction's settle window.
        if mirrorConfigured, let comp = compositorDisplay,
           CGDisplayMirrorsDisplay(glasses.id) != comp.displayID {
            Log.info(.mirror, "mirror dissolved externally (glasses mirrors=" +
                "\(CGDisplayMirrorsDisplay(glasses.id)), expected \(comp.displayID)) — re-arming")
            mirrorConfigured = false
        }

        // Step 6 (moved ahead of content creation, 2026-11-02 Air incident):
        // glasses hardware-mirror the compositor AS SOON AS it exists.
        // WindowServer saves every intermediate display set to its persistent
        // store; mirroring only at the end left one "glasses NOT mirrored"
        // entry per creation step, and a later runtime remove / relaunch that
        // landed on one replayed it against us. Mirrored first, every set we
        // pass through is saved mirrored — the same order the runtime
        // add-monitor path already uses. A 26.5 hijack of the mirror onto a new
        // content virtual is cured by the self-heal above + the reconfig guard.
        if !mirrorConfigured {
            if configureGlassesMirror(glassesID: glasses.id) {
                mirrorConfigured = true
                advanceTopologyGate(by: 1.0)
            }
            return
        }
        // Ensure a model exists for every monitor 1…targetMonitorCount. Models
        // are cheap (no topology change) — creating them all in one pass is safe;
        // only virtual-display CREATION fires reconfig events and needs pacing.
        // The source comes from the saved arrangement; a mirror whose fingerprint
        // isn't currently online falls back to `own` (resolvedSource logs it).
        while contentMonitors.count < targetMonitorCount {
            let index = contentMonitors.count + 1
            contentMonitors.append(ContentMonitor(index: index, source: resolvedSource(forIndex: index)))
        }

        // Step 4: create the virtual display for the first OWN monitor that lacks
        // one, one per pass with a settle delay (each creation fires reconfig
        // events, and on 26.5 can hijack a real monitor into mirroring the new
        // virtual — step 5 + the guardian cure that). MIRROR monitors need no
        // virtual and no gate, so they're skipped here.
        if let m = contentMonitors.first(where: { $0.isOwn && $0.virtualDisplay == nil }) {
            let index = m.index
            // 4J-3d: physical dims are the saved resolution, swapped when portrait.
            let (wPts, hPts) = physicalPoints(forIndex: index)
            // Physical size ~ a 27" panel scaled to the monitor's aspect, so
            // the reported DPI lands in the HiDPI band (2× backing).
            let mmH = 335.0
            let mmW = mmH * Double(wPts) / Double(hPts)
            guard let vd = makeVirtualDisplay(
                name: "Xreal Monitor \(index)", productID: contentProductID,
                serialNum: contentSerial(forIndex: index),
                widthPoints: UInt32(wPts), heightPoints: UInt32(hPts), hiDPI: true,
                sizeInMillimeters: CGSize(width: mmW, height: mmH)
            ) else {
                // Cap at what we have so the flow proceeds to park/mirror with
                // the monitors that DID come up (SCK-routing / creation limit).
                // Drop the model that couldn't be created and everything past it.
                Log.info(.topology, "content virtual #\(index) creation FAILED — capping at \(index - 1) monitor(s)")
                autoreleasepool { contentMonitors.removeAll { $0.index >= index } }
                if contentMonitors.isEmpty { return }
                targetMonitorCount = contentMonitors.count
                advanceTopologyGate(by: 0.6)
                return
            }
            m.virtualDisplay = vd
            Log.info(.topology, "content virtual #\(index) created id=\(vd.displayID) " +
                "(\(wPts)x\(hPts)@60 HiDPI, \(wPts * 2)x\(hPts * 2) backing)")
            advanceTopologyGate(by: 0.6)
            return
        }

        // Step 5: post-creation normalization + parking. Only latched on
        // FULL success — the transaction can complete rc=0 while an
        // individual origin configure failed (rc=1001, wear test
        // 2026-07-07, leaving the content display parked out of the
        // cursor's reach).
        if !virtualsParked {
            if parkVirtualDisplays(glassesID: glasses.id) {
                virtualsParked = true
                parkAttempts = 0
                advanceTopologyGate(by: 1.0)
            } else {
                // Retry after the gate reopens (rc=1001 is transient —
                // the display finishes registering within ~1 s).
                advanceTopologyGate(by: 1.0)
            }
            return
        }

        // Step 7: stereo render window on the compositor virtual. If it
        // already exists, re-assert its frame — external arrangement
        // changes can re-base the global coordinate space under it.
        if renderWindow == nil {
            buildRenderWindow()
        } else {
            repositionRenderWindowIfNeeded()
        }

        // Configure the renderer's monitor quads from the arrangement once the
        // displays exist (before capture, so the fallback test images show in
        // the right layout while streams warm up).
        if !rendererConfigured {
            configureRendererMonitors()
        }

        // Step 8: SCK capture of every content monitor — only now, with the
        // full topology settled (probe 4 rule). One stream per monitor (own →
        // its virtual, mirror → its real source). Self-limiting.
        if contentMonitors.contains(where: { $0.capture == nil }) {
            startContentCaptures()
        }
    }

    /// Push the topology not-before gate `delay` seconds out and schedule
    /// the recheck that re-enters attach just after it opens.
    private func advanceTopologyGate(by delay: TimeInterval) {
        topologyStepNotBefore = CFAbsoluteTimeGetCurrent() + delay
        scheduleAttachRecheck(after: delay + 0.1)
    }

    /// Re-run the attach state machine after our own topology transaction
    /// settles. Reconfig events also re-enter it; this timer is the
    /// backstop for steps whose events all arrive before the state latch
    /// is visible to the callback.
    private func scheduleAttachRecheck(after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.attachToGlasses()
        }
    }

    /// Create one virtual display with a fixed identity (probe 9: macOS
    /// keys arrangement memory to vendor/product/serial, so these must be
    /// stable across launches). For hiDPI displays the mode is in POINTS
    /// with a 2× backing store (probe 1 recipe). A single 60 Hz mode
    /// deliberately: the glasses panel is 60 Hz and probe 8 showed the
    /// system auto-selects the highest offered mode — offering only 60
    /// pins it.
    private func makeVirtualDisplay(
        name: String,
        productID: UInt32,
        serialNum: UInt32,
        widthPoints: UInt32,
        heightPoints: UInt32,
        hiDPI: Bool,
        sizeInMillimeters: CGSize
    ) -> CGVirtualDisplay? {
        let desc = CGVirtualDisplayDescriptor()
        desc.setDispatchQueue(DispatchQueue.main)
        desc.name = name
        desc.vendorID = virtualVendorID
        desc.productID = productID
        desc.serialNum = serialNum
        let scale: UInt32 = hiDPI ? 2 : 1
        desc.maxPixelsWide = widthPoints * scale
        desc.maxPixelsHigh = heightPoints * scale
        desc.sizeInMillimeters = sizeInMillimeters
        // P3-fallback primaries (probe 1 recipe).
        desc.redPrimary = CGPoint(x: 0.680, y: 0.320)
        desc.greenPrimary = CGPoint(x: 0.265, y: 0.690)
        desc.bluePrimary = CGPoint(x: 0.150, y: 0.060)
        desc.whitePoint = CGPoint(x: 0.3127, y: 0.3290)
        guard let vd = CGVirtualDisplay(descriptor: desc) else { return nil }
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = hiDPI ? 1 : 0
        settings.modes = [CGVirtualDisplayMode(width: widthPoints, height: heightPoints, refreshRate: 60)!]
        guard vd.apply(settings) else {
            Log.info(.topology, "\(name): applySettings FAILED")
            return nil
        }
        return vd
    }

    /// Post-creation normalization + parking/restore in one `.permanently`
    /// transaction. The permanence matters twice over: probe 9 says
    /// arrangement memory is keyed to our fixed identities (parking sticks
    /// across launches), and the probes' unplanned finding says one
    /// permanent un-hijack per identity stops 26.5 from re-pulling the
    /// Samsung into mirroring that virtual on future creations.
    ///
    ///  - Dissolve any mirror a real monitor got hijacked into onto our
    ///    virtuals, restoring the monitor's default mode (FIX-1 lesson:
    ///    breaking a mirror does not restore the slave's own mode).
    ///  - POC 4J-2b: each content monitor WITH a saved macOS desktop origin
    ///    (`macOSOriginX/Y`) is placed back AT that origin — so the System
    ///    Settings → Displays layout the user dragged together last session is
    ///    restored, not clobbered. A monitor with NO saved origin (first ever
    ///    appearance) is parked side-by-side right of the real displays as
    ///    before; its landing origin is saved by the post-settle capture.
    ///  - Sanity clamp: a saved origin that would overlap a real display's rect
    ///    (a stale layout after the desk changed) falls back to parking that
    ///    one monitor — never fail attach over a bad restore.
    ///  - The compositor is restored to its saved parked origin, else parked in
    ///    the far corner beyond the content monitors; it only hosts our window.
    private func parkVirtualDisplays(glassesID: CGDirectDisplayID) -> Bool {
        guard let comp = compositorDisplay else { return false }

        // Convergence backstop: if a saved origin is stale enough that the park
        // transaction keeps failing, drop the saved origins and park fresh so
        // attach can't loop forever over a bad restore.
        parkAttempts += 1
        if parkAttempts > parkAttemptsMax && hasSavedMacOSOrigins {
            Log.info(.config, "*** park failed \(parkAttempts - 1)× with saved desktop " +
                "origins — dropping them and parking fresh ***")
            clearSavedMacOSOrigins()
        }

        // Only OWN monitors have a virtual display with a desktop rect to place;
        // MIRROR monitors contribute no display here (they capture a real one).
        let ownVirtuals = contentMonitors.filter { $0.virtualDisplay != nil }
        var ownIDs: Set<CGDirectDisplayID> = [comp.displayID]
        ownVirtuals.forEach { ownIDs.insert($0.virtualDisplay!.displayID) }
        let displays = enumerateCGDisplays()
        // Real-display rects, for the overlap sanity clamp on a saved origin.
        let realRects = displays
            .filter { !ownIDs.contains($0.id) && !isGlassesDisplay($0.id) }
            .map { CGDisplayBounds($0.id) }
        var configRef: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configRef) == .success, let config = configRef else {
            Log.info(.topology, "park: CGBeginDisplayConfiguration FAILED")
            return false
        }
        // Un-hijack any real monitor 26.5 pulled into mirroring one of our
        // virtuals (the Samsung does this systematically), restoring its mode.
        for d in displays where !ownIDs.contains(d.id) && d.id != glassesID
            && ownIDs.contains(CGDisplayMirrorsDisplay(d.id)) {
            let rc = CGConfigureDisplayMirrorOfDisplay(config, d.id, kCGNullDirectDisplay)
            Log.info(.topology, "park: un-hijack id=\(d.id) rc=\(rc.rawValue)")
            if let def = defaultDisplayMode(for: d.id) {
                _ = CGConfigureDisplayWithDisplayMode(config, d.id, def, nil)
            }
        }
        // Right edge of the real displays in CG global points. CG resolves
        // requested origins to the nearest non-overlapping position, so
        // these are targets, not guarantees.
        let realRight = displays
            .filter { !ownIDs.contains($0.id) && !isGlassesDisplay($0.id) }
            .map { CGDisplayBounds($0.id).maxX }
            .max() ?? 0

        // Order the monitors that still need PARKING left→right by their AR
        // world x so the first-run desktop layout MIRRORS what the user sees in
        // the glasses (drag right → lands on the monitor that's on the right in
        // AR). Monitors WITH a saved desktop origin ignore this — they go back
        // exactly where the user left them.
        let orderedForDesktop = ownVirtuals.sorted { lhs, rhs in
            let lx = arrangement.monitors.first { $0.index == lhs.index }?.x ?? 0
            let rx = arrangement.monitors.first { $0.index == rhs.index }?.x ?? 0
            return lx < rx
        }
        var allOK = true
        var parkX = Int32(realRight)   // running x for the side-by-side parking
        for m in orderedForDesktop {
            let index = m.index
            let vd = m.virtualDisplay!
            let cfg = arrangement.monitors.first { $0.index == index }
            let w = Int32(CGDisplayPixelsWide(vd.displayID))
            let h = Int32(CGDisplayPixelsHigh(vd.displayID))
            if let sx = cfg?.macOSOriginX, let sy = cfg?.macOSOriginY {
                if originOverlapsReal(x: sx, y: sy, w: Int(w), h: Int(h), realRects: realRects) {
                    // Stale saved origin overlaps a real display — park instead.
                    Log.info(.topology, "park: content #\(index) saved desktop origin " +
                        "(\(sx),\(sy)) overlaps a real display — parking at (\(parkX),0) instead")
                    let rc = CGConfigureDisplayOrigin(config, vd.displayID, parkX, 0)
                    if rc != .success { allOK = false }
                    parkX += w
                } else {
                    let rc = CGConfigureDisplayOrigin(config, vd.displayID, Int32(sx), Int32(sy))
                    Log.info(.topology, "park: content #\(index) id=\(vd.displayID) RESTORE " +
                        "desktop origin -> (\(sx),\(sy)) rc=\(rc.rawValue)")
                    if rc != .success { allOK = false }
                }
            } else {
                // First appearance — park side-by-side; the post-settle capture
                // saves where it landed so next launch restores it.
                let rc = CGConfigureDisplayOrigin(config, vd.displayID, parkX, 0)
                Log.info(.topology, "park: content #\(index) id=\(vd.displayID) origin -> (\(parkX),0) rc=\(rc.rawValue)")
                if rc != .success { allOK = false }
                parkX += w
            }
        }
        // Compositor: restore its saved parked origin if we have one, else park
        // in the far corner beyond all content monitors, offset in Y so it
        // shares no edge with any display (corner-diagonal adjacency — the 4J-1
        // structural mitigation on top of the event-tap cursor confinement).
        let compX = arrangement.compositorOriginX.map { Int32($0) } ?? parkX
        let compY = arrangement.compositorOriginY.map { Int32($0) } ?? 1440
        let rcComp = CGConfigureDisplayOrigin(config, comp.displayID, compX, compY)
        Log.info(.topology, "park: compositor origin -> (\(compX),\(compY)) rc=\(rcComp.rawValue)")
        if rcComp != .success { allOK = false }

        // Suppress the reconfig callback's user-rearrange capture for the
        // .moved events THIS transaction is about to emit.
        originWriteInFlight = true
        let done = CGCompleteDisplayConfiguration(config, .permanently)
        Log.info(.topology, "park: complete(.permanently) rc=\(done.rawValue) allPerDisplayOK=\(allOK)")
        let ok = done == .success && allOK
        // Clear the latch after the transaction settles; on success also
        // capture where every display ACTUALLY landed (CG may nudge origins to
        // avoid overlap) so freshly-parked monitors get a saved origin.
        DispatchQueue.main.asyncAfter(deadline: .now() + guardianSettleDelay + 0.2) { [weak self] in
            guard let self else { return }
            self.originWriteInFlight = false
            if ok { self.captureAndSaveMacOSOrigins(reason: "post-park settle") }
        }
        // Success requires the per-display rcs too: the transaction can
        // complete rc=0 while an origin configure inside it failed (rc=1001
        // when a display hadn't finished registering). Caller retries.
        return ok
    }

    /// True if any content monitor or the compositor has a saved macOS desktop
    /// origin (i.e. this isn't a pure first-run park).
    private var hasSavedMacOSOrigins: Bool {
        arrangement.compositorOriginX != nil
            || arrangement.monitors.contains { $0.macOSOriginX != nil }
    }

    /// Drop every saved macOS desktop origin (the convergence backstop) so the
    /// next park lays the monitors out side-by-side from scratch.
    private func clearSavedMacOSOrigins() {
        var monitors = arrangement.monitors
        for i in monitors.indices {
            monitors[i].macOSOriginX = nil
            monitors[i].macOSOriginY = nil
        }
        arrangement = Arrangement(version: Arrangement.currentVersion,
            monitorCount: arrangement.monitorCount, billboardYawOnly: arrangement.billboardYawOnly,
            monitors: monitors, compositorOriginX: nil, compositorOriginY: nil,
            distanceKeepsApparentSize: arrangement.distanceKeepsApparentSize)
        arrangementStore.save(arrangement)
    }

    /// Would a virtual monitor placed at (x,y) with size w×h (CG global points,
    /// top-left space) overlap any real display's rect? Used to reject a stale
    /// saved origin on restore.
    private func originOverlapsReal(x: Int, y: Int, w: Int, h: Int, realRects: [CGRect]) -> Bool {
        let r = CGRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(w), height: CGFloat(h))
        return realRects.contains { $0.intersects(r) }
    }

    /// POC 4J-2b — snapshot the CURRENT macOS desktop origins of our content
    /// monitors + the compositor and persist them into the arrangement
    /// (debounced). Called both after our own park settles and when the reconfig
    /// callback sees the user drag one of our monitors in System Settings. AR-
    /// side fields (x/y/z/scale) are carried through untouched. No-ops if
    /// nothing actually moved so it can be called freely.
    private func captureAndSaveMacOSOrigins(reason: String) {
        guard let comp = compositorDisplay, !contentMonitors.isEmpty else { return }
        var monitors: [MonitorConfig] = []
        var changed = false
        for m in contentMonitors {
            let index = m.index
            var cfg = arrangement.monitors.first { $0.index == index }
                ?? MonitorConfig(index: index, serial: contentSerial(forIndex: index),
                                 widthPoints: defaultMonitorWidthPoints,
                                 heightPoints: defaultMonitorHeightPoints,
                                 x: 0, y: 0, z: wallDepth, scale: 1.0)
            // Keep the persisted source in sync with the live monitor.
            let (mv, mm, ms) = mirrorFields(for: m.source)
            cfg.mirrorVendor = mv; cfg.mirrorModel = mm; cfg.mirrorSerial = ms
            if let vd = m.virtualDisplay {
                let origin = CGDisplayBounds(vd.displayID).origin
                let ox = Int(origin.x.rounded()), oy = Int(origin.y.rounded())
                if cfg.macOSOriginX != ox || cfg.macOSOriginY != oy { changed = true }
                cfg.macOSOriginX = ox
                cfg.macOSOriginY = oy
            } else {
                // Mirror monitor — no owned desktop rect to snapshot.
                if cfg.macOSOriginX != nil || cfg.macOSOriginY != nil { changed = true }
                cfg.macOSOriginX = nil
                cfg.macOSOriginY = nil
            }
            monitors.append(cfg)
        }
        let compOrigin = CGDisplayBounds(comp.displayID).origin
        let cx = Int(compOrigin.x.rounded()), cy = Int(compOrigin.y.rounded())
        if arrangement.compositorOriginX != cx || arrangement.compositorOriginY != cy { changed = true }
        guard changed else { return }
        arrangement = Arrangement(version: Arrangement.currentVersion,
            monitorCount: monitors.count, billboardYawOnly: arrangement.billboardYawOnly,
            monitors: monitors, compositorOriginX: cx, compositorOriginY: cy,
            distanceKeepsApparentSize: arrangement.distanceKeepsApparentSize)
        arrangementStore.save(arrangement)
        Log.info(.config, "saved macOS desktop origins (\(reason)): " +
            "\(monitors.map { "#\($0.index)@(\($0.macOSOriginX ?? 0),\($0.macOSOriginY ?? 0))" }) " +
            "comp=(\(cx),\(cy))")
    }

    /// POC 4J-2b — the user dragged one of our virtual monitors in System
    /// Settings → Displays: remember the new desktop origins. Called at the tail
    /// of the reconfig callback, AFTER attachToGlasses() has run its guardian —
    /// so a scramble-replay burst (which sets guardianInFlight and will be
    /// corrected) is excluded and never pollutes the saved layout.
    private func captureUserRearrangementIfNeeded(display: CGDirectDisplayID,
                                                  flags: CGDisplayChangeSummaryFlags) {
        guard flags.contains(.movedFlag), isOwnVirtualDisplay(display) else { return }
        // Only once the mirror path is fully live and settled. During
        // attach/park/guardian our OWN transactions emit .moved events for the
        // same displays — those must not be read back as user intent.
        guard renderWindow != nil, mirrorConfigured, virtualsParked else { return }
        guard !guardianInFlight, !originWriteInFlight else {
            Log.info(.config, "move of own virtual id=\(display) ignored — our own transaction settling")
            return
        }
        captureAndSaveMacOSOrigins(reason: "user rearrange (moved id=\(display))")
    }

    /// Glasses hardware-mirror the compositor virtual (probe 5: DCP-level
    /// mirror; the glasses then vanish from the active list, NSScreen, SCK
    /// enumeration, and the cursor's travel space). `.forSession`
    /// deliberately: persisting a mirror onto a display that won't exist at
    /// next login would hand the 26.5 scramble replay a new broken
    /// preference to restore.
    ///
    /// `permanent` is only set by the tug-of-war breaker (see
    /// `mirrorRepointTimes`): the stored entry it overwrites is for a display
    /// set that contains our compositor, so it can only ever replay while
    /// Panorama is running — where the mirror is exactly what we want.
    private func configureGlassesMirror(glassesID: CGDirectDisplayID, permanent: Bool = false) -> Bool {
        guard let comp = compositorDisplay else { return false }
        var configRef: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configRef) == .success, let config = configRef else {
            Log.info(.mirror, "CGBeginDisplayConfiguration FAILED")
            return false
        }
        let rc = CGConfigureDisplayMirrorOfDisplay(config, glassesID, comp.displayID)
        Log.info(.mirror, "glasses(\(glassesID)) <- compositor(\(comp.displayID)) rc=\(rc.rawValue)")
        let option: CGConfigureOption = permanent ? .permanently : .forSession
        let done = CGCompleteDisplayConfiguration(config, option)
        Log.info(.mirror, "complete(\(permanent ? ".permanently" : ".forSession")) rc=\(done.rawValue)")
        return done == .success
    }

    /// CG global bounds → AppKit window frame. CGDisplayBounds is CG-space
    /// (top-left origin, Y down); NSWindow frames are AppKit-space
    /// (bottom-left origin, Y up). Flip via the main display's height,
    /// same conversion SDL2's Cocoa_GetDisplayBounds uses (POC 4H lesson:
    /// passing CG bounds straight through lands the window off-panel).
    private func appKitFrame(forCGBounds cgBounds: CGRect) -> CGRect {
        let mainCGHeight = CGDisplayBounds(CGMainDisplayID()).height
        return CGRect(
            x: cgBounds.origin.x,
            y: mainCGHeight - cgBounds.origin.y - cgBounds.height,
            width: cgBounds.width,
            height: cgBounds.height
        )
    }

    /// Build the borderless stereo render window on the compositor virtual
    /// and re-host the GameViewController onto it. Window recipe carried
    /// over from POC 4H (shielding level, storyboard re-host, frame
    /// re-assert) — only the target display changed.
    private func buildRenderWindow() {
        guard let comp = compositorDisplay else { return }
        let cgBounds = CGDisplayBounds(comp.displayID)
        let bounds = appKitFrame(forCGBounds: cgBounds)
        Log.info(.attach, "window on compositor: CG=\(cgBounds) -> AppKit=\(bounds)")
        let window = KeyableBorderlessWindow(
            contentRect: bounds,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.backgroundColor = .black
        window.hasShadow = false
        window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        // POC 4J-3b — keep the stereo render on the compositor no matter what the
        // WindowServer does with other windows. `.stationary` exempts it from
        // Exposé / Mission Control AND from macOS's "Click wallpaper to reveal
        // desktop" shove (Sonoma+), which otherwise slid this window aside and
        // left the glasses showing the compositor's bare desktop. `.canJoinAllSpaces`
        // keeps it present on every Space; `.ignoresCycle` hides it from ⌘`.
        window.collectionBehavior = [.stationary, .canJoinAllSpaces, .ignoresCycle,
                                     .fullScreenAuxiliary]

        // Move the GameViewController off the storyboard window and onto
        // ours so the existing MTKView + Renderer instance (with the wired
        // IMU) continues running uninterrupted.
        let storyboardWindow = NSApp.windows.first { $0 !== window }
        if let storyboardWindow,
           let vc = storyboardWindow.contentViewController as? GameViewController {
            storyboardWindow.contentViewController = nil
            window.contentViewController = vc
            // Assigning a contentViewController makes AppKit resize the
            // window to the VC's view size (the storyboard's 800×600),
            // shrinking our render to a corner of the display (observed
            // 2026-07-01). Re-assert the display bounds after the re-host.
            window.setFrame(bounds, display: true)
        } else {
            Log.info(.attach, "WARNING — could not find storyboard GameViewController to re-host; " +
                               "render window may be empty")
        }

        window.makeKeyAndOrderFront(nil)
        renderWindow = window
        Log.info(.attach,
            "mirror path LIVE — stereo window on compositor id=\(comp.displayID) frame=\(window.frame)")

        // POC 4J-1: the compositor is now live and rendered onto — arm cursor
        // confinement for its rect and start the shared event tap (also
        // enables the global hotkeys). Degrades gracefully if Accessibility
        // is denied; never blocks attach.
        updateForbiddenRect()
        eventTap.start()

        // POC 4J-3a: mirror path is live — refresh the menu bar (status line +
        // enabled actions) now that the glasses are attached.
        refreshMenuState()

        // POC 4J-3c: start the guard that keeps this window front on the compositor
        // (see reassertRenderWindow) so a window-management gesture can't strand it.
        startRenderWindowGuard()

        // A resolution rebuild's wait cover can come down once the new window
        // has had a moment to draw its first frames.
        if rebuildCover != nil {
            let generation = rebuildCoverGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self, self.rebuildCoverGeneration == generation else { return }
                self.closeRebuildCover()
            }
        }
    }

    /// POC 4J-3c — keep the stereo render window front on the compositor. A light
    /// periodic timer + an active-Space observer call `reassertRenderWindow`, which
    /// re-orders the window to the front WITHOUT making it key (so it never steals
    /// keyboard focus from the app the user is working in on a content monitor).
    private func startRenderWindowGuard() {
        stopRenderWindowGuard()
        let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.reassertRenderWindow()
        }
        RunLoop.main.add(t, forMode: .common)
        renderWindowGuardTimer = t
        activeSpaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.reassertRenderWindow()
        }
    }

    private func stopRenderWindowGuard() {
        renderWindowGuardTimer?.invalidate()
        renderWindowGuardTimer = nil
        if let obs = activeSpaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            activeSpaceObserver = nil
        }
    }

    /// Beta 5.0a Task W — log system and screen sleep/wake at info level so an
    /// overnight-idle failure can be correlated with the exact sleep/wake time.
    /// INSTRUMENTATION ONLY — this session does not attempt to fix either
    /// wake-path bug (the 07-13 sleep/wake unresponsiveness or the 07-25
    /// reference/recenter observation).
    private func registerPowerNotifications() {
        let wsc = NSWorkspace.shared.notificationCenter
        let events: [(Notification.Name, String)] = [
            (NSWorkspace.willSleepNotification,     "system will sleep"),
            (NSWorkspace.didWakeNotification,       "system did wake"),
            (NSWorkspace.screensDidSleepNotification, "screens did sleep"),
            (NSWorkspace.screensDidWakeNotification,  "screens did wake"),
        ]
        for (name, label) in events {
            let token = wsc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                let glassesPresent = self.findGlassesCGDisplay() != nil
                let architectureUp = self.compositorDisplay != nil
                    || !self.contentMonitors.isEmpty || self.renderWindow != nil
                Log.info(.system, tag: "power",
                    "\(label) — glassesPresent=\(glassesPresent) architectureUp=\(architectureUp) " +
                    "mirrorConfigured=\(self.mirrorConfigured) imuInit=\(self.imu != nil) " +
                    "sbsEngaged=\(self.sbsEngaged)")
            }
            powerObservers.append(token)
        }
        Log.info(.system, tag: "power", "sleep/wake instrumentation registered")
    }

    /// Re-assert the stereo render window to the front of the compositor. Idempotent
    /// and cheap. `orderFrontRegardless()` raises z-order without making the window
    /// key — the user's content windows live on the CONTENT monitors, so this never
    /// disturbs their focus or covers their work. Also re-asserts the shielding
    /// level + frame in case either drifted. Manual trigger: menu-bar "Fix Display".
    func reassertRenderWindow() {
        guard let window = renderWindow, let comp = compositorDisplay, mirrorConfigured else { return }
        // POC 4J-3e follow-up: before re-fronting the window, make sure the glasses
        // are still mirroring the COMPOSITOR. A live resolution/orientation recreate
        // creates a new content virtual, and 26.5 hijacks the glasses' hardware
        // mirror onto it — leaving a flat, head-locked content display in the lenses
        // instead of the world-locked AR render (wear-test 2026-07-09). The one-shot
        // attach self-heal loses the race; this standing guard (1.5 s timer + the
        // manual "Fix Display" action) re-points them until it sticks.
        reassertGlassesMirrorIfNeeded()
        window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        let frame = appKitFrame(forCGBounds: CGDisplayBounds(comp.displayID))
        if window.frame != frame { window.setFrame(frame, display: true) }
        window.orderFrontRegardless()
    }

    /// Re-point the glasses' hardware mirror at the compositor if 26.5 hijacked it
    /// onto another of our virtuals (a live recreate creates a new content virtual
    /// and macOS re-mirrors the glasses onto it — a flat, head-locked content
    /// display in the lenses instead of the world-locked AR render). No-op in
    /// steady state (already mirroring the compositor). Called from EVERY reconfig
    /// event (so it corrects the hijack within one event during the rebuild storm,
    /// not on the 1.5 s guard timer) + the manual "Fix Display" action. NOT guarded
    /// by `originWriteInFlight`: re-pointing the glasses mirror (a .forSession
    /// glasses transaction) is independent of our origin park (.permanently on the
    /// content/compositor displays), and we WANT it to fire during the park settle
    /// window where the hijack lives. Skipped only while a guardian transaction is
    /// mid-flight.
    private func reassertGlassesMirrorIfNeeded() {
        guard mirrorConfigured, !guardianInFlight,
              let comp = compositorDisplay,
              let glasses = findGlassesCGDisplay() else { return }
        let current = CGDisplayMirrorsDisplay(glasses.id)
        guard current != comp.displayID else { return }
        Log.info(.mirror, "guard: glasses mirror WRONG target (mirrors=\(current), " +
            "expected compositor \(comp.displayID)) — re-pointing")
        // Tug-of-war breaker: repeated re-points mean WindowServer keeps
        // replaying a stored un-mirrored config for this display set. Commit
        // the mirror permanently so the store stops fighting us.
        let now = CFAbsoluteTimeGetCurrent()
        mirrorRepointTimes = mirrorRepointTimes.filter { now - $0 < mirrorFightWindow } + [now]
        let fighting = mirrorRepointTimes.count >= mirrorFightThreshold
        if fighting {
            Log.info(.mirror, "guard: \(mirrorRepointTimes.count) re-points in " +
                "\(Int(mirrorFightWindow))s — macOS is replaying a stale saved config; " +
                "committing the mirror .permanently")
            mirrorRepointTimes.removeAll()
        }
        _ = configureGlassesMirror(glassesID: glasses.id, permanent: fighting)
    }

    /// POC 4J-1 — refresh the cursor-confinement rect from the compositor's
    /// CURRENT bounds. Called whenever those bounds can change (park,
    /// reposition, guardian settle). Clears the rect if the compositor is
    /// gone so a stale confinement can't strand the cursor.
    private func updateForbiddenRect() {
        guard let comp = compositorDisplay else {
            eventTap.forbiddenRect = nil
            eventTap.confineFallbackPoint = nil
            return
        }
        let bounds = CGDisplayBounds(comp.displayID)
        eventTap.forbiddenRect = bounds
        // POC 4J-3c: in the zero-real (clamshell) state the compositor is shoved
        // to a far isolated corner, so "nearest point outside" could drop the
        // cursor into the void (the earlier lost-cursor bug). Give the tap a
        // guaranteed-valid warp-back target (main display centre = Monitor 1) so
        // straying onto the compositor bounces the cursor back to the monitors.
        if zeroRealActive, let m1 = contentMonitors.first(where: { $0.virtualDisplay != nil }) {
            // Monitor 1's centre — a guaranteed content-monitor point. NOT
            // CGMainDisplayID(): if the promotion is suspended, macOS's "main" is
            // still the compositor (the forbidden rect itself), which would warp
            // the cursor straight back in.
            let b = CGDisplayBounds(m1.virtualDisplay!.displayID)
            eventTap.confineFallbackPoint = CGPoint(x: b.midX, y: b.midY)
        } else {
            eventTap.confineFallbackPoint = nil
        }
        Log.info(.config, tag: "confine", "forbidden rect (compositor id=\(comp.displayID)) = \(bounds)" +
            (zeroRealActive ? " [zero-real: fallback = main centre]" : ""))
    }

    /// The renderer of the currently-hosted GameViewController, or nil if the
    /// view isn't up yet. The command layer resolves it through here.
    var activeRenderer: Renderer? { currentGameViewController?.renderer }

    /// POC 4J-1/4J-3a — a global hotkey is now a THIN dispatch into the single
    /// command layer (AppCommands), shared with the in-app keys and the menu.
    private func handleGlobalHotkey(_ action: HotkeyAction) {
        switch action {
        case .scaleUp:              commands.resize(up: true)
        case .scaleDown:            commands.resize(up: false)
        case .recenterWall:         commands.recenterWall()
        case .toggleBillboard:      commands.toggleBillboard()
        case .toggleMoveMode:       commands.toggleMoveMode()
        case .identify:             commands.identifyMonitors()
        case .selectMonitor(let n): commands.selectMonitor(n)
        case .nudge(let dx, let dy, let coarse):
            commands.nudge(dx: dx, dy: dy, coarse: coarse)
        case .rotate(let dir, let coarse):
            commands.rotateMonitor(dir, coarse: coarse)
        case .changeDepth(let farther, let pure):
            commands.changeDepth(farther: farther, pure: pure)
        case .resetZoom:
            activeRenderer?.resetZoom()
        }
    }

    /// POC 4J-3a — a captured plain-key control fired while Move Mode is active.
    private func handleMoveModeKey(_ key: MoveModeKey) {
        switch key {
        case .nudge(let dx, let dy): commands.nudge(dx: dx, dy: dy, coarse: false)
        case .selectMonitor(let n):  commands.selectMonitor(n)
        case .resize(let up):        commands.resize(up: up)
        case .depth(let farther):    commands.changeDepth(farther: farther, pure: false)
        case .exit:                  exitMoveMode()
        }
    }

    // MARK: - POC 4J-3a Move Mode

    /// Toggle Move Mode (⌘⌥M or the menu). Enters only when the mirror path is
    /// live — there's nothing to place otherwise.
    func toggleMoveMode() {
        moveModeActive ? exitMoveMode() : enterMoveMode()
    }

    private func enterMoveMode() {
        guard !moveModeActive else { return }
        guard mirrorConfigured, renderWindow != nil, let renderer = activeRenderer else {
            Log.debug(.tracking, tag: "move", "enter Move Mode ignored — mirror path not live")
            return
        }
        moveModeActive = true
        eventTap.moveModeActive = true
        renderer.moveModeActive = true
        // Capture the pointer: decouple the hardware cursor from mouse motion
        // (motion still arrives as deltas via the tap) and hide it, so the
        // cursor can't wander the desktops behind the AR view while dragging.
        CGAssociateMouseAndMouseCursorPosition(0)
        CGDisplayHideCursor(CGMainDisplayID())
        Log.debug(.tracking, tag: "move", "Move Mode ON — monitor \(renderer.selectedIndex) selected, mouse captured")
        refreshMenuState()
    }

    /// Exit Move Mode and RELEASE the mouse. Idempotent and safe to call from
    /// any exit path (toggle, Esc, detach, teardown, quit). A stuck captured
    /// mouse would be a system-hostage bug, so the cursor re-association and
    /// un-hide run unconditionally whenever we were in the mode.
    func exitMoveMode() {
        guard moveModeActive else { return }
        moveModeActive = false
        eventTap.moveModeActive = false
        activeRenderer?.moveModeActive = false
        CGAssociateMouseAndMouseCursorPosition(1)
        CGDisplayShowCursor(CGMainDisplayID())
        Log.debug(.tracking, tag: "move", "Move Mode OFF — mouse released")
        refreshMenuState()
    }

    // MARK: - POC 4J-3a add / remove monitor (menu-bar)

    /// Bring a monitor up at runtime (menu-bar "Add Monitor"). Creates one more
    /// content virtual display, adds its quad + SCK stream WITHOUT disturbing
    /// the existing monitors, and re-parks so the new desktop rect + AR origin
    /// are saved. Capped at maxMonitors; no-op unless the mirror path is live.
    func addMonitor() {
        guard mirrorConfigured, compositorDisplay != nil else {
            Log.info(.config, "add monitor ignored — mirror path not live")
            return
        }
        guard contentMonitors.count < maxMonitors else {
            Log.info(.config, "add monitor ignored — already at max (\(maxMonitors))")
            return
        }
        let index = contentMonitors.count + 1
        // Make sure the arrangement carries a config (default slot) for the new
        // monitor before we park + place it.
        ensureArrangementCovers(count: index)
        let cfg = arrangement.monitors.first { $0.index == index }
        let source = resolvedSource(forIndex: index)
        let monitor = ContentMonitor(index: index, source: source)

        // An OWN monitor needs a virtual display; a MIRROR monitor captures a
        // real display and creates none.
        if source == .own {
            let (wPts, hPts) = physicalPoints(forIndex: index)   // swapped when portrait (4J-3d)
            let mmH = 335.0
            let mmW = mmH * Double(wPts) / Double(hPts)
            guard let vd = makeVirtualDisplay(
                name: "Xreal Monitor \(index)", productID: contentProductID,
                serialNum: contentSerial(forIndex: index),
                widthPoints: UInt32(wPts), heightPoints: UInt32(hPts), hiDPI: true,
                sizeInMillimeters: CGSize(width: mmW, height: mmH)
            ) else {
                Log.info(.config, "add monitor #\(index) creation FAILED")
                return
            }
            monitor.virtualDisplay = vd
            Log.info(.topology, "add monitor #\(index) created id=\(vd.displayID)")
        } else {
            Log.info(.topology, "add monitor #\(index) as mirror source")
        }
        contentMonitors.append(monitor)
        targetMonitorCount = contentMonitors.count

        // Add the quad (existing monitors' positions + textures untouched) and
        // start just this monitor's stream.
        activeRenderer?.addMonitor(
            index: index, aspect: monitorAspect(index: index, source: source),
            position: SIMD3<Float>(cfg?.x ?? 0, cfg?.y ?? 0, cfg?.z ?? wallDepth),
            scale: cfg?.scale ?? 1.0, rollDegrees: cfg?.rollDegrees ?? 0,
            curvature: cfg?.curvature ?? 0)
        startContentCaptures()   // self-limiting: starts only the new stream

        // Re-park only matters for an OWN monitor (mirror monitors own no desktop
        // rect). virtualsParked=false + a gate so the just-created display has time
        // to register before CGConfigureDisplayOrigin (rc=1001 else).
        if monitor.isOwn {
            virtualsParked = false
            parkAttempts = 0
            advanceTopologyGate(by: 0.6)
        }

        scheduleArrangementSave()
        refreshMenuState()
    }

    /// Drop the highest-index monitor at runtime (menu-bar "Remove Monitor").
    /// Stops its stream, removes its quad, releases the virtual display (if any),
    /// and persists the smaller count. Never drops below one monitor.
    func removeMonitor() {
        guard contentMonitors.count > 1 else {
            Log.info(.config, "remove monitor ignored — at minimum (1)")
            return
        }
        let index = contentMonitors.count   // remove the last
        activeRenderer?.removeMonitor(index: index)
        // Probe 10 sharp edge: the CGVirtualDisplay ref IS the display's lifetime
        // — drop it (and its capture) in an autoreleasepool so it's released
        // promptly. Nil-safe for a mirror tail (no virtual).
        autoreleasepool {
            let m = contentMonitors.removeLast()
            m.capture?.stop()
        }
        targetMonitorCount = contentMonitors.count
        Log.info(.topology, "removed monitor #\(index) (now \(contentMonitors.count))")

        scheduleArrangementSave()   // rebuilds arrangement at the new count
        updateForbiddenRect()
        refreshMenuState()
    }

    /// Step the monitor count to exactly `count` (menu slot click). Adds or
    /// removes one at a time via the machinery above; clamped to 1…maxMonitors.
    func setMonitorCount(_ count: Int) {
        let target = min(maxMonitors, max(1, count))
        while contentMonitors.count < target { addMonitor() }
        while contentMonitors.count > target { removeMonitor() }
    }

    /// Reconcile `arrangement` up to at least `count` monitors, filling any new
    /// slot from the default layout (unparked → parks side-by-side on attach).
    private func ensureArrangementCovers(count: Int) {
        guard arrangement.monitors.count < count
                || !(1...count).allSatisfy({ i in arrangement.monitors.contains { $0.index == i } })
        else { return }
        arrangement = normalizedArrangement(arrangement, count: count)
    }

    // MARK: - POC 4J-3c mirror source (Feature B)

    /// Map a MonitorSource to the three optional persisted fingerprint fields.
    private func mirrorFields(for source: MonitorSource) -> (UInt32?, UInt32?, UInt32?) {
        if case .mirror(let fp) = source { return (fp.vendor, fp.model, fp.serial) }
        return (nil, nil, nil)
    }

    /// The source to use for monitor `index` at (re)creation: the saved source
    /// from the arrangement, but a mirror whose fingerprinted display isn't
    /// currently online falls back to `.own` (logged) per the restore rule.
    private func resolvedSource(forIndex index: Int) -> MonitorSource {
        let source = arrangement.monitors.first { $0.index == index }?.monitorSource ?? .own
        if case .mirror(let fp) = source, resolveFingerprint(fp) == nil {
            Log.info(.config, "monitor #\(index) saved mirror source " +
                "(vendor=\(fp.vendor) model=\(fp.model)) not online — falling back to own")
            return .own
        }
        return source
    }

    /// POC 4J-3d (Feature B) — the PHYSICAL logical point size a monitor's virtual
    /// display is created at: the saved landscape resolution, with width/height
    /// SWAPPED when the monitor is in portrait orientation. `widthPoints`/
    /// `heightPoints` in the config always store the landscape preset; portrait is
    /// applied here so orientation stays orthogonal to the resolution choice.
    private func physicalPoints(forIndex index: Int) -> (w: Int, h: Int) {
        let cfg = arrangement.monitors.first { $0.index == index }
        let w = cfg?.widthPoints ?? defaultMonitorWidthPoints
        let h = cfg?.heightPoints ?? defaultMonitorHeightPoints
        return (cfg?.portrait ?? false) ? (h, w) : (w, h)
    }

    /// The quad aspect for monitor `index`: its own configured resolution (swapped
    /// when portrait, 4J-3d) for an own monitor, or the mirrored real display's
    /// LIVE aspect so mirrored content isn't stretched. Falls back to the own
    /// aspect if the source isn't online.
    private func monitorAspect(index: Int, source: MonitorSource) -> Float {
        let phys = physicalPoints(forIndex: index)
        let ownAspect = phys.h > 0 ? Float(phys.w) / Float(phys.h) : 1
        if case .mirror(let fp) = source, let id = resolveFingerprint(fp) {
            let w = CGDisplayPixelsWide(id), h = CGDisplayPixelsHigh(id)
            if h > 0 { return Float(w) / Float(h) }
        }
        return ownAspect
    }

    /// Resolve a saved fingerprint to a live CGDirectDisplayID, or nil if that
    /// display isn't currently online. The CG ID is never persisted (it drifts) —
    /// always looked up fresh (the FIX-1 "resolution/ID lies" doctrine).
    private func resolveFingerprint(_ fp: DisplayFingerprint) -> CGDirectDisplayID? {
        // Match any ONLINE display with this fingerprint — deliberately NOT
        // `isActive`. A display mid-reconfiguration (e.g. during the burst our own
        // own→mirror switch triggers by releasing a virtual) can transiently read
        // inactive while still online; requiring isActive here made the auto-revert
        // misfire and flip the monitor back to own after ~1 s (wear-test
        // 2026-07-09). A genuinely unplugged display leaves the online list, so it
        // still resolves to nil correctly.
        enumerateCGDisplays().first { d in
            DisplayFingerprint(displayID: d.id) == fp
        }?.id
    }

    /// A REAL display a monitor may mirror.
    struct MirrorSourceOption: Identifiable {
        let fingerprint: DisplayFingerprint
        let name: String
        let id: CGDirectDisplayID
    }

    /// The REAL displays offered as mirror sources: active, not the glasses, not
    /// one of our virtuals (compositor + content). Hard-excluding our own vendor
    /// fingerprint makes capturing the compositor (a feedback loop) impossible.
    func availableMirrorSources() -> [MirrorSourceOption] {
        realDisplays().map { d in
            MirrorSourceOption(fingerprint: DisplayFingerprint(displayID: d.id),
                               name: displayName(for: d.id), id: d.id)
        }
    }

    /// Human-readable product name for a display (NSScreen.localizedName), or a
    /// fallback if AppKit can't match the CG id.
    private func displayName(for id: CGDirectDisplayID) -> String {
        for screen in NSScreen.screens {
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
               CGDirectDisplayID(truncatingIfNeeded: num.intValue) == id {
                return screen.localizedName
            }
        }
        return "Display \(id)"
    }

    private func displayName(forFingerprint fp: DisplayFingerprint) -> String {
        resolveFingerprint(fp).map { displayName(for: $0) } ?? "display"
    }

    /// The live source of monitor `index` (for the settings/menu read model), or
    /// `.own` if there's no such monitor yet.
    func monitorSource(index: Int) -> MonitorSource {
        contentMonitors.first { $0.index == index }?.source ?? .own
    }

    /// POC 4J-3c — change one AR monitor's capture source at runtime (Settings /
    /// menu / command layer). own↔mirror. Touches ONLY this monitor; the others'
    /// virtuals and streams are undisturbed.
    func setMonitorSource(index: Int, _ requested: MonitorSource) {
        let reqDesc: String = { if case .mirror(let fp) = requested { return "mirror(v=\(fp.vendor) m=\(fp.model) s=\(fp.serial))" }; return "own" }()
        Log.info(.config, "setMonitorSource #\(index) requested=\(reqDesc) " +
            "mirrorConfigured=\(mirrorConfigured) compositor=\(compositorDisplay != nil)")
        guard mirrorConfigured, compositorDisplay != nil else {
            Log.info(.config, "set source ignored — mirror path not live")
            return
        }
        guard let m = contentMonitors.first(where: { $0.index == index }) else {
            Log.info(.config, "set source ignored — no content monitor #\(index)")
            return
        }

        // Validate a requested mirror source; unresolvable → own.
        var target = requested
        if case .mirror(let fp) = requested {
            if let id = resolveFingerprint(fp) {
                Log.info(.config, "monitor #\(index) mirror source resolved to id=\(id)")
            } else {
                Log.info(.config, "monitor #\(index) requested mirror source not online — using own")
                target = .own
            }
        }
        guard target != m.source else {
            Log.info(.config, "set source #\(index) no-op — already \(reqDesc)")
            return
        }
        let wasOwn = m.isOwn

        // Stop the current stream (its target is changing) and clear the quad
        // texture so it falls back to the test image during the switch.
        m.capture?.stop()
        m.capture = nil
        activeRenderer?.detachCapture(fromMonitorIndex: index)

        // Leaving own → release this monitor's virtual so no slot is wasted.
        if wasOwn { autoreleasepool { m.virtualDisplay = nil } }

        m.source = target
        activeRenderer?.setMonitorAspect(index: index,
                                         monitorAspect(index: index, source: target))

        if m.isOwn {
            // → own: recreate the virtual through the normal attach machinery
            // (create → re-park → capture). Reuses the add-monitor path.
            virtualsParked = false
            parkAttempts = 0
            advanceTopologyGate(by: 0.6)
            Log.info(.config, "monitor #\(index) source → own (extended desktop)")
            activeRenderer?.showToast("Monitor \(index): extended desktop")
        } else {
            // → mirror: no virtual; start the stream on the real display now
            // (it already exists). No re-park — this monitor owns no desktop rect.
            startContentCaptures()
            let name = displayName(forFingerprint: {
                if case .mirror(let fp) = target { return fp }
                return DisplayFingerprint(vendor: 0, model: 0, serial: 0)
            }())
            Log.info(.config, "monitor #\(index) source → mirror \(name)")
            activeRenderer?.showToast("Monitor \(index): mirroring \(name)")
        }
        scheduleArrangementSave()
        refreshMenuState()
    }

    /// Auto-revert a mirror monitor to own when its source display disappears
    /// (unplug / lid close) — recreates its virtual through the normal machinery.
    private func revertMonitorToOwn(index: Int, reason: String) {
        guard let m = contentMonitors.first(where: { $0.index == index }), !m.isOwn else { return }
        Log.info(.config, "monitor #\(index) mirror→own auto-revert (\(reason))")
        m.capture?.stop()
        m.capture = nil
        activeRenderer?.detachCapture(fromMonitorIndex: index)
        m.source = .own
        activeRenderer?.setMonitorAspect(index: index, monitorAspect(index: index, source: .own))
        virtualsParked = false
        parkAttempts = 0
        advanceTopologyGate(by: 0.6)
        activeRenderer?.showToast("Monitor \(index): source gone — extended desktop")
        scheduleArrangementSave()
        refreshMenuState()
    }

    /// Auto-revert every mirror monitor whose source display is no longer online.
    /// Called from the reconfig handler on a `.removeFlag`, guarded like the
    /// user-rearrange capture so our own transactions don't false-trigger it.
    private func revertOrphanedMirrorsIfNeeded() {
        guard renderWindow != nil, mirrorConfigured, virtualsParked else { return }
        guard !guardianInFlight, !originWriteInFlight else { return }
        for m in contentMonitors where !m.isOwn {
            guard case .mirror(let fp) = m.source, resolveFingerprint(fp) == nil else { continue }
            // Don't revert on the first miss — the own→mirror switch and other
            // topology churn briefly perturb enumeration. Re-confirm after a settle
            // delay and revert ONLY if the source is still gone (a real unplug).
            let index = m.index
            Log.info(.config, "monitor #\(index) mirror source appears offline — confirming in 1.5s")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self,
                      let mm = self.contentMonitors.first(where: { $0.index == index }),
                      case .mirror(let fp2) = mm.source, self.resolveFingerprint(fp2) == nil else {
                    Log.info(.config, "monitor #\(index) mirror source recovered — no revert")
                    return
                }
                self.revertMonitorToOwn(index: index, reason: "mirror source offline (confirmed)")
            }
        }
    }

    // MARK: - POC 4J-3d orientation (Feature B) — 90° portrait

    /// Set an OWN monitor's display-level orientation (landscape ⇔ portrait) at
    /// runtime. RECREATES its virtual display with swapped logical dimensions
    /// (same identity/serial so macOS arrangement memory keys correctly), reusing
    /// the mirror→own rebuild machinery: stop the stream, release the virtual,
    /// re-park (which recreates the swapped-dims virtual + recaptures + re-frames
    /// the macOS desktop). Mirror monitors are rejected — their shape follows the
    /// real display they mirror.
    func setMonitorOrientation(index: Int, portrait: Bool) {
        Log.info(.config, "setMonitorOrientation #\(index) portrait=\(portrait) " +
            "mirrorConfigured=\(mirrorConfigured)")
        guard mirrorConfigured, compositorDisplay != nil else {
            Log.info(.config, "set orientation ignored — mirror path not live")
            return
        }
        guard let m = contentMonitors.first(where: { $0.index == index }) else {
            Log.info(.config, "set orientation ignored — no content monitor #\(index)")
            return
        }
        guard m.isOwn else {
            Log.info(.config, "set orientation ignored — monitor #\(index) is a mirror source " +
                "(shape follows the real display)")
            activeRenderer?.showToast("Monitor \(index): rotate unavailable while mirroring")
            return
        }
        let current = arrangement.monitors.first { $0.index == index }?.portrait ?? false
        guard current != portrait else {
            Log.info(.config, "set orientation #\(index) no-op — already \(portrait ? "portrait" : "landscape")")
            return
        }

        // Persist the flag FIRST so the recreate (attach step 4) reads the new
        // orientation from `arrangement` and builds the swapped-dims virtual.
        setPortraitFlag(index: index, portrait: portrait)
        recreateOwnVirtual(m, reason: "orientation → \(portrait ? "portrait" : "landscape")",
                           toast: "Monitor \(index): \(portrait ? "portrait" : "landscape")")
    }

    /// Recreate one OWN monitor's virtual display LIVE through the normal attach
    /// machinery: stop its stream, release the old virtual, retarget the quad
    /// aspect, then re-park (attach step 4 rebuilds the virtual from the CURRENT
    /// `arrangement` dims/portrait, recaptures, and re-frames the macOS desktop).
    /// The 26.5 scramble replay fires; the guardian handles it (same proven path
    /// as own↔mirror). Caller MUST have updated `arrangement` first. Shared by the
    /// live orientation (4J-3d) and resolution (4J-3e follow-up) changes.
    private func recreateOwnVirtual(_ m: ContentMonitor, reason: String, toast: String?) {
        m.capture?.stop()
        m.capture = nil
        activeRenderer?.detachCapture(fromMonitorIndex: m.index)
        autoreleasepool { m.virtualDisplay = nil }
        activeRenderer?.setMonitorAspect(index: m.index, monitorAspect(index: m.index, source: .own))
        virtualsParked = false
        parkAttempts = 0
        advanceTopologyGate(by: 0.6)
        Log.info(.config, "monitor #\(m.index) virtual recreate — \(reason)")
        // Diagnostic (4J-3e): dump every renderer quad's aspect/orientation so a
        // "wrong monitor flipped" report can be traced from the file log (the
        // renderer's own print()s don't reach /tmp/XrealPOC2.log).
        if let r = activeRenderer {
            let dump = r.monitors.map { vm -> String in
                let cfg = arrangement.monitors.first { $0.index == vm.index }
                return "#\(vm.index) aspect=\(String(format: "%.2f", vm.aspect))" +
                    "(\(vm.aspect < 1 ? "PORTRAIT-quad" : "landscape-quad")) " +
                    "cfgPortrait=\(cfg?.portrait ?? false) " +
                    "cfg=\(cfg?.widthPoints ?? 0)×\(cfg?.heightPoints ?? 0) " +
                    "curv=\(String(format: "%.2f", vm.curvature))"
            }.joined(separator: " | ")
            Log.info(.config, "renderer quads after recreate: \(dump)")
        }
        if let toast { activeRenderer?.showToast(toast) }
        scheduleArrangementSave()
        refreshMenuState()
    }

    /// TEMP debug (2026-07-09) — snapshot the SETTLED state `after` seconds post a
    /// resolution recreate (i.e. when the user reports "portrait/smallest"), so the
    /// file log shows the ground truth: what the glasses actually mirror, each
    /// render quad's aspect, and whether the render window still frames the
    /// compositor. Pinpoints whether the bad view is the AR quad, a stuck mirror
    /// hijack, or a mis-framed render window.
    private func logPostRecreateState(index: Int, after: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + after) { [weak self] in
            guard let self else { return }
            let comp = self.compositorDisplay?.displayID ?? 0
            let mirrors = self.findGlassesCGDisplay().map { CGDisplayMirrorsDisplay($0.id) } ?? 0
            let quads = self.activeRenderer?.monitors.map { m -> String in
                let a = String(format: "%.2f", m.aspect)
                let orient = m.aspect < 1 ? "P" : "L"
                return "#\(m.index) a=\(a)\(orient) capTgt=\(m.capture?.targetDisplayID ?? 0)"
            }.joined(separator: " ") ?? "?"
            let vd = self.contentMonitors.first { $0.index == index }?.virtualDisplay
            let vdDims = vd.map { "\(CGDisplayPixelsWide($0.displayID))x\(CGDisplayPixelsHigh($0.displayID))" } ?? "nil"
            let win = self.renderWindow?.frame ?? .zero
            let compCG = comp != 0 ? CGDisplayBounds(comp) : .zero
            let winWanted = comp != 0 ? self.appKitFrame(forCGBounds: compCG) : .zero
            Log.info(.config, "POST-RECREATE(+\(Int(after))s) #\(index): " +
                "glassesMirrors=\(mirrors) compositor=\(comp) " +
                "(\(mirrors == comp && comp != 0 ? "MIRROR-OK" : "MIRROR-WRONG")) " +
                "vd#\(index)=\(vdDims) quads=[\(quads)] " +
                "renderWin=\(win) wantedFrame=\(winWanted) " +
                "(\(win == winWanted ? "WIN-OK" : "WIN-MISFRAMED"))")
        }
    }

    /// Set a monitor's persisted portrait flag and DROP its saved macOS desktop
    /// origin (it was for the old shape — 4J-2b rule: park the swapped-dims display
    /// fresh, then save where it lands).
    private func setPortraitFlag(index: Int, portrait: Bool) {
        ensureArrangementCovers(count: index)
        var monitors = arrangement.monitors
        guard let i = monitors.firstIndex(where: { $0.index == index }) else { return }
        monitors[i].portrait = portrait
        monitors[i].macOSOriginX = nil
        monitors[i].macOSOriginY = nil
        arrangement = Arrangement(version: Arrangement.currentVersion,
            monitorCount: arrangement.monitorCount, billboardYawOnly: arrangement.billboardYawOnly,
            monitors: monitors, compositorOriginX: arrangement.compositorOriginX,
            compositorOriginY: arrangement.compositorOriginY,
            distanceKeepsApparentSize: arrangement.distanceKeepsApparentSize)
        arrangementStore.save(arrangement)
    }

    /// The live orientation (from a monitor's virtual display's pixel dims) of
    /// monitor `index`, or false (landscape) for a mirror / absent monitor.
    func monitorIsPortrait(index: Int) -> Bool {
        guard let vd = contentMonitors.first(where: { $0.index == index })?.virtualDisplay
        else { return arrangement?.monitors.first { $0.index == index }?.portrait ?? false }
        return CGDisplayPixelsHigh(vd.displayID) > CGDisplayPixelsWide(vd.displayID)
    }

    /// POC 4J-3d — release any OWN monitor's virtual whose live orientation no
    /// longer matches the (already-seeded) `arrangement`, so the next re-park
    /// recreates it at the swapped dims. Used by applyLayout, which re-parks after.
    private func reconcileOrientationsToArrangement() {
        for m in contentMonitors where m.isOwn {
            guard let vd = m.virtualDisplay else { continue }
            let isPortraitNow = CGDisplayPixelsHigh(vd.displayID) > CGDisplayPixelsWide(vd.displayID)
            let wantPortrait = arrangement.monitors.first { $0.index == m.index }?.portrait ?? false
            guard isPortraitNow != wantPortrait else { continue }
            Log.info(.config, "layout: monitor #\(m.index) orientation change " +
                "(\(isPortraitNow ? "portrait" : "landscape")→\(wantPortrait ? "portrait" : "landscape")) — recreating virtual")
            m.capture?.stop()
            m.capture = nil
            activeRenderer?.detachCapture(fromMonitorIndex: m.index)
            autoreleasepool { m.virtualDisplay = nil }
            activeRenderer?.setMonitorAspect(index: m.index, monitorAspect(index: m.index, source: .own))
        }
    }

    // MARK: - POC 4J-3c zero-real-display / clamshell (Feature A)

    /// Real displays currently online: active, not the glasses, not one of our
    /// virtuals (compositor + content).
    private func realDisplays() -> [GlassesCGInfo] {
        enumerateCGDisplays().filter { d in
            d.isActive && !isGlassesDisplay(d.id) && !isOwnVirtualDisplay(d.id)
        }
    }

    /// The lowest-index OWN monitor's virtual display id — the display we promote
    /// to macOS main when there are no real displays, so the desktop + menu bar
    /// land on Xreal Monitor 1 in the glasses.
    private func zeroRealIntendedMainID() -> CGDirectDisplayID? {
        contentMonitors.first { $0.virtualDisplay != nil }?.virtualDisplay?.displayID
    }

    /// Detect the zero-real-display edge (all real displays gone / a real one
    /// returned) and react: hold/release the display-sleep assertion, and on
    /// real-display RETURN force a re-park so the saved layout is restored against
    /// the returned displays. Called at the tail of the reconfig handler (after
    /// attach). Guardian promotion of Monitor 1 is handled inside the guardian.
    private func updateZeroRealState() {
        guard renderWindow != nil, mirrorConfigured else {
            if pmAssertionHeld { releaseDisplaySleepAssertion(reason: "mirror path down") }
            zeroRealActive = false
            return
        }
        let zeroReal = realDisplays().isEmpty
        if zeroReal, !zeroRealActive {
            zeroRealActive = true
            zeroRealPromoteAttempts = 0
            zeroRealPromoteSuspended = false
            acquireDisplaySleepAssertion(reason: "last real display left")
            updateForbiddenRect()   // disable confinement (cursor now lives on main)
            let mainID = CGMainDisplayID()
            Log.debug(.capture, tag: "pace", "*** ZERO REAL DISPLAYS — main is now id=\(mainID) " +
                "(\(isOwnVirtualDisplay(mainID) ? "our virtual" : "not our virtual")). PROBE: " +
                "MTKView paces to the MAIN display's refresh; with a virtual main that's the " +
                "60 Hz virtual. Confirm streams keep delivering + render loop keeps pacing. ***")
        } else if !zeroReal, zeroRealActive {
            zeroRealActive = false
            zeroRealPromoteAttempts = 0
            zeroRealPromoteSuspended = false
            releaseDisplaySleepAssertion(reason: "real display returned")
            updateForbiddenRect()   // re-enable confinement now that a real main exists
            Log.info(.topology, "real display returned — re-parking to restore saved layout")
            virtualsParked = false
            parkAttempts = 0
            advanceTopologyGate(by: 0.6)
        }
    }

    /// Hold an IOPMAssertion so a closed-lid Mac with no real display keeps
    /// compositing (the glasses still need the virtuals rendered). Idempotent.
    private func acquireDisplaySleepAssertion(reason: String) {
        guard !pmAssertionHeld else { return }
        let name = "Panorama — glasses active, no real display" as CFString
        let rc = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn), name, &pmAssertionID)
        if rc == kIOReturnSuccess {
            pmAssertionHeld = true
            Log.debug(.capture, tag: "pace", "IOPM display-sleep assertion ACQUIRED (\(reason)) id=\(pmAssertionID)")
        } else {
            Log.debug(.capture, tag: "pace", "*** IOPM assertion create FAILED rc=\(rc) ***")
        }
    }

    private func releaseDisplaySleepAssertion(reason: String) {
        guard pmAssertionHeld else { return }
        let rc = IOPMAssertionRelease(pmAssertionID)
        pmAssertionHeld = false
        pmAssertionID = IOPMAssertionID(0)
        Log.debug(.capture, tag: "pace", "IOPM display-sleep assertion RELEASED (\(reason)) rc=\(rc)")
    }

    // MARK: - POC 4J-3a menu-bar state

    /// A snapshot of everything the menu-bar menu renders. Recomputed on every
    /// refresh (state change) and every menu open.
    struct MenuState {
        var glassesConnected: Bool
        var attached: Bool
        var monitorCount: Int
        var maxMonitors: Int
        var moveModeActive: Bool
        var billboardFull: Bool
        var statusText: String
    }

    var menuState: MenuState {
        let attached = renderWindow != nil && mirrorConfigured
        let connected = imu != nil || attached
        let count = contentMonitors.isEmpty ? targetMonitorCount : contentMonitors.count
        let status: String
        if attached {
            status = "Connected · \(count) monitor\(count == 1 ? "" : "s")"
        } else if connected {
            status = "Glasses detected — connecting…"
        } else {
            status = "Glasses not detected"
        }
        return MenuState(
            glassesConnected: connected,
            attached: attached,
            monitorCount: count,
            maxMonitors: maxMonitors,
            moveModeActive: moveModeActive,
            billboardFull: activeRenderer.map { !$0.isBillboardYawOnly } ?? false,
            statusText: status)
    }

    /// Push current state into the menu-bar menu + icon. Called from the attach
    /// state machine (mirror LIVE / teardown), Move Mode toggles, billboard
    /// toggle, and monitor add/remove so the menu is always live.
    func refreshMenuState() {
        menuBar?.refresh()
    }

    /// Open the tabbed Settings window (SwiftUI, hosted). Live-applies via the
    /// command layer; every change persists through the existing stores.
    func openSettings() {
        if settingsWindow == nil {
            let model = SettingsModel(app: self, commands: commands)
            settingsModel = model
            let hosting = NSHostingController(rootView: SettingsView(model: model))
            let window = NSWindow(contentViewController: hosting)
            window.title = "Panorama Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 560, height: 520))
            window.center()
            settingsWindow = window
        }
        settingsModel?.reload()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    /// Curated resolution presets (design reference §B3 — a fixed list, not
    /// free-form). Point sizes; HiDPI backing is 2× (see makeVirtualDisplay).
    static let curatedResolutions: [(label: String, width: Int, height: Int)] = [
        ("5120 × 1440  (ultrawide)", 5120, 1440),
        ("3840 × 1080  (ultrawide)", 3840, 1080),
        ("2560 × 1440", 2560, 1440),
        ("1920 × 1080", 1920, 1080),
    ]

    /// Reveal the log file (Log.filePath) in Finder (About tab).
    func revealLogFile() {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: Log.filePath)])
    }

    /// "Run setup again" (About tab) — clear the flag and reopen onboarding.
    func runSetupAgain() {
        firstRunComplete = false
        showFirstRunWindow()
    }

    /// True once the mirror path is live (used by the first-run "connect" step).
    var isAttached: Bool { renderWindow != nil && mirrorConfigured }

    // MARK: - POC 4J-3b first-run window (Task 3)

    func showFirstRunWindow() {
        if firstRunWindow == nil {
            let hosting = NSHostingController(rootView: FirstRunView(model: FirstRunModel(app: self)))
            let window = NSWindow(contentViewController: hosting)
            window.title = "Welcome"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            firstRunWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        firstRunWindow?.makeKeyAndOrderFront(nil)
    }

    /// Finish (or skip) onboarding: latch the flag, close the window, and — when
    /// finished normally — show the brief in-AR tutorial overlay.
    func completeFirstRun(showTutorial: Bool) {
        firstRunComplete = true
        firstRunWindow?.close()
        firstRunWindow = nil
        if showTutorial { activeRenderer?.showTutorial() }
        Log.info(.config, "first-run complete (tutorial=\(showTutorial))")
    }

    // MARK: - POC 4J-3b Settings-backed preferences

    private let restoreOnConnectKey = "restoreLayoutOnConnect"
    /// "Restore last layout on connect" (Settings Layouts tab, default on). When
    /// off, launch ignores the saved arrangement and starts from defaults.
    var restoreOnConnect: Bool {
        get { UserDefaults.standard.object(forKey: restoreOnConnectKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: restoreOnConnectKey) }
    }

    // MARK: - POC 4J-3f live-resolution mode

    /// How a resolution change is applied while the glasses are live. Two live
    /// candidates (A/B) are being compared on-device; `.reconnect` keeps the
    /// 4J-3e final behavior (persist + toast, apply at the next clean attach).
    enum ResolutionApplyMode: String, CaseIterable {
        /// (A) — DEFAULT, the working path. Full in-process teardown + reattach of
        /// the whole mirror path: the automated equivalent of a quit/relaunch. This
        /// is the ONLY approach that applies a new resolution correctly, because
        /// recreating every display from scratch (clean-attach order) resets
        /// ScreenCaptureKit's display→stream mapping — the surgical single-monitor
        /// path trips FB17797423 (SCK cross-delivers another live display's content
        /// into the rebuilt monitor's stream, pixel-confirmed 2026-07-10). Cost:
        /// ~12–15 s, and the glasses show the native extended desktop (wallpaper)
        /// during the gap (a ~1 s "Adjusting resolution…" cover flashes first; the
        /// render window is down for the rest, so the churn can't be covered).
        case fullRebuild
        /// 4J-3e final: persist + toast, apply on the next clean cold attach.
        case reconnect
        /// (B) — BROKEN, kept only for comparison via the menu-bar selector. Keeps
        /// the compositor + mirror + window alive and rebuilds ONLY the changed
        /// monitor behind a black cover. Instruments as correct (geometry/topology)
        /// but SCK cross-delivers the wrong display's content into the rebuilt
        /// stream (FB17797423) — the panel shows another monitor, letterboxed.
        case liveSurgical

        var label: String {
            switch self {
            case .fullRebuild:  return "Full rebuild (A) — reconnect the whole mirror path"
            case .reconnect:    return "On reconnect — save now, apply on replug/relaunch"
            case .liveSurgical: return "Live (B) — one monitor [BROKEN: SCK cross-delivery]"
            }
        }
    }

    private let resolutionApplyModeKey = "resolutionApplyMode"
    /// Resolution-apply strategy (Settings → Displays). Default = the live
    /// surgical path (B); the wear-test compares it against full rebuild (A).
    var resolutionApplyMode: ResolutionApplyMode {
        // Default flipped to .fullRebuild (POC 4J-3f, 2026-07-10): mode B (surgical)
        // is defeated by FB17797423 (SCK cross-delivers Monitor 3 into the rebuilt
        // monitor's stream, pixel-confirmed) even after restarting all captures.
        // This makes a fresh launch test the in-process full rebuild (A) — the
        // decisive check of whether ANY in-process path clears SCK's stale mapping.
        get { ResolutionApplyMode(rawValue: UserDefaults.standard.string(forKey: resolutionApplyModeKey) ?? "") ?? .fullRebuild }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: resolutionApplyModeKey)
            Log.info(.config, "resolutionApplyMode set → \(newValue.rawValue)")
            refreshMenuState()
        }
    }

    /// Beta 5.0a — runtime log verbosity, bridged to the unified logger. The
    /// setter persists (via Log.minLevel → UserDefaults) and takes effect
    /// immediately for both sinks; refreshing the menu updates its checkmarks.
    /// Reachable from the menu-bar "Log Level" submenu and the Settings About
    /// tab. Default on first run is build-dependent (debug in Debug builds,
    /// info in Release — Task C).
    var logLevel: LogLevel {
        get { Log.minLevel }
        set {
            Log.minLevel = newValue
            refreshMenuState()
        }
    }

    /// (B) The monitor index whose next capture first-frame should END the
    /// "Adjusting resolution…" wait cover, or nil when no live-surgical rebuild is
    /// masking behind it. Set in `setMonitorResolution`, wired into the fresh
    /// capture by `startCapture(for:)`, cleared on the first frame (or when the
    /// cover auto-fades).
    var coverEndMonitorIndex: Int?

    private let firstRunKey = "firstRunComplete"
    /// Set once the onboarding flow finishes (or is skipped); gates the welcome
    /// window at launch. "Run setup again" (Settings) resets it.
    var firstRunComplete: Bool {
        get { UserDefaults.standard.bool(forKey: firstRunKey) }
        set { UserDefaults.standard.set(newValue, forKey: firstRunKey) }
    }

    /// Launch at login via SMAppService (no stored flag — the service is the
    /// source of truth). Failures are logged, not fatal.
    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() }
                else { try SMAppService.mainApp.unregister() }
                Log.info(.config, "launch-at-login -> \(newValue)")
            } catch {
                Log.info(.config, "*** launch-at-login toggle failed: \(error) ***")
            }
        }
    }

    /// Set a monitor's resolution preset. Persisted into the arrangement, then —
    /// when the mirror path is live and the monitor is an OWN virtual — applied per
    /// `resolutionApplyMode` (POC 4J-3f, compared on-device this session):
    /// `.liveSurgical` (B) rebuilds just this monitor behind a black cover;
    /// `.fullRebuild` (A) tears down + reattaches the whole mirror path; `.reconnect`
    /// persists + toasts and applies at the next clean attach. Not attached / a
    /// mirror monitor → just persists; applies on the next attach / return-to-own.
    func setMonitorResolution(index: Int, width: Int, height: Int) {
        ensureArrangementCovers(count: index)
        var monitors = arrangement.monitors
        guard let i = monitors.firstIndex(where: { $0.index == index }) else { return }
        monitors[i].widthPoints = width
        monitors[i].heightPoints = height
        // The saved macOS desktop origin was for the OLD pixel size — drop it so
        // the rebuilt display parks fresh, then persists where it lands (4J-2b rule).
        monitors[i].macOSOriginX = nil
        monitors[i].macOSOriginY = nil
        arrangement = Arrangement(version: Arrangement.currentVersion,
            monitorCount: arrangement.monitorCount, billboardYawOnly: arrangement.billboardYawOnly,
            monitors: monitors, compositorOriginX: arrangement.compositorOriginX,
            compositorOriginY: arrangement.compositorOriginY,
            distanceKeepsApparentSize: arrangement.distanceKeepsApparentSize)
        arrangementStore.save(arrangement)

        // POC 4J-3f: apply per the chosen mode. If the mirror path isn't live, or
        // this monitor isn't an OWN virtual we can rebuild, there's nothing to do
        // now — the new dims come up at the next clean attach (mirror monitor →
        // when it returns to own; not attached → next connect).
        let m = contentMonitors.first { $0.index == index }
        guard mirrorConfigured, compositorDisplay != nil, let m, m.isOwn else {
            Log.info(.config, "monitor #\(index) resolution set to \(width)×\(height) — " +
                "persisted (mirror path not live / not an own virtual; applies on attach)")
            if mirrorConfigured {
                activeRenderer?.showToast("\(width)×\(height) saved — reconnect glasses to apply")
            }
            refreshMenuState()
            return
        }

        switch resolutionApplyMode {
        case .reconnect:
            // 4J-3e final: every live path tried on 26.5 churned the topology in a
            // way that read as "Monitor 1 went portrait/min-res" even though every
            // layer instrumented as correct. This mode keeps that safe fallback —
            // persist + toast; the next clean cold attach applies it.
            Log.info(.config, "monitor #\(index) resolution → \(width)×\(height) (mode=reconnect — applies on replug/relaunch)")
            activeRenderer?.showToast("\(width)×\(height) saved — reconnect glasses to apply")
        case .liveSurgical:
            applyResolutionLiveSurgical(m, index: index, width: width, height: height)
        case .fullRebuild:
            applyResolutionFullRebuild(index: index, width: width, height: height)
        }
        refreshMenuState()
    }

    /// (B) Live-surgical resolution apply. Keep the compositor + glasses mirror +
    /// render window ALIVE, raise the head-locked black "Adjusting resolution…"
    /// cover to mask the topology churn, and rebuild ONLY this monitor's virtual
    /// (recreateOwnVirtual — the same proven path orientation uses). The cover is
    /// ended by the rebuilt monitor's FIRST captured frame (coverEndMonitorIndex,
    /// consumed in startCapture) rather than a fixed timer, so it lifts exactly
    /// when the correct content is on screen — and auto-fades on the renderer's
    /// hold if that frame never lands. The 26.5 mirror-hijack flash is corrected on
    /// the next reconfig event by reassertGlassesMirrorIfNeeded.
    private func applyResolutionLiveSurgical(_ m: ContentMonitor, index: Int, width: Int, height: Int) {
        Log.info(.config, "monitor #\(index) resolution → \(width)×\(height) LIVE-SURGICAL (B) — " +
            "black cover + recreate one virtual")
        activeRenderer?.showAdjustingResolution()
        coverEndMonitorIndex = index
        recreateOwnVirtual(m, reason: "resolution → \(width)×\(height)", toast: nil)
        // Two snapshots: +4 s (topology settled) and +9 s (well after the rebuilt
        // capture goes live, so quad #1's capTgt reflects the STARTED stream, not a
        // pre-start 0). The second is what proves which display feeds each panel.
        logPostRecreateState(index: index, after: 4)
        logPostRecreateState(index: index, after: 9)
    }

    /// (A) Full-rebuild resolution apply — the automated quit/relaunch. Flash the
    /// "Adjusting resolution…" cover for ~1 s FIRST (while the glasses still mirror
    /// the compositor), THEN tear the whole mirror path down and reattach from
    /// scratch so every virtual comes up at its current persisted dims. During the
    /// ~12–15 s rebuild the glasses fall back to the native extended desktop
    /// (wallpaper) — the render window is gone, so the cover can't span the gap.
    private func applyResolutionFullRebuild(index: Int, width: Int, height: Int) {
        Log.info(.config, "monitor #\(index) resolution → \(width)×\(height) FULL-REBUILD (A) — " +
            "1 s cover then teardown+reattach")
        activeRenderer?.showAdjustingResolution()
        // Let the cover paint on the still-live mirror for ~1 s, then rebuild.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self else { return }
            self.showRebuildCover()
            self.rebuildMirrorArchitecture(reason: "resolution #\(index) → \(width)×\(height)")
            self.positionRebuildCover()
        }
        logPostRecreateState(index: index, after: 15)
    }

    /// Raise the stereo wait cover for the teardown→reattach gap. Self-closes
    /// after `rebuildCoverTimeout` if the rebuild never brings a window up.
    private func showRebuildCover() {
        rebuildCover?.close()
        rebuildCover = RebuildCoverWindow(message: "Adjusting resolution…\nKeep your head still")
        rebuildCoverGeneration += 1
        let generation = rebuildCoverGeneration
        positionRebuildCover()
        Log.info(.config, "rebuild cover shown")
        DispatchQueue.main.asyncAfter(deadline: .now() + rebuildCoverTimeout) { [weak self] in
            guard let self, self.rebuildCoverGeneration == generation, self.rebuildCover != nil else { return }
            Log.info(.config, "rebuild cover timed out after \(Int(self.rebuildCoverTimeout))s — closing")
            self.closeRebuildCover()
        }
    }

    /// Keep the cover over whatever the glasses show right now: their own
    /// extended desktop once un-mirrored, or the display they mirror (the new
    /// compositor, or a virtual 26.5 briefly hijacked them onto). Called on every
    /// settled reconfig.
    private func positionRebuildCover() {
        guard let cover = rebuildCover, let glasses = findGlassesCGDisplay() else { return }
        let master = CGDisplayMirrorsDisplay(glasses.id)
        let shown = master != kCGNullDirectDisplay ? master : glasses.id
        cover.show(frame: appKitFrame(forCGBounds: CGDisplayBounds(shown)))
    }

    private func closeRebuildCover() {
        guard let cover = rebuildCover else { return }
        cover.close()
        rebuildCover = nil
        rebuildCoverGeneration += 1
        Log.info(.config, "rebuild cover closed")
    }

    // MARK: - POC 4J-3b layout slots (Task 2)

    /// (id, name) pairs for the menu-bar submenu + settings table.
    var layoutList: [(id: UUID, name: String)] { layouts.map { ($0.id, $0.name) } }

    var canSaveLayout: Bool { layouts.count < LayoutStore.maxSlots }

    /// Capture the current arrangement (AR placement + macOS origins + count +
    /// resolutions) into a new named slot.
    func saveCurrentLayout(name: String) {
        guard canSaveLayout else {
            Log.info(.config, "save layout ignored — at slot cap (\(LayoutStore.maxSlots))")
            return
        }
        let snap = rebuildArrangementFromRenderer() ?? arrangement!
        layouts.append(Layout(id: UUID(), name: name, arrangement: snap))
        layoutStore.save(layouts)
        refreshMenuState()
        Log.info(.config, "saved layout '\(name)' (count=\(snap.monitorCount))")
    }

    /// Apply a saved slot: step the monitor count via the tested add/remove
    /// machinery, push every monitor's AR placement + billboard from the slot,
    /// then re-park so the macOS desktop order follows too.
    func applyLayout(id: UUID) {
        guard let layout = layouts.first(where: { $0.id == id }) else { return }
        let target = layout.arrangement
        let count = min(maxMonitors, max(1, target.monitorCount))

        // Seed the arrangement (resolutions + saved macOS origins) BEFORE the
        // count change so any newly-created display is parked with the slot's
        // identity, then step the count.
        arrangement = normalizedArrangement(target, count: count)
        setMonitorCount(count)

        // Force AR placement + billboard from the slot (per-monitor so live
        // captures aren't disturbed). These fire onArrangementChanged → save.
        if let r = activeRenderer {
            for m in target.monitors where m.index <= count {
                r.setMonitorPosition(index: m.index, x: m.x, y: m.y)
                r.setMonitorScale(index: m.index, m.scale)
                r.setMonitorRoll(index: m.index, degrees: m.rollDegrees ?? 0)   // 4J-3d
                r.setMonitorCurvature(index: m.index, m.curvature ?? 0)         // 4J-3e
            }
            r.billboardMode = target.billboardYawOnly ? .yawOnly : .full
        }

        // Re-seed (the per-monitor saves above rebuilt `arrangement` from the
        // renderer, which preserves origins) then re-park so the desktop order
        // matches the slot. Same path add/remove already uses.
        arrangement = normalizedArrangement(target, count: count)
        arrangementStore.save(arrangement)
        // 4J-3d: release any own monitor whose orientation differs from the slot
        // so the re-park below rebuilds its virtual at the swapped dims.
        reconcileOrientationsToArrangement()
        virtualsParked = false
        parkAttempts = 0
        advanceTopologyGate(by: 0.6)
        refreshMenuState()
        Log.info(.config, "applied layout '\(layout.name)' (count=\(count))")
    }

    func renameLayout(id: UUID, to name: String) {
        guard let i = layouts.firstIndex(where: { $0.id == id }) else { return }
        layouts[i].name = name
        layoutStore.save(layouts)
        refreshMenuState()
    }

    func deleteLayout(id: UUID) {
        layouts.removeAll { $0.id == id }
        layoutStore.save(layouts)
        refreshMenuState()
    }

    // MARK: - POC 4J-3b settings snapshot (read model)

    struct MonitorSettings: Identifiable {
        var id: Int { index }
        var index: Int
        var enabled: Bool
        var isTail: Bool        // the last enabled — the only removable one
        var canEnable: Bool     // the next empty slot — the only addable one
        var widthPoints: Int
        var heightPoints: Int
        var x: Float
        var y: Float
        var scale: Float
        // BETA 5.2a: distance from the eye, in positive metres (= −worldPosition.z).
        // Drives the Displays distance stepper; reference (1.0×) = 2.0 m.
        var depthMeters: Float
        // POC 4J-3c: nil = own (extended desktop); a fingerprint = mirroring that
        // real display. Drives the per-monitor Source picker.
        var mirrorFingerprint: DisplayFingerprint?
        // POC 4J-3d: cosmetic AR roll (degrees) + display orientation. `isOwn`
        // gates the rotate-90° control (a mirror monitor's shape follows the real
        // display, so orientation isn't ours to set).
        var rollDegrees: Float
        var portrait: Bool
        var isOwn: Bool
        // POC 4J-3e: curvature 0…1 (0 = flat). Drives the Displays curve slider.
        var curvature: Float
    }

    struct SettingsSnapshot {
        var monitors: [MonitorSettings]
        var maxMonitors: Int
        var attached: Bool
        var billboardFull: Bool
        var restoreOnConnect: Bool
        var resolutionApplyMode: ResolutionApplyMode
        var launchAtLogin: Bool
        var moveSensitivity: Float
        var statusText: String
        var appVersion: String
        var logPath: String
        var renderFPS: Double
        var layouts: [(id: UUID, name: String)]
        // POC 4J-3c: the REAL displays a monitor may mirror (own is always offered
        // implicitly by the UI). Empty when nothing but our virtuals + glasses.
        var mirrorSources: [MirrorSourceOption]
        // BETA 5.2a: the global apparent-size mode for distance changes.
        var distanceKeepsApparentSize: Bool
        // BETA 5.2y: the gaze-zoom feel (analog / fixed-hold / fixed-toggle).
        var gazeZoomMode: Renderer.GazeZoomMode
        // Beta 5.0a: runtime log verbosity (About tab picker).
        var logLevel: LogLevel
    }

    /// Everything the Settings window renders, read fresh from live state.
    var settingsSnapshot: SettingsSnapshot {
        let attached = renderWindow != nil && mirrorConfigured
        let count = contentMonitors.isEmpty ? targetMonitorCount : contentMonitors.count
        let r = activeRenderer
        var mons: [MonitorSettings] = []
        for n in 1...maxMonitors {
            let cfg = arrangement?.monitors.first { $0.index == n }
            let live = r?.monitors.first { $0.index == n }
            // Live source when attached, else the saved one.
            let source: MonitorSource = attached ? monitorSource(index: n) : (cfg?.monitorSource ?? .own)
            let fp: DisplayFingerprint? = { if case .mirror(let f) = source { return f }; return nil }()
            mons.append(MonitorSettings(
                index: n,
                enabled: n <= count,
                isTail: n == count,
                canEnable: n == count + 1,
                widthPoints: cfg?.widthPoints ?? defaultMonitorWidthPoints,
                heightPoints: cfg?.heightPoints ?? defaultMonitorHeightPoints,
                x: live?.worldPosition.x ?? cfg?.x ?? 0,
                y: live?.worldPosition.y ?? cfg?.y ?? 0,
                scale: live?.scale ?? cfg?.scale ?? 1.0,
                depthMeters: -(live?.worldPosition.z ?? cfg?.z ?? wallDepth),
                mirrorFingerprint: fp,
                rollDegrees: live?.rollDegrees ?? cfg?.rollDegrees ?? 0,
                portrait: attached ? monitorIsPortrait(index: n) : (cfg?.portrait ?? false),
                isOwn: fp == nil,
                curvature: live?.curvature ?? cfg?.curvature ?? 0))
        }
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "?"
        let build = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "?"
        return SettingsSnapshot(
            monitors: mons, maxMonitors: maxMonitors, attached: attached,
            billboardFull: r.map { !$0.isBillboardYawOnly } ?? false,
            restoreOnConnect: restoreOnConnect, resolutionApplyMode: resolutionApplyMode,
            launchAtLogin: launchAtLogin,
            moveSensitivity: moveModeSensitivity,
            statusText: menuState.statusText,
            appVersion: "\(version) (\(build))",
            logPath: Log.filePath,
            renderFPS: r?.measuredFPS ?? 0,
            layouts: layoutList,
            mirrorSources: availableMirrorSources(),
            distanceKeepsApparentSize: r?.distanceKeepsApparentSize
                ?? arrangement?.distanceKeepsApparentSize ?? false,
            gazeZoomMode: gazeZoomMode,
            logLevel: logLevel)
    }

    /// Re-assert the render window's frame from the compositor's CURRENT
    /// bounds. A guardian fix that moves the main display back to (0,0)
    /// re-bases the whole global coordinate space, silently invalidating
    /// the frame the window was built with.
    private func repositionRenderWindowIfNeeded() {
        guard let window = renderWindow, let comp = compositorDisplay else { return }
        // A coordinate-space re-base also moves the compositor's CG bounds,
        // so keep the cursor-confinement rect in sync before touching the
        // window frame.
        updateForbiddenRect()
        let frame = appKitFrame(forCGBounds: CGDisplayBounds(comp.displayID))
        if window.frame != frame {
            Log.info(.attach, "compositor moved — re-framing window \(window.frame) -> \(frame)")
            window.setFrame(frame, display: true)
        }
    }

    // MARK: - POC 4I teardown

    /// Tear the mirror architecture down in reverse order of construction.
    /// Serves both mid-session unplug (glasses already gone — the hardware
    /// mirror died with them) and app termination (glasses still online —
    /// release the mirror WITH a same-transaction glasses mode restore;
    /// probe trap 2: un-mirroring alone wedges the slave's mode and
    /// subsequent mode-sets return CGError(0) as silent no-ops).
    private func teardownMirrorArchitecture(reason: String) {
        guard compositorDisplay != nil || !contentMonitors.isEmpty || renderWindow != nil else {
            Log.info(.attach, tag: "teardown", "nothing to tear down reason=\(reason)")
            return
        }
        Log.info(.attach, tag: "teardown", "begin reason=\(reason)")

        // POC 4J-3a: exit Move Mode FIRST — releasing the captured mouse is the
        // one thing that must never be skipped on any teardown path (unplug,
        // quit, disconnect). Idempotent; a no-op if we weren't in the mode.
        exitMoveMode()

        // POC 4J-2: flush the arrangement synchronously before anything is
        // released, so the user's last nudge/resize survives quit/unplug even
        // if the debounce timer hadn't fired.
        flushArrangement()

        // POC 4J-1: drop cursor confinement + global hotkeys first — the
        // compositor rect they guard is about to disappear, and no event tap
        // must survive the session.
        eventTap.stop()

        // POC 4J-3c: stop the render-window front-guard + release the display-sleep
        // assertion — the mirror path is going away.
        stopRenderWindowGuard()
        releaseDisplaySleepAssertion(reason: "teardown")
        zeroRealActive = false

        // Capture first — the source displays are about to disappear. Stop
        // every stream and drop the renderer's texture refs.
        for m in contentMonitors { m.capture?.stop() }
        currentGameViewController?.renderer?.detachAllCaptures()

        // Render window down; hand the GameViewController back to the
        // storyboard window so a reconnect can re-host it.
        if let window = renderWindow {
            window.orderOut(nil)
            if let storyboardWindow = NSApp.windows.first(where: { $0 !== window }),
               let vc = window.contentViewController as? GameViewController {
                window.contentViewController = nil
                storyboardWindow.contentViewController = vc
            }
            renderWindow = nil
        }

        // Release the mirror + restore the glasses' native SBS mode in ONE
        // transaction (only possible while the glasses are still online).
        if mirrorConfigured, let glasses = findGlassesCGDisplay() {
            var configRef: CGDisplayConfigRef?
            if CGBeginDisplayConfiguration(&configRef) == .success, let config = configRef {
                var rc = CGConfigureDisplayMirrorOfDisplay(config, glasses.id, kCGNullDirectDisplay)
                Log.info(.attach, tag: "teardown", "un-mirror glasses rc=\(rc.rawValue)")
                if let native = glassesNativeSBSMode(glasses.id) {
                    _ = CGConfigureDisplayWithDisplayMode(config, glasses.id, native, nil)
                }
                rc = CGCompleteDisplayConfiguration(config, .forSession)
                Log.info(.attach, tag: "teardown", "un-mirror complete rc=\(rc.rawValue)")
            }
        }
        mirrorConfigured = false
        virtualsParked = false
        parkAttempts = 0
        originWriteInFlight = false
        rendererConfigured = false

        // Probe 10 sharp edge: these references ARE the displays' lifetimes,
        // and a lingering autoreleased strong ref kept a probe display alive
        // for the whole process life. Drop ALL of them inside an explicit
        // autoreleasepool so they're gone (≤1 s) deterministically.
        autoreleasepool {
            contentMonitors.removeAll()
            compositorDisplay = nil
        }
        Log.info(.attach, tag: "teardown", "\(targetMonitorCount) content + compositor virtual displays released")

        // POC 4J-3a: reflect the detached state in the menu bar.
        refreshMenuState()
    }

    /// POC 4J-3f (A) — full-path rebuild: tear the whole mirror architecture down,
    /// then re-enter the attach state machine so every virtual (compositor +
    /// content) is recreated at its CURRENT persisted dims. The automated
    /// equivalent of a quit/relaunch: rock-solid but ~12–15 s, and the glasses
    /// show the native extended desktop (wallpaper) during the gap. The glasses
    /// stay online (only the mirror is released), so a reconfig event isn't
    /// guaranteed to re-enter attach — advanceTopologyGate kicks the state machine
    /// once WindowServer has settled the released topology; each step re-arms the
    /// gate + recheck from there. (Removed after the 4J-3e session; re-added for
    /// the 4J-3f A/B comparison.)
    private func rebuildMirrorArchitecture(reason: String) {
        Log.info(.attach, tag: "teardown", "full rebuild begin — \(reason)")
        teardownMirrorArchitecture(reason: "rebuild: \(reason)")
        advanceTopologyGate(by: 0.8)
    }

    // MARK: - PACE-1 companion

    /// The LG main display silently reverts to 50 Hz (observed in the AV-6
    /// session and again at the start of the 4I probes). MTKView paces the
    /// render loop to the MAIN display, so a 50 Hz main puts a 33 ms hitch
    /// on the glasses 10×/s. Log loudly and restore a 60 Hz mode with
    /// identical pixel and point dimensions if one exists. The full pacing
    /// fix (CVDisplayLink bound to the glasses) remains a deferred plan item.
    private func enforceMainDisplaySixtyHz() {
        let main = CGMainDisplayID()
        guard let mode = CGDisplayCopyDisplayMode(main) else { return }
        let rr = mode.refreshRate
        if rr == 0 || abs(rr - 60.0) < 0.5 {
            Log.debug(.capture, tag: "pace", "main display id=\(main) refresh=\(rr) — OK")
            return
        }
        Log.debug(.capture, tag: "pace", "*** MAIN DISPLAY AT \(rr) Hz, NOT 60 — glasses will judder " +
                         "(MTKView paces to main). Attempting restore. ***")
        guard let modes = CGDisplayCopyAllDisplayModes(main, nil) as? [CGDisplayMode],
              let target = modes.first(where: {
                  abs($0.refreshRate - 60.0) < 0.5
                      && $0.pixelWidth == mode.pixelWidth && $0.pixelHeight == mode.pixelHeight
                      && $0.width == mode.width && $0.height == mode.height
              }) else {
            Log.debug(.capture, tag: "pace", "no matching 60 Hz mode found — fix manually in System Settings")
            return
        }
        var configRef: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configRef) == .success, let config = configRef else { return }
        let rc = CGConfigureDisplayWithDisplayMode(config, main, target, nil)
        let done = CGCompleteDisplayConfiguration(config, .permanently)
        Log.debug(.capture, tag: "pace", "restore 60 Hz: configure rc=\(rc.rawValue) complete(.permanently) rc=\(done.rawValue)")
    }

    /// The glasses' native SBS mode: 3840×1080 pixels at 1× (3840 POINTS wide).
    /// Matching on pixels alone also matches the HiDPI duplicate (1920×540
    /// points, same 3840×1080 backing) — picking that one on a rebuild left the
    /// glasses reading 1920 wide, so attach kept asking for an SBS engage that
    /// was already latched and waited forever (Air, 2026-11-02 22:56).
    private func glassesNativeSBSMode(_ id: CGDirectDisplayID) -> CGDisplayMode? {
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue!] as CFDictionary
        guard let modes = CGDisplayCopyAllDisplayModes(id, opts) as? [CGDisplayMode] else { return nil }
        return modes
            .filter { $0.pixelWidth == 3840 && $0.pixelHeight == 1080 && $0.width == 3840 }
            .max(by: { $0.refreshRate < $1.refreshRate })
    }

    /// Glasses physically in SBS (3840 px backing) but in the HiDPI 1920×540
    /// mode → switch them back to the 1× native mode. Returns true if a fix
    /// was submitted (the setMode reconfig re-enters attach).
    private func repairScaledSBSModeIfNeeded(_ id: CGDirectDisplayID) -> Bool {
        guard let current = CGDisplayCopyDisplayMode(id),
              current.pixelWidth == 3840, current.width != 3840,
              let native = glassesNativeSBSMode(id) else { return false }
        var configRef: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configRef) == .success, let config = configRef else { return false }
        let rc = CGConfigureDisplayWithDisplayMode(config, id, native, nil)
        let done = CGCompleteDisplayConfiguration(config, .forSession)
        Log.info(.attach, "attach: glasses in SBS but scaled mode \(current.width)x\(current.height) — " +
            "restoring native 3840x1080 rc=\(rc.rawValue) complete rc=\(done.rawValue)")
        return done == .success
    }

    /// The glasses left the online display list while the architecture is up.
    /// A real unplug (USB gone too) tears down at once, as before. If the
    /// glasses' USB device is still attached it's a WindowServer replay blip,
    /// not an unplug: hold everything for `displayDropGrace` and only tear down
    /// if the display is still missing then.
    private func handleGlassesDisplayGone() {
        if displayDropPending { return }   // a grace check is already scheduled
        guard isGlassesUSBAttached() else {
            Log.info(.topology, tag: "reconfig", "glasses gone (USB gone too) — tearing down mirror architecture")
            tearDownForDisconnect()
            return
        }
        displayDropPending = true
        displayDropGeneration += 1
        let generation = displayDropGeneration
        Log.info(.topology, tag: "reconfig", "glasses display dropped but USB still attached — " +
            "holding architecture \(displayDropGrace)s before deciding")
        Log.info(.system, tag: "env", "at display drop: \(Diagnostics.stateLine())")
        DispatchQueue.main.asyncAfter(deadline: .now() + displayDropGrace) { [weak self] in
            guard let self, self.displayDropPending, self.displayDropGeneration == generation else { return }
            self.displayDropPending = false
            if self.findGlassesCGDisplay() != nil {
                Log.info(.topology, tag: "reconfig", "glasses display back after grace — architecture kept")
                self.attachToGlasses()
                self.reassertGlassesMirrorIfNeeded()
            } else {
                Log.info(.topology, tag: "reconfig", "glasses display still gone after " +
                    "\(self.displayDropGrace)s grace — tearing down mirror architecture")
                self.tearDownForDisconnect()
            }
        }
    }

    private func tearDownForDisconnect() {
        displayDropPending = false
        displayDropGeneration += 1
        mirrorRepointTimes.removeAll()
        Log.info(.system, tag: "env", "at disconnect: \(Diagnostics.stateLine())")
        Diagnostics.noteDisconnect()
        teardownMirrorArchitecture(reason: "reconfig:disconnect")
        sbsEngaged = false
        teardownIMU()
    }

    /// Is the glasses' USB device (XREAL Air 2 Pro, VID 0x3318 / PID 0x0432 —
    /// the ids the Rust driver opens) still in the IORegistry? The USB side
    /// stays up through a DisplayPort-level drop, so it tells an unplug apart
    /// from a WindowServer replay blip.
    private func isGlassesUSBAttached() -> Bool {
        guard let matching = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary? else { return false }
        matching["idVendor"] = 0x3318
        matching["idProduct"] = 0x0432
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return false
        }
        defer { IOObjectRelease(iterator) }
        let service = IOIteratorNext(iterator)
        guard service != 0 else { return false }
        IOObjectRelease(service)
        return true
    }

    /// Forwarded from the C-callback trampoline. Re-runs the attach state
    /// machine, and tears the mirror architecture down on a TRUE disconnect
    /// (the glasses' fingerprint left the online list — a mirror-slave
    /// stays online, so mirror transactions never read as disconnects).
    fileprivate func handleDisplayReconfiguration(
        display: CGDirectDisplayID,
        flags: CGDisplayChangeSummaryFlags
    ) {
        let glassesPresent = findGlassesCGDisplay() != nil
        let architectureUp = compositorDisplay != nil || !contentMonitors.isEmpty || renderWindow != nil
        Log.info(.topology, tag: "reconfig",
            "handle display=\(display) flags=[\(describeFlags(flags))] " +
            "glassesPresent=\(glassesPresent) architectureUp=\(architectureUp) " +
            "mirrorConfigured=\(mirrorConfigured) imuInit=\(imu != nil) sbsEngaged=\(sbsEngaged)"
        )

        // Disconnect: the glasses are gone. Tear the whole architecture
        // down (window, mirror state, virtual displays), reset the SBS
        // latch, and tear down the IMU. The reconfig events for a replug
        // rebuild everything from scratch — and the guardian pass at the
        // top of attach handles the scramble replay our teardown triggers.
        if terminating { return }

        if architectureUp, !glassesPresent {
            handleGlassesDisplayGone()
        } else if glassesPresent, displayDropPending {
            displayDropPending = false
            displayDropGeneration += 1
            Log.info(.topology, tag: "reconfig", "glasses display back within grace — architecture kept")
        }

        // A display appearing is a fresh chance for the IMU: give it a full
        // retry budget. Launching before plugging in used to burn all 10
        // retries while nothing was connected, then the one try at plug-in
        // raced the HID enumeration and nothing ever retried again.
        if imu == nil, flags.contains(.addFlag), !imuInitInFlight {
            imuRetryCount = 0
        }

        // Try to (re)init the IMU on any display change while it's not yet
        // running. The helper is idempotent and self-serializing.
        if imu == nil {
            Log.info(.attach, "handleReconfig: imu==nil, calling tryInit")
            tryInitializeIMU()
        }

        // FIX-1: the callback fires both before (.beginConfigurationFlag)
        // and after each change. The guardian and attach must only look at
        // settled post-change state (per audit H3, displays can transiently
        // read wrong mid-change), so stop here on the "before" event.
        if flags.contains(.beginConfigurationFlag) {
            return
        }

        // FIX-1 Step 1 — fingerprint every display on the events that
        // change identity or topology, so replug/SBS cycles show whether
        // the glasses' UUID is stable.
        if !flags.isDisjoint(with: [.addFlag, .removeFlag, .setModeFlag, .setMainFlag,
                                    .mirrorFlag, .unMirrorFlag, .enabledFlag, .disabledFlag]) {
            logDisplayInventory(context: "reconfig:\(describeFlags(flags))")
        }

        attachToGlasses()
        positionRebuildCover()

        // POC 4J-3e follow-up: correct a 26.5 glasses-mirror hijack (onto a
        // just-created content virtual during a live recreate) on EVERY settled
        // reconfig event, so it self-heals within one event instead of waiting for
        // the 1.5 s render-window guard — that's the ~1 s "flat, head-locked wrong
        // monitor" flash a resolution/orientation change showed (wear-test).
        reassertGlassesMirrorIfNeeded()

        // POC 4J-3c (Feature B): a real display leaving may orphan a mirror
        // monitor (its source is gone) → auto-revert it to own. Guarded like the
        // user-rearrange capture so our own transactions don't false-trigger.
        if flags.contains(.removeFlag) {
            revertOrphanedMirrorsIfNeeded()
        }

        // POC 4J-3c (Feature A): detect the zero-real-display edge (all real
        // displays gone / a real one returned) and react — display-sleep
        // assertion + re-park on return. After attach so it sees settled state.
        updateZeroRealState()

        // POC 4J-2b: after attach's guardian has had its say, a .moved on one
        // of our own virtual displays that we DIDN'T cause is the user
        // rearranging monitors in System Settings — remember it. Ordered AFTER
        // attachToGlasses so a scramble replay (which the guardian corrects,
        // setting guardianInFlight) is excluded from being saved as intent.
        captureUserRearrangementIfNeeded(display: display, flags: flags)
    }
}
