//
//  AppDelegate.swift
//  XrealPOC2
//

import Cocoa
import CoreGraphics
import simd

// All POC4F log lines route through this so we can see ordering and timing
// when the user wears the lenses and reproduces the issue.
private let pocLogStart = CFAbsoluteTimeGetCurrent()
func pocLog(_ message: String) {
    let dt = CFAbsoluteTimeGetCurrent() - pocLogStart
    print(String(format: "POC4F[t=%7.3fs] %@", dt, message))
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
    // The callback fires several times per reconfig event (one per change
    // flag). Funnel all of them through a single handler that re-scans
    // NSScreen.screens; debouncing happens implicitly because the handler
    // is idempotent.
    pocLog("reconfig callback: display=\(display) flags=[\(describeFlags(flags))]")
    DispatchQueue.main.async {
        (NSApp.delegate as? AppDelegate)?.handleDisplayReconfiguration(
            display: display, flags: flags
        )
    }
}

@main
class AppDelegate: NSObject, NSApplicationDelegate {

    private var imu: XrealIMU?
    private var pollTimer: Timer?
    private var startTime: CFAbsoluteTime = 0
    private var screenCapture: ScreenCapture?

    // True once we've successfully moved the renderer window onto the
    // glasses display. Prevents repeated re-positioning on every flag
    // the reconfig callback emits.
    private var attachedToGlassesScreen = false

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

        // Window has to exist before anything else (the storyboard already
        // created it). We may or may not be able to find the glasses
        // display yet — see attachToGlassesDisplayIfAvailable().
        configureWindow(on: NSScreen.main ?? NSScreen.screens[0])

        // POC 4D — hide the macOS menu bar while this app is foregrounded.
        // Otherwise the menu strip is visible across the top of the glasses
        // display and bleeds into the AR view. `.hideMenuBar` requires
        // `.hideDock` to be set in the same options set — passing it alone
        // throws NSInvalidArgumentException. Both bars return automatically
        // when the app loses focus or quits.
        NSApplication.shared.presentationOptions = [.hideMenuBar, .hideDock]

        // Kick off the first IMU init attempt. If the glasses are already
        // plugged in this will succeed immediately; if they're not, the
        // display reconfig callback will retry on the next add event.
        tryInitializeIMU()

        if let vc = NSApp.windows.first?.contentViewController as? GameViewController {
            startScreenCapture(renderer: vc.renderer)
        }

