//
//  AppDelegate.swift
//  XrealPOC2
//

import Cocoa
import simd

@main
class AppDelegate: NSObject, NSApplicationDelegate {

    private var imu: XrealIMU?
    private var pollTimer: Timer?
    private var startTime: CFAbsoluteTime = 0
    private var screenCapture: ScreenCapture?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Diagnostic: disable stdout buffering so prints flush immediately.
        // When Xcode runs the app, stdout can be block-buffered, hiding
        // streaming output behind a multi-KB flush threshold.
        setbuf(stdout, nil)

        let targetScreen = detectGlassesDisplay()
        configureWindow(on: targetScreen)

        // POC 4D — hide the macOS menu bar while this app is foregrounded.
        // Otherwise the menu strip is visible across the top of the glasses
        // display and bleeds into the AR view. `.hideMenuBar` requires
        // `.hideDock` to be set in the same options set — passing it alone
        // throws NSInvalidArgumentException. Both bars return automatically
        // when the app loses focus or quits.
        NSApplication.shared.presentationOptions = [.hideMenuBar, .hideDock]

        startIMU()

        if let vc = NSApp.windows.first?.contentViewController as? GameViewController {
            vc.renderer?.imu = imu
            startScreenCapture(renderer: vc.renderer)
        }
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

    // MARK: - IMU debug polling (POC 3A)

    private func startIMU() {
        do {
            imu = try XrealIMU()
            startTime = CFAbsoluteTimeGetCurrent()
            pollTimer = Timer.scheduledTimer(
                timeInterval: 0.1,
                target: self,
                selector: #selector(pollIMU),
                userInfo: nil,
                repeats: true
            )
            // Explicitly add to common modes so the timer fires regardless of
            // event-tracking / modal RunLoop modes.
            if let t = pollTimer {
                RunLoop.main.add(t, forMode: .common)
            }
            print("IMU initialized successfully")
        } catch {
            print("IMU init failed: \(error)")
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

    // MARK: - Display detection (Step 2)

    /// Enumerate all connected displays and find the glasses by resolution.
    /// Returns the glasses screen, or falls back to the main screen for desk development.
    private func detectGlassesDisplay() -> NSScreen {
        print("=== Display Enumeration ===")
        var glassesScreen: NSScreen? = nil

        for (i, screen) in NSScreen.screens.enumerated() {
            let frame = screen.frame
            let scale = screen.backingScaleFactor
            let name  = screen.localizedName
            let hz    = screen.maximumFramesPerSecond
            print("Screen \(i): \"\(name)\"  frame=\(frame)  scale=\(scale)  refresh=\(hz) Hz")

            if Int(frame.width) == 3840 && Int(frame.height) == 1080 {
                glassesScreen = screen
                print("  -> Identified as glasses display (\(hz) Hz)")
            }
        }

        if let glasses = glassesScreen {
            print("Using glasses display.")
            return glasses
        } else {
            print("Glasses display NOT found. Falling back to main screen.")
            print("(Plug in the glasses and press their SBS button, then relaunch.)")
            return NSScreen.main ?? NSScreen.screens[0]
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
