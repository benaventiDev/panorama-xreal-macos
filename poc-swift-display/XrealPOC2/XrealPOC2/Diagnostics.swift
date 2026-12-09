//
//  Diagnostics.swift
//  XrealPOC2  (product/module name: Panorama)
//
//  Wide-net instrumentation for the "SBS flickers on the Air, fine on the
//  Studio" hunt (2026-11-02). Our own log shows WHAT happens — the glasses get
//  `[remove|disabled|unMirror]` ~1 s after SBS engage — but not WHY: that
//  decision is made below the app, in WindowServer / the display coprocessor /
//  the USB-C port. So this captures that layer plus anything with even a small
//  chance of mattering, and leaves correlation to the timestamps:
//
//    Panorama-<launch>.log            our log (+ env lines + 10 s heartbeat)
//    Panorama-<launch>-system.log     macOS unified log, filtered to WindowServer,
//                                     kernel display/USB-C/Thunderbolt, power,
//                                     thermal, TCC, ScreenCaptureKit
//    Panorama-<launch>-snapshots.log  system_profiler + ioreg + pmset dumps at
//                                     launch, after SBS, and on the first drops
//
//  FIX-1 rule holds: nothing here blocks the main thread. Every subprocess runs
//  on `queue`; the system-log stream is a detached shell with its own watchdog.

import AppKit
import Darwin
import Foundation
import IOKit.ps

enum Diagnostics {

    private static let queue = DispatchQueue(label: "panorama.diagnostics", qos: .utility)
    private static var memorySource: DispatchSourceMemoryPressure?
    private static var heartbeat: DispatchSourceTimer?
    private static var observers: [NSObjectProtocol] = []

    // Snapshot budget — touched only on `queue`.
    private static var snapshotSeq = 0
    private static var disconnectSnapshots = 0
    private static let maxDisconnectSnapshots = 3

    private static var snapshotPath: String {
        Log.logDirectory + "/Panorama-\(Log.launchID)-snapshots.log"
    }
    private static var systemLogPath: String {
        Log.logDirectory + "/Panorama-\(Log.launchID)-system.log"
    }

    /// Call once at launch, after `Log.bootstrap()`.
    static func start() {
        logEnvironment()
        startSystemLogCapture()
        startMemoryPressureWatch()
        startStateObservers()
        startHeartbeat()
        snapshot(reason: "launch")
    }

    // MARK: - Environment (main log)

    private static func logEnvironment() {
        let pi = ProcessInfo.processInfo
        let bundle = Bundle.main
        let version = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = bundle.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        Log.info(.system, tag: "env", "macOS=\(pi.operatingSystemVersionString) " +
            "model=\(sysctlString("hw.model")) cpu=\(sysctlString("machdep.cpu.brand_string")) " +
            String(format: "ram=%.0fGB uptime=%.0fs", Double(pi.physicalMemory) / 1_073_741_824, pi.systemUptime))
        Log.info(.system, tag: "env", "app=\(version)(\(build)) path=\(bundle.bundlePath) pid=\(pi.processIdentifier)")
        Log.info(.system, tag: "env", "state \(stateLine())")
        let apps = NSWorkspace.shared.runningApplications
            .compactMap { $0.bundleIdentifier ?? $0.localizedName }
            .sorted()
        Log.info(.system, tag: "env", "running apps (\(apps.count)): \(apps.joined(separator: ", "))")
        Log.info(.system, tag: "env", "system log -> \(systemLogPath)")
        Log.info(.system, tag: "env", "snapshots  -> \(snapshotPath)")
    }

    /// Thermal / low-power / power source / memory, one line.
    static func stateLine() -> String {
        let pi = ProcessInfo.processInfo
        return "thermal=\(thermalName(pi.thermalState)) lowPower=\(pi.isLowPowerModeEnabled) " +
            "power=\(powerDescription()) \(memoryDescription())"
    }

    private static func thermalName(_ s: ProcessInfo.ThermalState) -> String {
        switch s {
        case .nominal:  return "nominal"
        case .fair:     return "fair"
        case .serious:  return "SERIOUS"
        case .critical: return "CRITICAL"
        @unknown default: return "unknown(\(s.rawValue))"
        }
    }

