//
//  AppDelegate.swift
//  XrealPOC2
//

import Cocoa
import CoreGraphics
import IOKit
import simd

// All POC log lines route through pocLog so we can see ordering and timing
// when the user wears the lenses and reproduces the issue. POC 4F's
// "POC4F[t=...]" prefix is preserved for the pieces of the state machine
// that survive into POC 4H (IMU init/retry, SBS engage). POC 4H-specific
// lines use poc4hLog with a tag (capture / capture-fail / reconfig / mode /
// enum / attach / timing) so they're easy to filter out from the noisy
// per-frame [draw]/[capture] logs.
let pocLogStart = CFAbsoluteTimeGetCurrent()

// Mirror every POC log line to /tmp/XrealPOC2.log (truncated at each
// launch) so the log can be read from outside Xcode — the wear-test
// assistant tails this file instead of asking the user to paste the
// Xcode console. Writes are serialized with a lock (pocLog is called
// from background queues too).
private let pocLogFileLock = NSLock()
private let pocLogFileHandle: FileHandle? = {
    let path = "/tmp/XrealPOC2.log"
    FileManager.default.createFile(atPath: path, contents: nil)
    return FileHandle(forWritingAtPath: path)
}()

// FIX-1 hang fix (observed 2026-07-06): with Xcode's log redirection,
// stdout is a pipe — when Xcode stops draining it during a display
// transition, an unbuffered print() blocks forever and froze the main
// thread mid-reconfig (sampled: __write_nocancel under LogRedirectWrite,
// 3+ minutes). Print on a serial background queue so a stalled console
// can only delay console output, never the app. The file write stays
// synchronous so /tmp/XrealPOC2.log is always current, even at a crash.
private let pocLogStdoutQueue = DispatchQueue(label: "poc.log.stdout", qos: .utility)

private func pocEmit(_ line: String) {
    if let handle = pocLogFileHandle,
       let data = (line + "\n").data(using: .utf8) {
        pocLogFileLock.lock()
        handle.write(data)
        pocLogFileLock.unlock()
    }
    pocLogStdoutQueue.async {
        print(line)
    }
}

/// Async stdout-only print for periodic heartbeat logs ([draw], [capture],
/// pollIMU, [stability]) that don't belong in /tmp/XrealPOC2.log. Same
/// rationale as pocEmit: a synchronous print can block its thread when
/// Xcode's console pipe stops draining.
func pocPrint(_ line: String) {
    pocLogStdoutQueue.async {
        print(line)
    }
}

func pocLog(_ message: String) {
    let dt = CFAbsoluteTimeGetCurrent() - pocLogStart
    pocEmit(String(format: "POC4F[t=%7.3fs] %@", dt, message))
}

func poc4hLog(_ tag: String, _ message: String) {
    let dt = CFAbsoluteTimeGetCurrent() - pocLogStart
    pocEmit(String(format: "POC4H[t=%7.3fs][%@] %@", dt, tag, message))
}

func fix1Log(_ message: String) {
    let dt = CFAbsoluteTimeGetCurrent() - pocLogStart
    pocEmit(String(format: "FIX1[t=%7.3fs] %@", dt, message))
}

func av6Log(_ tag: String, _ message: String) {
    let dt = CFAbsoluteTimeGetCurrent() - pocLogStart
    pocEmit(String(format: "AV6[t=%7.3fs][%@] %@", dt, tag, message))
}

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
    poc4hLog("reconfig", "callback display=\(display) flags=[\(describeFlags(flags))]")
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

@main
class AppDelegate: NSObject, NSApplicationDelegate {

    private var imu: XrealIMU?
    // All xreal_init calls run on this thread — see FFIWorkThread doc.
    private let ffiThread = FFIWorkThread()
    private var pollTimer: Timer?
    private var startTime: CFAbsoluteTime = 0
    private var screenCapture: ScreenCapture?

    // POC 4H — the CGDirectDisplayID we currently hold exclusively, if any.
    // Set after a successful CGDisplayCaptureWithOptions; nil after release
    // (disconnect or termination). Used as the lifecycle latch and as the
    // argument to CGDisplayRelease on teardown.
    private var capturedDisplayID: CGDirectDisplayID?