        // POC 4F — listen for display add/remove/reconfigure events so we
        // can react when the glasses appear (SBS engaging takes 500-1500
        // ms after the HID command is issued). The initial sweep below
        // covers the case where the glasses were already in SBS at launch.
        CGDisplayRegisterReconfigurationCallback(displayReconfigCallback, nil)
        pocLog("registered display reconfig callback")
        attachToGlassesDisplayIfAvailable()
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

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }

    // MARK: - IMU lifecycle (POC 3A / 4F)

    /// Initialize the IMU (HID side). On success, immediately fire the
    /// SBS engage FFI — we know the glasses are physically connected
    /// because xreal_init opened their HID handle, so it's safe to send
    /// the MCU command without first identifying which CG display ID
    /// they correspond to. The resulting EDID change triggers a reconfig
    /// callback, after which `attach` can find the 3840×1080 NSScreen and
    /// move the window. On failure, schedule a delayed retry — the HID
    /// side can lag the display side by a few hundred ms on plug-in.
    private func tryInitializeIMU() {
        guard imu == nil else {
            pocLog("tryInit: skipped (imu already initialized)")
            return
        }
        guard !imuInitInFlight else {
            pocLog("tryInit: skipped (init already in flight)")
            return
        }
        pocLog("tryInit: dispatching XrealIMU() to background (attempt #\(imuRetryCount + 1))")
        imuInitInFlight = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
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
                if let vc = NSApp.windows.first?.contentViewController as? GameViewController {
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
                self.attachToGlassesDisplayIfAvailable()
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
        if let vc = NSApp.windows.first?.contentViewController as? GameViewController {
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
            print(line)
        } else {
            // Diagnostic: surface when latestQuaternion() returns nil (rc=-4).
            // Per xreal_imu.h, -4 means "no samples received yet" and should be
            // transient. Persistent nils indicate the IMU thread stalled.
            print(String(format: "t=%.1fs q=nil (rc=-4 no fresh sample)", t))
        }
    }

    // MARK: - Display detection (Step 2 / POC 4F)

    private struct GlassesCGInfo {
        let id: CGDirectDisplayID
        let width: Int
        let height: Int
        /// 0 if this display is the master (or unmirrored). Otherwise the
        /// CGDirectDisplayID of the master it's slaved to.
        let mirrorsDisplay: CGDirectDisplayID
        let isActive: Bool
    }

    /// CG-level enumeration of every online display, including ones that
    /// are slaved as mirror destinations (and therefore hidden from
    /// `NSScreen.screens`). This is what `findGlassesScreen()` used to do
    /// via NSScreen, but POC 4F discovered that when the glasses plug in,
    /// macOS auto-mirrors them to an existing display — making them
    /// invisible to NSScreen. The CG list still sees them.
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
                mirrorsDisplay: CGDisplayMirrorsDisplay(id),
                isActive: CGDisplayIsActive(id) != 0
            )
        }
    }

    /// Find any glasses-shaped CG display. SBS mode is 3840×1080; 2D mode
    /// is 1920×1080. We disambiguate "2D-mode glasses" from "user's other
    /// 1920×1080 monitor" by checking whether the display is in the desktop
    /// arrangement (NSScreen.screens). macOS Sequoia leaves freshly-attached
    /// wired displays in an "online but not arranged" state until the user
    /// clicks Extend in the menu bar; the user's normal monitor is already
    /// arranged. So a 1920×1080 CG display that has no corresponding
    /// NSScreen is almost certainly the glasses waiting to be activated.
    private func findGlassesCGDisplay() -> GlassesCGInfo? {
        let displays = enumerateCGDisplays()
        for d in displays {
            pocLog("CG display id=\(d.id) \(d.width)x\(d.height) mirrorsOf=\(d.mirrorsDisplay) active=\(d.isActive)")
        }
        let arrangedIDs = Set(NSScreen.screens.compactMap { screen -> CGDirectDisplayID? in
            let key = NSDeviceDescriptionKey("NSScreenNumber")
            return (screen.deviceDescription[key] as? NSNumber)?.uint32Value
        })
        // Prefer SBS mode (already at the right resolution).
        if let sbs = displays.first(where: { $0.width == 3840 && $0.height == 1080 }) {
            return sbs
        }
        // Fallback: any 1920×1080 CG display that's not in the arrangement.
        return displays.first { d in
            d.width == 1920 && d.height == 1080 && !arrangedIDs.contains(d.id)
        }
    }

    /// Pull a CG display into the desktop arrangement by setting its origin
    /// to the right of all currently-arranged displays. macOS Sequoia
    /// leaves wired external displays in "online but not arranged" state
    /// by default — this is what the menu bar "Extend" click does. After
    /// this completes, the display should appear in `NSScreen.screens`.
    private func bringGlassesIntoArrangement(_ displayID: CGDirectDisplayID) -> Bool {
        pocLog("activate: bringing CG display \(displayID) into arrangement")
        var config: CGDisplayConfigRef?
        let beginResult = CGBeginDisplayConfiguration(&config)
        guard beginResult == .success, let cfg = config else {
            pocLog("activate: CGBeginDisplayConfiguration FAILED rc=\(beginResult.rawValue)")
            return false
        }
        // Drop any mirror state.
        let mirrorRC = CGConfigureDisplayMirrorOfDisplay(cfg, displayID, kCGNullDirectDisplay)
        if mirrorRC != .success {
            pocLog("activate: un-mirror sub-step rc=\(mirrorRC.rawValue) (continuing)")
        }
        // Place it to the right of the rightmost arranged display.
        let rightmostX = Int32(NSScreen.screens.map { Int($0.frame.maxX) }.max() ?? 0)
        let originRC = CGConfigureDisplayOrigin(cfg, displayID, rightmostX, 0)
        if originRC != .success {
            pocLog("activate: CGConfigureDisplayOrigin FAILED rc=\(originRC.rawValue) — cancelling")
            CGCancelDisplayConfiguration(cfg)
            return false
        }
        let completeRC = CGCompleteDisplayConfiguration(cfg, .permanently)
        pocLog("activate: CGCompleteDisplayConfiguration rc=\(completeRC.rawValue) (success=0)")
        return completeRC == .success
    }

    /// Returns the NSScreen with the given CGDirectDisplayID, or nil if
    /// none of the active NSScreens correspond to it (e.g. because it's
    /// currently mirrored — mirrored displays don't appear in
    /// `NSScreen.screens`).
    private func nsScreen(for cgID: CGDirectDisplayID) -> NSScreen? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        return NSScreen.screens.first {
            ($0.deviceDescription[key] as? NSNumber)?.uint32Value == cgID
        }
    }

    // MARK: - Auto-attach to glasses display (POC 4F)

    /// State machine driven by app launch, reconfig callbacks, and IMU init
    /// completion. Each call does at most one step toward the goal of
    /// "renderer window on a 3840×1080 glasses NSScreen":
    ///
    ///   - Glasses not visible to CG at all       → wait.
    ///   - Glasses CG display not in arrangement  → activate via CGConfigure.
    ///   - Glasses in arrangement at 1920×1080    → engage SBS via FFI.
    ///   - Glasses in arrangement at 3840×1080    → move window. Done.
    ///
    /// Each step triggers a CG reconfig event, which calls this function
    /// again with new state. The activate-before-SBS ordering is intentional:
    /// POC 4F observed that engaging SBS while the display is OUT of the
    /// arrangement causes macOS to drop the display entirely. Activating it
    /// first gives macOS a chance to track the EDID change as a mode update
    /// rather than a disconnect.
    fileprivate func attachToGlassesDisplayIfAvailable() {
        guard !attachedToGlassesScreen else {
            pocLog("attach: skipped (already attached)")
            return
        }
        guard let glasses = findGlassesCGDisplay() else {
            pocLog("attach: no glasses-shaped CG display found — waiting")
            return
        }

        let screen = nsScreen(for: glasses.id)
        pocLog("attach: glasses CG id=\(glasses.id) \(glasses.width)x\(glasses.height) mirrorsOf=\(glasses.mirrorsDisplay) active=\(glasses.isActive) inArrangement=\(screen != nil)")

        // Step 1: not in the desktop arrangement → activate it.
        if screen == nil {
            pocLog("attach: glasses not in arrangement — activating via CGConfigureDisplayOrigin")
            _ = bringGlassesIntoArrangement(glasses.id)
            return
        }

        // Step 2: in arrangement but still in 2D (1920×1080) → engage SBS.
        if glasses.width == 1920 && glasses.height == 1080 {
            pocLog("attach: glasses in arrangement at 2D mode — requesting SBS engage")
            engageSBSIfReady()
            return
        }

        // Step 3: in arrangement at 3840×1080 → move window. Done.
        if glasses.width == 3840 && glasses.height == 1080 {
            configureWindow(on: screen!)
            attachedToGlassesScreen = true
            pocLog("attach: complete — renderer window now on glasses display \"\(screen!.localizedName)\"")
            return
        }

        pocLog("attach: unexpected glasses dimensions \(glasses.width)x\(glasses.height) — no action")
    }

    /// Forwarded from the C-callback trampoline. Re-runs the attach check
    /// whenever any display add/remove/reconfigure event fires.
    fileprivate func handleDisplayReconfiguration(
        display: CGDirectDisplayID,
        flags: CGDisplayChangeSummaryFlags
    ) {
        let glassesCG = findGlassesCGDisplay()
        let glassesPresent = glassesCG != nil
        pocLog("handleReconfig: display=\(display) flags=[\(describeFlags(flags))] glassesPresent=\(glassesPresent) attached=\(attachedToGlassesScreen) imuInit=\(imu != nil) sbsEngaged=\(sbsEngaged)")

        // Only tear down on a TRUE disconnect, signalled by losing a display
        // we'd previously fully attached to. During the activate→engage
        // dance the glasses can transiently disappear from `findGlassesCG`
        // (e.g. between the SBS engage and the new 3840×1080 device
        // appearing in CG), and tearing down then would derail the next
        // step.
        if attachedToGlassesScreen, !glassesPresent {
            pocLog("handleReconfig: previously-attached glasses display disappeared — tearing down")
            attachedToGlassesScreen = false
            sbsEngaged = false
            teardownIMU()
        }

        // Try to (re)init the IMU on any display change while it's not yet
        // running. The helper is idempotent and self-serializing.
        if imu == nil {
            pocLog("handleReconfig: imu==nil, calling tryInit")
            tryInitializeIMU()
        }

        attachToGlassesDisplayIfAvailable()
    }

    /// Drop a display out of its mirror set so it becomes an Extended
    /// display in the macOS arrangement. Best-effort — if the call fails
    /// (e.g. permissions, transient CG error), we log and continue; the
    /// user can still un-mirror manually via System Settings.
    private func configureGlassesDisplayAsExtended(_ displayID: CGDirectDisplayID) {
        pocLog("unMirror: beginning CGDisplayConfiguration for displayID=\(displayID)")
        var config: CGDisplayConfigRef?
        let beginResult = CGBeginDisplayConfiguration(&config)
        guard beginResult == .success, let cfg = config else {
            pocLog("unMirror: CGBeginDisplayConfiguration FAILED rc=\(beginResult.rawValue)")
            return
        }

        // Passing kCGNullDirectDisplay as the master un-mirrors `displayID`.
        let cfgResult = CGConfigureDisplayMirrorOfDisplay(cfg, displayID, kCGNullDirectDisplay)
        guard cfgResult == .success else {
            pocLog("unMirror: CGConfigureDisplayMirrorOfDisplay FAILED rc=\(cfgResult.rawValue)")
            CGCancelDisplayConfiguration(cfg)
            return
        }

        let completeResult = CGCompleteDisplayConfiguration(cfg, .permanently)
        if completeResult != .success {
            pocLog("unMirror: CGCompleteDisplayConfiguration FAILED rc=\(completeResult.rawValue)")
        } else {
            pocLog("unMirror: complete — glasses display is now Extended")
        }
    }

    // MARK: - Window configuration (Step 3)

    /// Make the storyboard window borderless and fullscreen on the target display.
    /// The storyboard creates a titled window with decorations; we strip those and
    /// reposition it onto the glasses display (or main display as fallback).
    private func configureWindow(on screen: NSScreen) {
        guard let window = NSApp.windows.first else {
            print("ERROR: No window found — storyboard may not have loaded.")
            return
        }

        // .borderless removes title bar, traffic lights, and resize handles.
        window.styleMask = [.borderless]
        window.hasShadow = false
        window.backgroundColor = .black

        // Fill the target screen completely.
        window.setFrame(screen.frame, display: true)

        // POC 4D — .statusBar sits above the menu-bar and Dock layers, so
        // even with `.hideMenuBar, .hideDock` in presentationOptions, the
        // window covers the small reserved strip at the bottom of the
        // screen where the Dock would otherwise sit. Earlier we used
        // .normal (below system UI), which left a hairline of desktop
        // background visible at the bottom of the glasses display.
        // .screenSaver is higher still but blocks Cmd+Tab; .statusBar
        // keeps Cmd+Tab working.
        window.level = .statusBar

        window.makeKeyAndOrderFront(nil)

        print("Window configured: frame=\(window.frame) on \"\(screen.localizedName)\"")
    }
}