    private static func powerDescription() -> String {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return "unknown" }
        let providing = (IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?) ?? "?"
        var battery = "n/a"
        if let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for ps in list {
                guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                      let cur = d[kIOPSCurrentCapacityKey] as? Int,
                      let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
                battery = "\(cur * 100 / max)%"
            }
        }
        return "\"\(providing)\" battery=\(battery)"
    }

    private static func memoryDescription() -> String {
        var sys = "sysmem=?"
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        if kr == KERN_SUCCESS {
            let mb = Double(vm_kernel_page_size) / 1_048_576
            sys = String(format: "free=%.0fMB inactive=%.0fMB wired=%.0fMB compressed=%.0fMB",
                         Double(stats.free_count) * mb, Double(stats.inactive_count) * mb,
                         Double(stats.wire_count) * mb, Double(stats.compressor_page_count) * mb)
        }
        var info = task_vm_info_data_t()
        var c2 = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
        let kr2 = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(c2)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &c2)
            }
        }
        let app = kr2 == KERN_SUCCESS
            ? String(format: "%.0fMB", Double(info.phys_footprint) / 1_048_576) : "?"
        return "\(sys) appFootprint=\(app)"
    }

    private static func sysctlString(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "?" }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return "?" }
        return String(cString: buf)
    }

    // MARK: - Live state changes (main log)

    private static func startMemoryPressureWatch() {
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: queue)
        src.setEventHandler {
            let ev = src.data
            let name = ev.contains(.critical) ? "CRITICAL" : ev.contains(.warning) ? "WARNING" : "normal"
            Log.warn(.system, tag: "memory", "memory pressure -> \(name) — \(memoryDescription())")
        }
        src.resume()
        memorySource = src
    }

    private static func startStateObservers() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification,
                                        object: nil, queue: nil) { _ in
            Log.warn(.system, tag: "thermal", "thermal state changed — \(stateLine())")
        })
        observers.append(nc.addObserver(forName: .NSProcessInfoPowerStateDidChange,
                                        object: nil, queue: nil) { _ in
            Log.warn(.system, tag: "power", "low-power mode changed — \(stateLine())")
        })
        observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                        object: nil, queue: .main) { _ in
            let screens = NSScreen.screens.map { s -> String in
                let id = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
                return "\(id):\(s.localizedName) \(Int(s.frame.width))x\(Int(s.frame.height))@\(Int(s.frame.origin.x)),\(Int(s.frame.origin.y)) x\(s.backingScaleFactor)"
            }
            Log.info(.system, tag: "screens", "NSScreen params changed: [\(screens.joined(separator: " | "))]")
        })
        // Other apps starting/stopping while the glasses attach (display
        // utilities, remote-desktop agents, updaters, re-enabled login items).
        let wsc = NSWorkspace.shared.notificationCenter
        observers.append(wsc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification,
                                         object: nil, queue: nil) { n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Log.info(.system, tag: "apps", "launched \(app?.bundleIdentifier ?? app?.localizedName ?? "?")")
        })
        observers.append(wsc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                         object: nil, queue: nil) { n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Log.info(.system, tag: "apps", "terminated \(app?.bundleIdentifier ?? app?.localizedName ?? "?")")
        })
    }

    private static func startHeartbeat() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 10, repeating: 10)
        t.setEventHandler { Log.info(.system, tag: "hb", stateLine()) }
        t.resume()
        heartbeat = t
    }

    // MARK: - macOS unified log stream (separate file)

    /// Streams the OS-side story of every display event into `-system.log`.
    /// Runs as a detached shell so it survives an app crash long enough to
    /// record it; its watchdog stops the stream once Panorama's pid is gone or
    /// the file passes 300 MB.
    private static func startSystemLogCapture() {
        let predicate = [
            #"process == "WindowServer""#,
            #"process == "displaypolicyd""#,
            #"process == "powerd""#,
            #"process == "thermalmonitord""#,
            // tccd unfiltered is ~50 lines/s; keep only permission traffic that
            // could concern us (Screen Recording / Accessibility / Panorama).
            #"(process == "tccd" AND (eventMessage CONTAINS[c] "panorama" OR eventMessage CONTAINS[c] "ScreenCapture" OR eventMessage CONTAINS[c] "Accessibility"))"#,
            #"process == "replayd""#,
            #"subsystem BEGINSWITH "com.apple.CoreDisplay""#,
            #"subsystem BEGINSWITH "com.apple.SkyLight""#,
            #"subsystem BEGINSWITH "com.apple.ScreenCaptureKit""#,
            #"(process == "kernel" AND (eventMessage CONTAINS[c] "dcp" OR eventMessage CONTAINS[c] "dptx" OR eventMessage CONTAINS[c] "displayport" OR eventMessage CONTAINS[c] "display" OR eventMessage CONTAINS[c] "typec" OR eventMessage CONTAINS[c] "usb" OR eventMessage CONTAINS[c] "thunderbolt" OR eventMessage CONTAINS[c] "hpd" OR eventMessage CONTAINS[c] "edid" OR eventMessage CONTAINS[c] "hdcp" OR eventMessage CONTAINS[c] "link" OR eventMessage CONTAINS[c] "lane"))"#,
        ].joined(separator: " OR ")
        let pid = ProcessInfo.processInfo.processIdentifier
        // $1 = predicate, $2 = output file (passed as args, so no quoting games).
        let script = """
        echo "===== macOS system log for Panorama pid \(pid) — started $(date '+%Y-%m-%d %H:%M:%S') =====" >> "$2"
        /usr/bin/log stream --style compact --level info --predicate "$1" >> "$2" 2>&1 &
        LP=$!
        while kill -0 \(pid) 2>/dev/null && kill -0 $LP 2>/dev/null; do
          sz=$(stat -f%z "$2" 2>/dev/null || echo 0)
          if [ "$sz" -gt 314572800 ]; then echo "[panorama] 300 MB cap reached — capture stopped" >> "$2"; break; fi
          sleep 2
        done
        kill $LP 2>/dev/null
        echo "===== capture ended $(date '+%Y-%m-%d %H:%M:%S') =====" >> "$2"
        """
        queue.async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", script, "panorama-syslog", predicate, systemLogPath]
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do {
                try p.run()
                Log.info(.system, tag: "syslog", "macOS log stream started (watchdog pid \(p.processIdentifier))")
            } catch {
                Log.error(.system, tag: "syslog", "could not start macOS log stream: \(error)")
            }
        }
    }

    // MARK: - Hardware snapshots (separate file)

    /// Dump display / port / USB / power state. `delay` lets a caller sample
    /// the state a few seconds after an event (e.g. once SBS has switched).
    static func snapshot(reason: String, after delay: TimeInterval = 0) {
        queue.asyncAfter(deadline: .now() + delay) { runSnapshot(reason: reason) }
    }

    /// Called on every `reconfig:disconnect` teardown; snapshots the first few.
    static func noteDisconnect() {
        queue.async {
            disconnectSnapshots += 1
            guard disconnectSnapshots <= maxDisconnectSnapshots else { return }
            runSnapshot(reason: "disconnect #\(disconnectSnapshots)")
        }
    }

    /// Runs on `queue` only (blocks it while the tools run — never main).
    private static func runSnapshot(reason: String) {
        snapshotSeq += 1
        let seq = snapshotSeq
        // DCP EventTime values are mach ticks; this anchor maps them to wall time.
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        let machNow = mach_absolute_time()
        // Per-port DisplayPort link-training history kept by the display
        // coprocessor. Raw string: the sed/grep backslashes stay literal.
        let dcpLinkHistory = #"""
        echo "--- DCP DisplayPort link history (mach ticks, State=Value; LinkRate 10=HBR 2.7G 20=HBR2 5.4G 30=HBR3 8.1G; LaneCount=0 means link DOWN) ---"
        ioreg -lw0 -r -c AppleDCPDPTXRemotePortUFP 2>/dev/null | grep -E '\+-o |"EventLog"' | while IFS= read -r line; do
          case "$line" in
            *"+-o "*) echo "$line" | sed -E 's/^[ |]*\+-o ([^ ]+).*id (0x[0-9a-f]+).*/[\1 \2]/' ;;
            *) echo "$line" | grep -oE '"State"="[A-Za-z]+","Value"=[0-9]+},"EventRaw"=<[0-9a-f]+>,"EventTime"=[0-9]+' \
                 | sed -E 's/"State"="([A-Za-z]+)","Value"=([0-9]+)},"EventRaw"=<[0-9a-f]+>,"EventTime"=([0-9]+)/  \3 \1=\2/' | tail -60 ;;
          esac
        done
        """#
        let script = """
        echo
        echo "===== SNAPSHOT #\(seq) reason=\(reason) at $(date '+%Y-%m-%d %H:%M:%S') mach_now=\(machNow) timebase=\(tb.numer)/\(tb.denom) ====="
        \(dcpLinkHistory)
        echo "--- pmset ---"; pmset -g batt 2>&1; pmset -g therm 2>&1; pmset -g assertions 2>&1 | head -40
        echo "--- system_profiler displays / thunderbolt / usb / power ---"
        system_profiler SPDisplaysDataType SPThunderboltDataType SPUSBDataType SPUSBHostDataType SPPowerDataType 2>&1
        echo "--- ioreg (display / port / link lines) ---"
        ioreg -lw0 2>/dev/null | grep -v -e IOKitDiagnostics -e '"EventLog"' | grep -iE 'displayport|dptx|linkrate|link rate|lanecount|lane count|transport|appletypec|connectionactive|porttype|hpd|edid|DCP' | cut -c1-400 | head -800
        echo "===== END SNAPSHOT #\(seq) ====="
        """
        let start = CFAbsoluteTimeGetCurrent()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "{\n" + script + "\n} >> \"$1\" 2>&1", "panorama-snapshot", snapshotPath]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            Log.info(.system, tag: "snapshot", String(format: "#%ld (%@) written in %.1fs",
                                                     seq, reason, CFAbsoluteTimeGetCurrent() - start))
        } catch {
            Log.error(.system, tag: "snapshot", "#\(seq) (\(reason)) failed: \(error)")
        }
    }
}
