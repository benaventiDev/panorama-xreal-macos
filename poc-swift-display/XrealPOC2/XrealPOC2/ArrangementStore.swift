//
//  ArrangementStore.swift
//  XrealPOC2
//
//  POC 4J-2 — arrangement memory (headline requirement). Persists the
//  multi-monitor layout to a human-readable JSON file so a quit/relaunch (or
//  unplug/replug) restores every virtual monitor exactly where the user left
//  it — position, size, and the global settings — with zero manual
//  rearranging. Direct user ask from the 4J planning: "Id really like that
//  the monitor arrangement has memory, cuz before I had to rearrange the
//  monitors every time."
//
//  The macOS side of the arrangement (which physical rects the OS assigns the
//  virtual displays) is handled by the fixed per-display identities + the
//  FIX-1 guardian (probe 9). THIS file handles the WORLD side: where each
//  monitor floats in the 3D scene, how big it is, and the billboard mode.
//
//  File: ~/Library/Application Support/<bundleID>/arrangement.json
//  Missing or corrupt → nil (caller falls back to a computed default layout);
//  never a crash. Saves are debounced (0.4 s) so a burst of nudges collapses
//  into a single write; flush() forces an immediate write at teardown/quit.
//

import Foundation

/// One virtual monitor's persisted state. `serial`/`widthPoints`/
/// `heightPoints` are the display's identity + resolution (so a future
/// version could restore a different per-monitor size); `x`/`y`/`z`/`scale`
/// are the world-space placement the renderer applies.
struct MonitorConfig: Codable {
    var index: Int          // 1-based, matches "Xreal Monitor <index>"
    var serial: UInt32      // the display's fixed serial (identity)
    var widthPoints: Int
    var heightPoints: Int
    var x: Float
    var y: Float
    var z: Float
    var scale: Float
    // POC 4J-2b: the macOS DESKTOP origin (CG global points, top-left space)
    // this monitor was last placed at in System Settings → Displays. nil (an
    // older v1 file, or a monitor never seen before) → park it side-by-side on
    // attach, then save where it landed. Present → restore that origin instead
    // of parking, so the user's desktop layout survives quit/relaunch.
    var macOSOriginX: Int? = nil
    var macOSOriginY: Int? = nil
    // POC 4J-3c: the capture SOURCE for this AR monitor. All nil (a v1/v2 file, or
    // the default) → the monitor captures its OWN content virtual display (extended
    // desktop). When the triple is present, the monitor MIRRORS the REAL display
    // with that fixed EDID fingerprint (vendor/model/serial) — its own virtual is
    // released while mirroring. If the fingerprinted display isn't online at
    // restore, the monitor falls back to `own` (logged). Persisted so a mirror
    // choice survives quit/relaunch like everything else.
    var mirrorVendor: UInt32? = nil
    var mirrorModel: UInt32? = nil
    var mirrorSerial: UInt32? = nil
    // POC 4J-3d (Feature A): per-monitor AR ROLL — a cosmetic tilt about the
    // panel's own view/Z (face) axis, in DEGREES for a human-readable file. nil
    // (an older file, or never rolled) → 0 (no tilt). Composed AFTER the yaw
    // billboard + face-pitch so it's always about the panel's own face, wherever
    // it hangs on the wall.
    var rollDegrees: Float? = nil
    // POC 4J-3e: per-monitor CURVATURE in 0…1 (0 / nil = flat, the default). Bends
    // the AR panel into a concave cylinder toward the eye along its long axis.
    var curvature: Float? = nil
    // POC 4J-3d (Feature B): display-level ORIENTATION. true → this monitor's
    // virtual display is (re)created in PORTRAIT (its logical width/height swapped,
    // e.g. 5120×1440 → 1440×5120). nil/false → landscape. `widthPoints`/
    // `heightPoints` always stay the LANDSCAPE logical size (the resolution
    // preset); this flag swaps them at creation and for the AR quad aspect, so
    // orientation is orthogonal to the chosen resolution.
    var portrait: Bool? = nil
}