    // POC 4I probe 7 (TEMPORARY) — mirror-path latency wear-test. Active when
    // launched with POC4I_MIRROR=1: instead of capturing the glasses, we
    // create a 3840×1080 virtual display, hardware-mirror the glasses onto
    // it, and put the render window on the virtual display. The retained
    // object IS the virtual display's lifetime.
    private let poc4iMirrorMode = ProcessInfo.processInfo.environment["POC4I_MIRROR"] == "1"
    private var poc4iVirtualDisplay: CGVirtualDisplay?
    private var poc4iMirrorConfigured = false

    // POC 4H — the borderless window we built on the captured display. Owns
    // the GameViewController for the duration of capture. The storyboard's
    // original titled window is orderOut'd at launch and never re-shown;
    // its contentViewController gets re-parented onto this window once
    // capture succeeds.
    private var captureWindow: KeyableBorderlessWindow?

    // The GameViewController migrates between windows during the app's
    // lifecycle (storyboard window at launch → captureWindow after capture
    // → back on disconnect), so any code that needs it must search all
    // windows instead of guessing NSApp.windows.first — that guess is what
    // left the IMU unwired when capture won the race against IMU init
    // (audit bug C1, reproduced 2026-07-01).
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

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Diagnostic: disable stdout buffering so prints flush immediately.
        // When Xcode runs the app, stdout can be block-buffered, hiding
        // streaming output behind a multi-KB flush threshold.
        setbuf(stdout, nil)
        pocLog("applicationDidFinishLaunching")

        // FIX-1 Step 1 — baseline fingerprint of every display at launch,
        // before any guardian/attach activity touches the arrangement.
        logDisplayInventory(context: "launch")

        // POC 4H D1 defense: ensure a crash or ungraceful exit can't leave
        // a display stuck in our capture. Quartz already auto-releases on
        // normal process exit, but registering this is cheap insurance.
        atexit {
            CGReleaseAllDisplays()
        }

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

        if let vc = currentGameViewController {
            startScreenCapture(renderer: vc.renderer)
        }

