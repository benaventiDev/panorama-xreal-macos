//
//  Log.swift
//  XrealPOC2  (product/module name: Panorama)
//
//  Beta 5.0a — unified logging (Air feedback #10, the user's "Spring Boot"
//  ask). Replaces the ad-hoc poc4jLog / poc4iLog / poc4hLog / pocLog /
//  fix1Log / av6Log / pocEmit / pocPrint family with ONE wrapper.
//
//  Why os.Logger + a custom async file sink (not swift-log): zero new SPM
//  dependencies to vendor/sign, Console.app gets subsystem+category filtering
//  for free, and we keep full control of the file-sink threading. The FIX-1
//  postmortem's load-bearing rule is that NO thread may ever block on a log
//  write (a stalled Xcode stdout pipe once froze the main thread mid-reconfig).
//  Unified logging is also the crash-durable sink here — the OS persists it
//  independently — so the file sink can be fully asynchronous without risking
//  the "broke after idle overnight" evidence both open wake-path bugs need.

import Foundation
import os

// MARK: - Levels

/// debug / info / warn / error, ordered so `level >= Log.minLevel` gates output.
enum LogLevel: Int, Comparable, CaseIterable, Sendable {
    case debug = 0, info, warn, error

    /// Fixed-width tag so columns line up when reading the file.
    var fileLabel: String {
        switch self {
        case .debug: return "DEBUG"
        case .info:  return "INFO "
        case .warn:  return "WARN "
        case .error: return "ERROR"
        }
    }

    /// Human name for the menu-bar submenu and Settings picker.
    var title: String {
        switch self {
        case .debug: return "Debug (verbose)"
        case .info:  return "Info"
        case .warn:  return "Warnings"
        case .error: return "Errors only"
        }
    }

    /// os_log has no dedicated "warn"; .default is the persisted notice level.
    var osType: OSLogType {
        switch self {
        case .debug: return .debug
        case .info:  return .info
        case .warn:  return .default
        case .error: return .error
        }
    }

    static func < (a: LogLevel, b: LogLevel) -> Bool { a.rawValue < b.rawValue }

    /// Task C — dev/prod defaults. Debug builds: everything. Release: info+.
    static var buildDefault: LogLevel {
        #if DEBUG
        return .debug
        #else
        return .info
        #endif
    }
}

// MARK: - Categories (unified-logging categories; preserve grep-ability)

/// One per subsystem. The legacy prefixes map on cleanly (see the migration
/// table in BETA50A_NOTES.md): POC4I topology/mirror/capture/attach →
/// same-named cases; FIX1 + POC4H reconfig → .topology; POC4J config/tap/
/// hotkey/confine → .config; POC4J zoom/recenter/occlusion/move + [draw]/
/// [stability] + IMU → .tracking; POC4F state machine + SBS/teardown →
/// .attach; AV6 timing + [capture] pace → .capture; launch + sleep/wake
/// (Task W) → .system.
enum LogCategory: String, CaseIterable, Sendable {
    case topology   // display arrangement, reconfig events, the FIX-1 guardian
    case mirror     // mirror-set dissolve / clamshell mirror source
    case capture    // SCStream capture + AV cadence / pace / timing
    case attach     // attach / teardown state machine, SBS engage, IMU init
    case tracking   // head tracking, reference capture, recenter, zoom, occlusion
    case config     // settings, layouts, arrangement store, input (tap/hotkey)
    case system     // app lifecycle: launch, sleep / wake (Task W)
}

// MARK: - Log

enum Log {