/// The whole saved layout. `version` guards future format changes;
/// `monitorCount` is authoritative for how many virtual monitors to bring up
/// on the next launch (so dropping from 3→2 monitors is remembered too).
struct Arrangement: Codable {
    var version: Int
    var monitorCount: Int
    var billboardYawOnly: Bool
    var monitors: [MonitorConfig]
    // POC 4J-2b: the compositor's parked DESKTOP origin (CG global points).
    // nil (older v1 file / first run) → park in the far corner on attach, then
    // save where it landed.
    var compositorOriginX: Int? = nil
    var compositorOriginY: Int? = nil
    // BETA 5.2a: the GLOBAL apparent-size mode for the per-monitor distance control.
    // true → a distance change dollies along the eye-ray (world x/y + size scale with
    // depth, so angular size is preserved); false (the wear-test default) → raw depth
    // (natural: closer = bigger, farther = smaller). nil (a pre-v6 file) → false. The
    // per-monitor DISTANCE itself is
    // just `MonitorConfig.z` (already persisted since v1), so no new per-monitor field
    // is needed — this only records the whole-wall behaviour choice.
    var distanceKeepsApparentSize: Bool? = nil

    // v1: world-side layout only. v2 (4J-2b): adds the macOS desktop origins so
    // the System Settings → Displays arrangement is remembered too. v3 (4J-3c):
    // adds the per-monitor mirror source fingerprint. v4 (4J-3d): adds per-monitor
    // roll (degrees) + portrait orientation. v5 (4J-3e): adds per-monitor
    // curvature. v6 (BETA 5.2a): adds the global distanceKeepsApparentSize flag
    // (per-monitor distance rides the existing z). Decoding is tolerant — an older
    // file simply has the newer fields absent (→ nil → park / own / no-tilt /
    // landscape / flat / keep-apparent).
    static let currentVersion = 6
}

final class ArrangementStore {

    private let fileURL: URL?
    private let ioQueue = DispatchQueue(label: "poc.arrangement.io", qos: .utility)
    private var pendingSave: DispatchWorkItem?
    private let debounceInterval: TimeInterval = 0.4

    init() {
        let fm = FileManager.default
        let bundleID = Bundle.main.bundleIdentifier ?? "XrealPOC2"
        if let appSupport = try? fm.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        ) {
            let dir = appSupport.appendingPathComponent(bundleID, isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            fileURL = dir.appendingPathComponent("arrangement.json")
        } else {
            fileURL = nil
        }
        poc4jLog("config", "arrangement store path = \(fileURL?.path ?? "(unavailable)")")
    }

    /// Load the saved arrangement. Returns nil (after logging) on a missing or
    /// unreadable/corrupt file so the caller can fall back to defaults.
    func load() -> Arrangement? {
        guard let fileURL else { return nil }
        guard let data = try? Data(contentsOf: fileURL) else {
            poc4jLog("config", "no saved arrangement — using defaults")
            return nil
        }
        do {
            let arrangement = try JSONDecoder().decode(Arrangement.self, from: data)
            let mons = arrangement.monitors.map { m -> String in
                let desktop: String
                if let ox = m.macOSOriginX { desktop = "(\(ox),\(m.macOSOriginY ?? 0))" }
                else { desktop = "unparked" }
                return "#\(m.index)@(\(m.x),\(m.y),\(m.z))×\(m.scale) desktop=\(desktop)"
            }
            let compDesktop: String
            if let cx = arrangement.compositorOriginX { compDesktop = "(\(cx),\(arrangement.compositorOriginY ?? 0))" }
            else { compDesktop = "unparked" }
            poc4jLog("config", "loaded arrangement (v\(arrangement.version)): count=\(arrangement.monitorCount) " +
                "billboardYawOnly=\(arrangement.billboardYawOnly) monitors=\(mons) compositorDesktop=\(compDesktop)")
            return arrangement
        } catch {
            poc4jLog("config", "*** arrangement file CORRUPT (\(error)) — ignoring, using defaults ***")
            return nil
        }
    }

    /// Debounced save. Repeated calls within `debounceInterval` collapse into
    /// one write. Safe to call from the main thread on every nudge/resize.
    func save(_ arrangement: Arrangement) {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.writeNow(arrangement)
        }
        pendingSave = work
        ioQueue.asyncAfter(deadline: .now() + debounceInterval, execute: work)
    }

    /// Force an immediate synchronous write (teardown/quit) so the last change
    /// can't be lost to a pending debounce timer.
    func flush(_ arrangement: Arrangement) {
        pendingSave?.cancel()
        pendingSave = nil
        writeNow(arrangement)
    }

    private func writeNow(_ arrangement: Arrangement) {
        guard let fileURL else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(arrangement)
            try data.write(to: fileURL, options: .atomic)
            poc4jLog("config", "saved arrangement (count=\(arrangement.monitorCount))")
        } catch {
            poc4jLog("config", "*** arrangement SAVE FAILED: \(error) ***")
        }
    }
}