        // POC 4F — listen for display add/remove/reconfigure events so we
        // can react when the glasses appear (SBS engaging takes 500-1500
        // ms after the HID command is issued). The initial sweep below
        // covers the case where the glasses were already in SBS at launch.
        CGDisplayRegisterReconfigurationCallback(displayReconfigCallback, nil)
        pocLog("registered display reconfig callback")
        attachToGlasses()
    }

    func applicationWillTerminate(_ notification: Notification) {
        poc4iTeardownMirror()
        releaseCapturedDisplayIfNeeded(reason: "applicationWillTerminate")
    }

    // MARK: - Screen capture (POC 4B)

    private func startScreenCapture(renderer: Renderer?) {
        guard let renderer = renderer else {
            print("Screen capture skipped: renderer not available")
            return
        }
        do {
            let capture = try ScreenCapture(device: renderer.device)
            self.screenCapture = capture
            renderer.screenCapture = capture
            // start() is async and may block briefly on TCC permission
            // prompts. Run it on a Task so applicationDidFinishLaunching
            // doesn't stall. If permission is denied (or any other error),
            // the renderer keeps using the POC 4A static test image as
            // its texture source — the app stays functional.
            Task {
                do {
                    try await capture.start()
                } catch {
                    print("Screen capture failed to start: \(error.localizedDescription)")
                    print("Falling back to static test image. Grant Screen Recording permission in System Settings → Privacy & Security and relaunch.")
                }
            }
        } catch {
            print("Screen capture init failed: \(error.localizedDescription)")
        }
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
            pocLog("tryInit: skipped (imu already initialized)")
            return
        }
        guard !imuInitInFlight else {
            pocLog("tryInit: skipped (init already in flight)")
            return
        }
        pocLog("tryInit: dispatching XrealIMU() to ffi thread (attempt #\(imuRetryCount + 1))")
        imuInitInFlight = true
        ffiThread.async { [weak self] in
            let initStart = CFAbsoluteTimeGetCurrent()
            let newIMU: XrealIMU
            do {
                newIMU = try XrealIMU()
            } catch {
                let dt = CFAbsoluteTimeGetCurrent() - initStart
                pocLog(String(format: "tryInit: XrealIMU() FAILED after %.3fs — error=\(error)", dt))
                DispatchQueue.main.async {
                    self?.imuInitInFlight = false
                    self?.scheduleIMURetry()
                }
                return
            }
            let initDt = CFAbsoluteTimeGetCurrent() - initStart
            pocLog(String(format: "tryInit: XrealIMU() succeeded in %.3fs", initDt))

            DispatchQueue.main.async {
                guard let self = self else { return }
                self.imu = newIMU
                self.startTime = CFAbsoluteTimeGetCurrent()
                self.startIMUPolling()
                if let vc = self.currentGameViewController {
                    vc.renderer?.imu = newIMU
                    pocLog("tryInit: published IMU on main, wired into renderer")
                } else {
                    pocLog("tryInit: published IMU on main (no renderer view yet)")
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
            pocLog("tryInit: retry budget exhausted (\(imuRetryCount) attempts) — giving up until next reconfig event")
            return
        }
        imuRetryCount += 1
        pocLog("tryInit: scheduling retry #\(imuRetryCount) in \(imuRetryInterval)s")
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
            pocLog("engageSBS: skipped (already engaged this session)")
            return
        }
        guard let imu = imu else {
            pocLog("engageSBS: deferred (IMU not yet initialized) — will retry when IMU comes up")
            return
        }
        sbsEngaged = true
        pocLog("engageSBS: dispatching xreal_set_display_mode(SBS) to background")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let start = CFAbsoluteTimeGetCurrent()
            do {
                try imu.setDisplayMode(.modeSBS3D)
                let dt = CFAbsoluteTimeGetCurrent() - start
                pocLog(String(format: "engageSBS: returned OK in %.3fs (OLED will switch in ~500-1500ms)", dt))
            } catch {
                let dt = CFAbsoluteTimeGetCurrent() - start
                pocLog(String(format: "engageSBS: FAILED after %.3fs — error=\(error)", dt))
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
        pocLog("teardownIMU: invoked (imu was \(imu != nil ? "set" : "nil"))")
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
            pocPrint(line)
        } else {
            // Diagnostic: surface when latestQuaternion() returns nil (rc=-4).
            // Per xreal_imu.h, -4 means "no samples received yet" and should be
            // transient. Persistent nils indicate the IMU thread stalled.
            pocPrint(String(format: "t=%.1fs q=nil (rc=-4 no fresh sample)", t))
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
            pocLog("CGGetOnlineDisplayList (count) failed rc=\(rc.rawValue) count=\(count)")
            return []
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        rc = CGGetOnlineDisplayList(count, &ids, &count)
        guard rc == .success else {
            pocLog("CGGetOnlineDisplayList (fill) failed rc=\(rc.rawValue)")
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

    /// Find any glasses-shaped CG display. SBS mode is 3840×1080; 2D mode is
    /// 1920×1080. We disambiguate "2D-mode glasses" from "user's other
    /// 1920×1080 monitor" by checking whether the display is in the desktop
    /// arrangement (NSScreen.screens). A freshly-attached wired display that
    /// is not yet arranged is almost certainly the glasses pending SBS.
    private func findGlassesCGDisplay() -> GlassesCGInfo? {
        let displays = enumerateCGDisplays()
        for d in displays {
            pocLog("CG display id=\(d.id) \(d.width)x\(d.height) active=\(d.isActive)")
        }
        let arrangedIDs = Set(NSScreen.screens.compactMap { screen -> CGDirectDisplayID? in
            let key = NSDeviceDescriptionKey("NSScreenNumber")
            return (screen.deviceDescription[key] as? NSNumber)?.uint32Value
        })
        // Prefer SBS mode (already at the right resolution — capture-ready).
        if let sbs = displays.first(where: { $0.width == 3840 && $0.height == 1080 }) {
            return sbs
        }
        // Fallback: any 1920×1080 CG display not in the desktop arrangement
        // (= glasses still in 2D mode, waiting for SBS engage).
        return displays.first { d in
            d.width == 1920 && d.height == 1080 && !arrangedIDs.contains(d.id)
        }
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
            guard !isGlassesDisplay(d.id),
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
            fix1Log("[inventory:\(context)] id=\(id) uuid=\(uuid) " +
                "vendor=\(CGDisplayVendorNumber(id)) model=\(CGDisplayModelNumber(id)) " +
                "serial=\(CGDisplaySerialNumber(id)) " +
                "\(CGDisplayPixelsWide(id))x\(CGDisplayPixelsHigh(id)) " +
                "main=\(CGDisplayIsMain(id)) mirrors=\(CGDisplayMirrorsDisplay(id)) " +
                "active=\(CGDisplayIsActive(id))")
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
        guard capturedDisplayID == nil else { return false }
        guard !guardianInFlight else {
            fix1Log("guardian: own change still settling — deferring attach to re-check")
            return true
        }

        let displays = enumerateCGDisplays()
        let mirrorSlaves = displays.filter {
            CGDisplayMirrorsDisplay($0.id) != kCGNullDirectDisplay
        }
        let staleModes = staleMirrorModeDisplays(in: displays)
        let glasses = findGlassesCGDisplay() // nil while glasses are a mirror slave
        let glassesIsMain = glasses.map { CGDisplayIsMain($0.id) != 0 } ?? false

        guard !mirrorSlaves.isEmpty || glassesIsMain || !staleModes.isEmpty else { return false }

        // Snapshot the scrambled state BEFORE fixing it — this is the
        // Step 1 evidence of what macOS restored on this plug-in.
        logDisplayInventory(context: "pre-normalize")
        fix1Log("guardian: fixing — mirrorSlaves=\(mirrorSlaves.map(\.id)) " +
            "staleModes=\(staleModes.map(\.display.id)) " +
            "glassesIsMain=\(glassesIsMain) glassesID=\(glasses.map { String($0.id) } ?? "unidentified")")

        var configRef: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configRef) == .success, let config = configRef else {
            fix1Log("guardian: CGBeginDisplayConfiguration FAILED — leaving arrangement as-is")
            return false
        }

        for slave in mirrorSlaves {
            let rc = CGConfigureDisplayMirrorOfDisplay(config, slave.id, kCGNullDirectDisplay)
            fix1Log("guardian: un-mirror id=\(slave.id) rc=\(rc.rawValue)")
            // Breaking the mirror does not restore the slave's own video
            // mode — it stays in the master's mode (the Samsung was left
            // at the glasses' 3840×1080 after un-mirroring, 2026-07-06).
            // Restore the default mode in the same transaction. Skip the
            // glasses: their mode is EDID/SBS-controlled, not ours to set.
            if !isGlassesDisplay(slave.id), let def = defaultDisplayMode(for: slave.id) {
                let rcMode = CGConfigureDisplayWithDisplayMode(config, slave.id, def, nil)
                fix1Log("guardian: restore default mode id=\(slave.id) " +
                    "-> \(def.pixelWidth)x\(def.pixelHeight)@\(def.refreshRate) rc=\(rcMode.rawValue)")
            }
        }

        // Heal displays already left stale by an earlier dissolved mirror
        // (e.g. the state persisted from before this app launch).
        for (stale, def) in staleModes where !mirrorSlaves.contains(where: { $0.id == stale.id }) {
            let rc = CGConfigureDisplayWithDisplayMode(config, stale.id, def, nil)
            fix1Log("guardian: reset stale mirror-mode id=\(stale.id) " +
                "-> \(def.pixelWidth)x\(def.pixelHeight)@\(def.refreshRate) rc=\(rc.rawValue)")
        }

        if let glasses, glassesIsMain {
            let others = displays.filter { $0.id != glasses.id && $0.isActive }
            let currentMain = CGMainDisplayID()
            let intendedMain = others.first { $0.id == currentMain }
                ?? others.max { $0.width * $0.height < $1.width * $1.height }
            if let intendedMain {
                let rcMain = CGConfigureDisplayOrigin(config, intendedMain.id, 0, 0)
                // Right of ALL real displays: the sum of their widths is a
                // guaranteed-clear x even if their exact post-transaction
                // origins shift (CG places origins as close as possible to
                // the request without overlap).
                let rightEdge = others.reduce(Int32(0)) { $0 + Int32($1.width) }
                let rcGlasses = CGConfigureDisplayOrigin(config, glasses.id, rightEdge, 0)
                fix1Log("guardian: main -> id=\(intendedMain.id) " +
                    "(\(intendedMain.width)x\(intendedMain.height)) rc=\(rcMain.rawValue); " +
                    "glasses origin -> (\(rightEdge),0) rc=\(rcGlasses.rawValue)")
            } else {
                fix1Log("guardian: glasses are main but no other active display found — skipping main fix")
            }
        }

        guardianInFlight = true
        let rc = CGCompleteDisplayConfiguration(config, .permanently)
        fix1Log("guardian: CGCompleteDisplayConfiguration(.permanently) rc=\(rc.rawValue)")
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
            fix1Log("guardian: settle window over — re-checking arrangement")
            self.logDisplayInventory(context: "post-normalize")
            self.attachToGlasses()
        }
        return true
    }

    // MARK: - POC 4H exclusive capture flow

    /// POC 4H replacement for POC 4F's attach state machine. The shape is
    /// much simpler — capture replaces the multi-step "bring into
    /// arrangement → un-mirror → wait → position" dance because the captured
    /// display is *removed* from the arrangement entirely (which is POC 4H's
    /// headline goal). Driven by app launch, reconfig callbacks, and IMU
    /// init completion; each call does at most one step:
    ///
    ///   no glasses CG display                    -> wait for next reconfig
    ///   glasses present at width != 3840         -> engageSBS, wait
    ///   glasses at 3840×1080 + not captured      -> CGDisplayCaptureWithOptions
    ///   captured + no render window              -> build borderless window
    ///                                               on CGDisplayBounds and
    ///                                               re-host GameViewController
    ///
    /// Capture failure honors POC 4H decision D1: log loudly with
    /// `POC4H[capture-fail]` and stop. No runtime fallback to POC 4F's
    /// in-arrangement pattern; the user wants ground-truth on which
    /// hardware/macOS configs capture works on.
    fileprivate func attachToGlasses() {
        // POC 4I probe 7 (TEMPORARY): mirror path replaces guardian+capture.
        if poc4iMirrorMode {
            attachViaMirror()
            return
        }
        guard captureWindow == nil else {
            pocLog("attach: skipped (capture window already up)")
            return
        }
        // Step 0 (FIX-1 guardian): undo macOS's scrambled per-topology
        // restore (mirroring in either direction, glasses as main) before
        // anything else touches the displays. If a change was submitted —
        // or one is still settling — bail; the settle re-check re-enters
        // this function against a sane arrangement.
        if normalizeDisplayConfigurationIfNeeded() {
            return
        }
        guard let glasses = findGlassesCGDisplay() else {
            pocLog("attach: no glasses-shaped CG display found — waiting")
            return
        }
        pocLog("attach: glasses CG id=\(glasses.id) \(glasses.width)x\(glasses.height) active=\(glasses.isActive)")

        // Step 1: not yet SBS → engage. The reconfig event from the EDID
        // change will re-enter this function and we'll take the capture
        // branch.
        if glasses.width != 3840 {
            pocLog("attach: glasses not yet in SBS (3840×1080) — requesting SBS engage")
            engageSBSIfReady()
            return
        }

        // Step 2: take exclusive ownership of the glasses display. The
        // option is `kCGCaptureNoOptions` (= 0). The "no-fill" alternative
        // is deprecated in the macOS 26.4 SDK (POC 4H verification §6.3);
        // the initial black-fill flash is overwritten by the first Metal
        // frame anyway.
        if capturedDisplayID == nil {
            poc4hLog("capture", "calling CGDisplayCaptureWithOptions(id=\(glasses.id), .noOptions)")
            let rc = CGDisplayCaptureWithOptions(glasses.id, CGCaptureOptions(rawValue: 0))
            guard rc == .success else {
                // POC 4H D1 — fail loudly, no fallback. Leave sbsEngaged
                // latched so we don't ping-pong on the next reconfig event.
                poc4hLog("capture-fail",
                    "CGDisplayCaptureWithOptions FAILED rc=\(rc.rawValue) " +
                    "(id=\(glasses.id) \(glasses.width)×\(glasses.height)) — " +
                    "stopping POC 4H attach; not falling back to POC 4F pattern"
                )
                return
            }
            capturedDisplayID = glasses.id
            poc4hLog("capture", "owning glasses display id=\(glasses.id)")

            // Phase C — confirm post-capture state matches expectations.
            let postBounds = CGDisplayBounds(glasses.id)
            poc4hLog("mode",
                "post-capture CGDisplayBounds=\(postBounds) " +
                "pixelsWide=\(CGDisplayPixelsWide(glasses.id)) " +
                "pixelsHigh=\(CGDisplayPixelsHigh(glasses.id))"
            )
            let stillEnumerated = enumerateCGDisplays().contains { $0.id == glasses.id }
            let stillActive = CGDisplayIsActive(glasses.id) != 0
            poc4hLog("enum",
                "post-capture CG sees glasses id=\(glasses.id): enumerated=\(stillEnumerated) active=\(stillActive)"
            )
        }

        // Step 3: build the borderless render window at the captured
        // display's CG bounds, sitting at CGShieldingWindowLevel() (the
        // level the capture shield itself uses — SDL2's capture path picks
        // the same level; POC 4H verification §8.1/§8.4). Do NOT use
        // .statusBar (POC 4F's pre-capture workaround) or
        // kCGMainMenuWindowLevel+1 (SDL3's no-capture model).
        //
        // Coordinate flip: CGDisplayBounds is CG-space (top-left origin,
        // Y down); NSWindow frames are AppKit-space (bottom-left origin,
        // Y up). Passing CG bounds straight through put the window
        // entirely BELOW the glasses panel — the user saw only the black
        // capture shield ("glasses look off", observed 2026-07-01). Flip
        // via the main display's height, same conversion SDL2's
        // Cocoa_GetDisplayBounds uses.
        let cgBounds = CGDisplayBounds(capturedDisplayID!)
        let mainCGHeight = CGDisplayBounds(CGMainDisplayID()).height
        let bounds = CGRect(
            x: cgBounds.origin.x,
            y: mainCGHeight - cgBounds.origin.y - cgBounds.height,
            width: cgBounds.width,
            height: cgBounds.height
        )
        poc4hLog("attach", "window frame: CG bounds=\(cgBounds) -> AppKit frame=\(bounds) (mainCGHeight=\(mainCGHeight))")
        let window = KeyableBorderlessWindow(
            contentRect: bounds,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.backgroundColor = .black
        window.hasShadow = false
        window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))

        // Move the GameViewController off the storyboard window and onto
        // ours. The storyboard window was orderOut'd at launch; we extract
        // its contentViewController and re-host it here so the existing
        // MTKView + Renderer instance (with the wired SCKit capture and
        // IMU) continues running uninterrupted.
        let storyboardWindow = NSApp.windows.first { $0 !== window }
        if let storyboardWindow,
           let vc = storyboardWindow.contentViewController as? GameViewController {
            storyboardWindow.contentViewController = nil
            window.contentViewController = vc
            // Assigning a contentViewController makes AppKit resize the
            // window to the VC's view size (the storyboard's 800×600),
            // shrinking our render to a corner of the captured display
            // (observed 2026-07-01). Re-assert the display bounds after
            // the re-host so the MTKView fills the full 3840×1080 panel.
            window.setFrame(bounds, display: true)
        } else {
            poc4hLog("attach", "WARNING — could not find storyboard GameViewController to re-host; " +
                                "render window may be empty")
        }

        window.makeKeyAndOrderFront(nil)
        captureWindow = window
        poc4hLog("attach",
            "borderless window installed on captured display — frame=\(window.frame) " +
            "level=\(CGShieldingWindowLevel()) (= CGShieldingWindowLevel)"
        )
    }

    // MARK: - POC 4I probe 7 mirror path (TEMPORARY — delete after wear-test)

    /// Alternate attach flow for the mirror-path latency wear-test
    /// (POC4I_MIRROR=1): create a 3840×1080@60 virtual display, hardware-
    /// mirror the glasses onto it, render on the virtual display. No FIX-1
    /// guardian (it would dissolve our mirror), no CGDisplayCapture (mutually
    /// exclusive with mirroring, and virtual-display work silently fails
    /// under a held capture — probe 4). Re-entrant: each call does one step,
    /// display-reconfig events and asyncAfter re-enter until live.
    private func attachViaMirror() {
        guard captureWindow == nil else { return }
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        CGGetOnlineDisplayList(16, &ids, &count)
        let online = Array(ids[0..<Int(count)])
        guard let glasses = online.first(where: { isGlassesDisplay($0) }) else {
            poc4hLog("4I-mirror", "no glasses online — waiting")
            return
        }
        // Step 1: SBS must be engaged before we mirror (3840 px wide).
        if poc4iVirtualDisplay == nil && CGDisplayPixelsWide(glasses) != 3840 {
            poc4hLog("4I-mirror", "glasses at \(CGDisplayPixelsWide(glasses))px — engaging SBS")
            engageSBSIfReady()
            return
        }
        // Step 2: create the virtual display, then let it register (probe
        // notes: force-hidpi settle delay before mirror config).
        if poc4iVirtualDisplay == nil {
            let desc = CGVirtualDisplayDescriptor()
            desc.setDispatchQueue(DispatchQueue.main)
            desc.name = "POC4I Mirror Source"
            desc.vendorID = 0x4D49
            desc.productID = 0x5252
            desc.serialNum = 0x0007
            desc.maxPixelsWide = 3840
            desc.maxPixelsHigh = 1080
            desc.sizeInMillimeters = CGSize(width: 895, height: 252)
            desc.redPrimary = CGPoint(x: 0.680, y: 0.320)
            desc.greenPrimary = CGPoint(x: 0.265, y: 0.690)
            desc.bluePrimary = CGPoint(x: 0.150, y: 0.060)
            desc.whitePoint = CGPoint(x: 0.3127, y: 0.3290)
            guard let vd = CGVirtualDisplay(descriptor: desc) else {
                poc4hLog("4I-mirror", "CGVirtualDisplay init FAILED")
                return
            }
            let settings = CGVirtualDisplaySettings()
            settings.hiDPI = 0
            settings.modes = [CGVirtualDisplayMode(width: 3840, height: 1080, refreshRate: 60)!]
            let ok = vd.apply(settings)
            poc4hLog("4I-mirror", "virtual display created id=\(vd.displayID) applySettings=\(ok)")
            guard ok else { return }
            poc4iVirtualDisplay = vd
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.attachViaMirror()
            }
            return
        }
        guard let vd = poc4iVirtualDisplay else { return }
        // Step 3: glasses hardware-mirror the virtual display. Same
        // transaction also un-hijacks any real monitor the scrambled
        // arrangement pulled into mirroring our new virtual (the Samsung
        // does this on every new-display creation on this machine), and
        // restores its default mode (FIX-1 lesson).
        if !poc4iMirrorConfigured {
            var cfg: CGDisplayConfigRef?
            var rc = CGBeginDisplayConfiguration(&cfg)
            for d in online where d != glasses && CGDisplayMirrorsDisplay(d) == vd.displayID {
                rc = CGConfigureDisplayMirrorOfDisplay(cfg, d, kCGNullDirectDisplay)
                poc4hLog("4I-mirror", "un-hijack id=\(d) rc=\(rc.rawValue)")
                if let def = defaultDisplayMode(for: d) {
                    _ = CGConfigureDisplayWithDisplayMode(cfg, d, def, nil)
                }
            }
            rc = CGConfigureDisplayMirrorOfDisplay(cfg, glasses, vd.displayID)
            poc4hLog("4I-mirror", "mirror glasses(\(glasses)) <- virtual(\(vd.displayID)) rc=\(rc.rawValue)")
            let done = CGCompleteDisplayConfiguration(cfg, .forSession)
            poc4hLog("4I-mirror", "complete rc=\(done.rawValue)")
            guard done == .success else { return }
            poc4iMirrorConfigured = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.attachViaMirror()
            }
            return
        }
        // Step 4: render window on the VIRTUAL display (same window recipe
        // as the capture path, including the CG→AppKit Y flip).
        let cgBounds = CGDisplayBounds(vd.displayID)
        let mainCGHeight = CGDisplayBounds(CGMainDisplayID()).height
        let bounds = CGRect(
            x: cgBounds.origin.x,
            y: mainCGHeight - cgBounds.origin.y - cgBounds.height,
            width: cgBounds.width,
            height: cgBounds.height
        )
        poc4hLog("4I-mirror", "window on virtual: CG=\(cgBounds) -> AppKit=\(bounds)")
        let window = KeyableBorderlessWindow(
            contentRect: bounds,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.backgroundColor = .black
        window.hasShadow = false
        window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        let storyboardWindow = NSApp.windows.first { $0 !== window }
        if let storyboardWindow,
           let vc = storyboardWindow.contentViewController as? GameViewController {
            storyboardWindow.contentViewController = nil
            window.contentViewController = vc
            window.setFrame(bounds, display: true)
        } else {
            poc4hLog("4I-mirror", "WARNING — no GameViewController to re-host")
        }
        window.makeKeyAndOrderFront(nil)
        captureWindow = window
        poc4hLog("4I-mirror",
            "mirror path LIVE — rendering on virtual id=\(vd.displayID), glasses hardware-mirror it")
    }

    /// Mirror-path teardown: un-mirror + restore the glasses' SBS mode in
    /// ONE transaction (FIX-1 lesson: mode restore must ride the same
    /// transaction or the slave wedges), THEN release the virtual display
    /// object last (force-hidpi ordering).
    private func poc4iTeardownMirror() {
        guard poc4iMirrorMode else { return }
        if poc4iMirrorConfigured,
           let glasses = enumerateCGDisplays().first(where: { isGlassesDisplay($0.id) })?.id {
            var cfg: CGDisplayConfigRef?
            _ = CGBeginDisplayConfiguration(&cfg)
            var rc = CGConfigureDisplayMirrorOfDisplay(cfg, glasses, kCGNullDirectDisplay)
            poc4hLog("4I-mirror", "teardown un-mirror rc=\(rc.rawValue)")
            let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue!] as CFDictionary
            if let modes = CGDisplayCopyAllDisplayModes(glasses, opts) as? [CGDisplayMode],
               let native = modes.filter({ $0.pixelWidth == 3840 && $0.pixelHeight == 1080 })
                                 .max(by: { $0.refreshRate < $1.refreshRate }) {
                _ = CGConfigureDisplayWithDisplayMode(cfg, glasses, native, nil)
            }
            rc = CGCompleteDisplayConfiguration(cfg, .forSession)
            poc4hLog("4I-mirror", "teardown complete rc=\(rc.rawValue)")
            poc4iMirrorConfigured = false
        }
        poc4iVirtualDisplay = nil
    }

    /// Forwarded from the C-callback trampoline. Re-runs the attach state
    /// machine, and tears down on a TRUE disconnect (captured display went
    /// inactive). Uses `CGDisplayIsActive` for liveness (POC 4H verification
    /// §6.3 — the older per-display capture-state predicate has been
    /// deprecated since 10.9 and shouldn't be used to test our own capture
    /// state anyway; the source of truth is our `capturedDisplayID` latch).
    fileprivate func handleDisplayReconfiguration(
        display: CGDirectDisplayID,
        flags: CGDisplayChangeSummaryFlags
    ) {
        let glassesPresent = findGlassesCGDisplay() != nil
        let capturedStillActive = capturedDisplayID.map { CGDisplayIsActive($0) != 0 } ?? false
        poc4hLog("reconfig",
            "handle display=\(display) flags=[\(describeFlags(flags))] " +
            "glassesPresent=\(glassesPresent) captured=\(capturedDisplayID.map(String.init) ?? "nil") " +
            "capturedStillActive=\(capturedStillActive) imuInit=\(imu != nil) sbsEngaged=\(sbsEngaged)"
        )

        // Disconnect: we owned a display and it's gone or inactive. Release
        // the capture, drop the window, reset the SBS latch, and tear down
        // the IMU. The reconfig event for a replug will re-init from scratch.
        if capturedDisplayID != nil, !capturedStillActive || !glassesPresent {
            poc4hLog("reconfig", "captured display gone or inactive — tearing down")
            releaseCapturedDisplayIfNeeded(reason: "reconfig:disconnect")
            captureWindow?.orderOut(nil)
            // Hand the GameViewController back to the storyboard window
            // before dropping our window, so a clean reconnect can find it
            // via NSApp.windows.first?.contentViewController.
            if let storyboardWindow = NSApp.windows.first(where: { $0 !== captureWindow }),
               let vc = captureWindow?.contentViewController as? GameViewController {
                captureWindow?.contentViewController = nil
                storyboardWindow.contentViewController = vc
            }
            captureWindow = nil
            sbsEngaged = false
            teardownIMU()
        }

        // Try to (re)init the IMU on any display change while it's not yet
        // running. The helper is idempotent and self-serializing.
        if imu == nil {
            pocLog("handleReconfig: imu==nil, calling tryInit")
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
    }

    /// Release any currently-held captured display. Safe to call when
    /// nothing is captured. Logs an empty-op no-message in that case so
    /// the wear-test log shows the release sequence ran at termination.
    private func releaseCapturedDisplayIfNeeded(reason: String) {
        guard let id = capturedDisplayID else {
            poc4hLog("capture", "release skipped (nothing captured) reason=\(reason)")
            return
        }
        let rc = CGDisplayRelease(id)
        poc4hLog("capture", "CGDisplayRelease(id=\(id)) rc=\(rc.rawValue) reason=\(reason)")
        capturedDisplayID = nil
    }
}