    /// Persistent log directory — survives reboots (unlike the old `/tmp` path,
    /// which macOS clears). One timestamped file PER LAUNCH is written here so a
    /// "I saw the bug at HH:MM on day X" report maps to exactly one file.
    /// `~/Documents/Panorama/Logs/` was chosen (over `~/Library/Logs`) so it's
    /// trivial to find in Finder and zip up to send back after the trip.
    static let logDirectory: String = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/Panorama/Logs", isDirectory: true).path
    }()

    /// THE current log-file path. Set to the per-launch file by `bootstrap()`;
    /// every other reference (file sink, About-tab "Reveal in Finder", settings
    /// snapshot) reads this — grep for `Log.filePath`. Holds a sane default until
    /// bootstrap runs (first thing at launch, long before any UI reads it).
    static private(set) var filePath: String = logDirectory + "/Panorama.log"

    /// This launch's `YYYYMMDD-HHMMSS` stamp. Diagnostics names its companion
    /// files (`-system.log`, `-snapshots.log`) with it so all three files from
    /// one launch sort together.
    static private(set) var launchID: String = ""

    /// UserDefaults key for the persisted runtime verbosity (survives launches).
    static let levelDefaultsKey = "panorama.logVerbosityLevel"

    // Unified-logging subsystem (Console.app groups by this + category).
    private static let subsystem =
        Bundle.main.bundleIdentifier ?? "com.benaventi.Panorama"

    private static let loggers: [LogCategory: os.Logger] = {
        var m: [LogCategory: os.Logger] = [:]
        for c in LogCategory.allCases {
            m[c] = os.Logger(subsystem: subsystem, category: c.rawValue)
        }
        return m
    }()

    // MARK: Runtime level (read on every call, written from the UI thread)

    private static let levelLock = OSAllocatedUnfairLock(initialState: LogLevel.buildDefault)

    /// Current minimum level. Setting it persists and takes effect immediately
    /// for both sinks. Thread-safe.
    static var minLevel: LogLevel {
        get { levelLock.withLock { $0 } }
        set {
            levelLock.withLock { $0 = newValue }
            UserDefaults.standard.set(newValue.rawValue, forKey: levelDefaultsKey)
            info(.config, tag: "log", "verbosity set to \(newValue.title)")
        }
    }

    // MARK: File sink (serial async queue — never blocks the caller)

    private static let fileQueue = DispatchQueue(label: "panorama.log.file", qos: .utility)
    private static var fileHandle: FileHandle?   // touched only on fileQueue

    /// Call ONCE at launch, before other subsystems log. Restores the persisted
    /// level (or the build default on first run), picks a fresh per-launch file
    /// in `logDirectory`, and opens it with a dated+timestamped banner.
    ///
    /// fix-facedown-reference DIAGNOSTIC: one file PER LAUNCH, named
    /// `Panorama-YYYYMMDD-HHMMSS.log`, in a persistent folder (survives reboots,
    /// unlike the old `/tmp`). A repro hunt across a multi-day trip leaves one
    /// file per app launch; the user's "I saw it at HH:MM on <date>" maps to the
    /// file whose name is the launch just before that time.
    static func bootstrap() {
        let stored = UserDefaults.standard.object(forKey: levelDefaultsKey) as? Int
        let level = stored.flatMap(LogLevel.init(rawValue:)) ?? .buildDefault
        levelLock.withLock { $0 = level }

        // Compute the per-launch filename synchronously so Log.filePath is valid
        // immediately (the About-tab reveal / settings snapshot may read it); the
        // directory create + file open happen off-thread on the file queue.
        launchID = launchStamp()
        filePath = logDirectory + "/Panorama-\(launchID).log"
        fileQueue.async {
            try? FileManager.default.createDirectory(
                atPath: logDirectory, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: filePath, contents: nil)
            fileHandle = FileHandle(forWritingAtPath: filePath)
            if let d = (launchHeader(level) + "\n").data(using: .utf8) {
                fileHandle?.write(d)
            }
        }
    }

    /// `YYYYMMDD-HHMMSS` in LOCAL time for the per-launch filename.
    private static func launchStamp() -> String {
        var t = time_t(Int(Date().timeIntervalSince1970))
        var parts = tm()
        localtime_r(&t, &parts)
        return String(format: "%04d%02d%02d-%02d%02d%02d",
                      parts.tm_year + 1900, parts.tm_mon + 1, parts.tm_mday,
                      parts.tm_hour, parts.tm_min, parts.tm_sec)
    }

    // MARK: Public API

    static func debug(_ c: LogCategory, tag: String? = nil,
                      _ message: @autoclosure () -> String) {
        if LogLevel.debug >= minLevel { emit(.debug, c, tag, message()) }
    }
    static func info(_ c: LogCategory, tag: String? = nil,
                     _ message: @autoclosure () -> String) {
        if LogLevel.info >= minLevel { emit(.info, c, tag, message()) }
    }
    static func warn(_ c: LogCategory, tag: String? = nil,
                     _ message: @autoclosure () -> String) {
        if LogLevel.warn >= minLevel { emit(.warn, c, tag, message()) }
    }
    static func error(_ c: LogCategory, tag: String? = nil,
                      _ message: @autoclosure () -> String) {
        if LogLevel.error >= minLevel { emit(.error, c, tag, message()) }
    }

    // MARK: Emit

    private static func emit(_ level: LogLevel, _ c: LogCategory,
                             _ tag: String?, _ message: String) {
        // Unified logging (Console.app + crash-durable). The tag rides in the
        // message so a category still filters cleanly in Console.
        let taggedMsg = tag.map { "[\($0)] \(message)" } ?? message
        loggers[c]?.log(level: level.osType, "\(taggedMsg, privacy: .public)")

        // File sink. Timestamp is stamped on the CALLER thread (cheap,
        // non-blocking) so ordering/timing stays truthful even if the queue
        // is briefly backed up; the actual write is async.
        let ts = wallClock()
        let cat = tag.map { "\(c.rawValue)/\($0)" } ?? c.rawValue
        let line = "\(ts)  \(level.fileLabel)  \(cat)  \(message)"
        fileQueue.async {
            if let h = fileHandle, let d = (line + "\n").data(using: .utf8) {
                h.write(d)
            }
        }
    }

    // MARK: Timestamps (thread-safe, DateFormatter-free)

    /// Wall-clock `HH:MM:SS.mmm` — the single most important requirement: both
    /// open bugs are "broke after idle overnight," so lines must correlate with
    /// a real sleep/wake time, not just an elapsed offset.
    private static func wallClock() -> String {
        let now = Date().timeIntervalSince1970
        let whole = Int(now)
        let ms = Int((now - Double(whole)) * 1000.0)
        var t = time_t(whole)
        var parts = tm()
        localtime_r(&t, &parts)   // localtime_r is thread-safe
        return String(format: "%02d:%02d:%02d.%03d",
                      parts.tm_hour, parts.tm_min, parts.tm_sec, ms)
    }

    /// fix-facedown-reference DIAGNOSTIC — full date + wall-clock TIME banner at
    /// the top of each per-launch file so a user's "reproduced it at HH:MM" maps
    /// to the right file even if the clock crossed midnight mid-session.
    private static func launchHeader(_ level: LogLevel) -> String {
        let now = Date().timeIntervalSince1970
        var t = time_t(Int(now))
        var parts = tm()
        localtime_r(&t, &parts)
        return String(format:
            "===== Panorama LAUNCH — %04d-%02d-%02d %02d:%02d:%02d  (level: %@) =====",
            parts.tm_year + 1900, parts.tm_mon + 1, parts.tm_mday,
            parts.tm_hour, parts.tm_min, parts.tm_sec, level.title)
    }
}
