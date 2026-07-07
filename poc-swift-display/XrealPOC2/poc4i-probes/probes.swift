// POC 4I probe harness — THROWAWAY CODE. Notes survive; this may be deleted.
// Subcommands map to the probe list in POC4I_RESEARCH_NOTES.md.

import Foundation
import AppKit
import CoreGraphics
import ScreenCaptureKit

// MARK: - Shared helpers

let GLASSES_VENDOR: UInt32 = 13895
let GLASSES_MODEL: UInt32 = 12597

func onlineDisplays() -> [CGDirectDisplayID] {
    var ids = [CGDirectDisplayID](repeating: 0, count: 32)
    var count: UInt32 = 0
    CGGetOnlineDisplayList(32, &ids, &count)
    return Array(ids[0..<Int(count)])
}

func activeDisplays() -> [CGDirectDisplayID] {
    var ids = [CGDirectDisplayID](repeating: 0, count: 32)
    var count: UInt32 = 0
    CGGetActiveDisplayList(32, &ids, &count)
    return Array(ids[0..<Int(count)])
}

func findGlasses() -> CGDirectDisplayID? {
    onlineDisplays().first {
        CGDisplayVendorNumber($0) == GLASSES_VENDOR && CGDisplayModelNumber($0) == GLASSES_MODEL
    }
}

func listDisplays(_ label: String) {
    print("=== [\(label)] ===")
    let online = onlineDisplays()
    print("CGGetOnlineDisplayList (\(online.count)):")
    for id in online {
        let b = CGDisplayBounds(id)
        let mode = CGDisplayCopyDisplayMode(id)
        print("  id=\(id) vendor=\(CGDisplayVendorNumber(id)) model=\(CGDisplayModelNumber(id))"
            + " bounds=(\(Int(b.origin.x)),\(Int(b.origin.y)) \(Int(b.width))x\(Int(b.height)))"
            + " logical=\(mode?.width ?? 0)x\(mode?.height ?? 0)"
            + " pixels=\(mode?.pixelWidth ?? 0)x\(mode?.pixelHeight ?? 0)"
            + " rr=\(mode?.refreshRate ?? 0)"
            + " active=\(CGDisplayIsActive(id)) main=\(CGDisplayIsMain(id))"
            + " inMirrorSet=\(CGDisplayIsInMirrorSet(id)) mirrorsDisplay=\(CGDisplayMirrorsDisplay(id))"
            + " alwaysInMirrorSet=\(CGDisplayIsAlwaysInMirrorSet(id))")
    }
    print("CGGetActiveDisplayList: \(activeDisplays())")
    print("NSScreen.screens (\(NSScreen.screens.count)):")
    for s in NSScreen.screens {
        let did = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        print("  id=\(did) frame=\(s.frame) scale=\(s.backingScaleFactor) name=\"\(s.localizedName)\"")
    }
}

func dumpAllModes(_ id: CGDirectDisplayID, limit: Int = 40) {
    let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue!] as CFDictionary
    guard let modes = CGDisplayCopyAllDisplayModes(id, opts) as? [CGDisplayMode] else {
        print("  (no mode list for id=\(id))"); return
    }
    print("  CGDisplayCopyAllDisplayModes id=\(id): \(modes.count) modes")
    for m in modes.prefix(limit) {
        print("    \(m.width)x\(m.height) px=\(m.pixelWidth)x\(m.pixelHeight) rr=\(m.refreshRate) gui=\(m.isUsableForDesktopGUI())")
    }
    if modes.count > limit { print("    ... (\(modes.count - limit) more)") }
}

func settle(_ seconds: TimeInterval) {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
}

@discardableResult
func makeVirtualDisplay(name: String, logicalW: UInt32, logicalH: UInt32, hiDPI: Bool,
                        rates: [Double] = [60],
                        vendor: UInt32 = 0x4D58, product: UInt32 = 0x5641, serial: UInt32 = 0x0001)
    -> (display: CGVirtualDisplay?, applied: Bool) {
    let desc = CGVirtualDisplayDescriptor()
    desc.setDispatchQueue(DispatchQueue.main)
    desc.name = name
    desc.vendorID = vendor
    desc.productID = product
    desc.serialNum = serial
    let scale: UInt32 = hiDPI ? 2 : 1
    desc.maxPixelsWide = logicalW * scale
    desc.maxPixelsHigh = logicalH * scale
    desc.sizeInMillimeters = CGSize(width: Double(logicalW) * 25.4 / 109.0,
                                    height: Double(logicalH) * 25.4 / 109.0)
    // Display-P3 fallback primaries per research notes A.1
    desc.redPrimary = CGPoint(x: 0.680, y: 0.320)
    desc.greenPrimary = CGPoint(x: 0.265, y: 0.690)
    desc.bluePrimary = CGPoint(x: 0.150, y: 0.060)
    desc.whitePoint = CGPoint(x: 0.3127, y: 0.3290)
    desc.terminationHandler = { _, _ in print("[terminationHandler fired]") }

    guard let display = CGVirtualDisplay(descriptor: desc) else {
        print("RESULT: CGVirtualDisplay init returned nil")
        return (nil, false)
    }
    let settings = CGVirtualDisplaySettings()
    settings.hiDPI = hiDPI ? 1 : 0
    settings.modes = rates.map { CGVirtualDisplayMode(width: logicalW, height: logicalH, refreshRate: $0)! }
    let ok = display.apply(settings)
    print("applySettings=\(ok) displayID=\(display.displayID) requested mode=\(logicalW)x\(logicalH) hiDPI=\(hiDPI) maxPixels=\(logicalW*scale)x\(logicalH*scale) rates=\(rates)")
    return (display, ok)
}

func configError(_ e: CGError) -> String { "CGError(\(e.rawValue))" }

// MARK: - SCK capture helper (probe 3)

final class FrameCounter: NSObject, SCStreamOutput {
    var frames = 0
    var lastSize: (Int, Int) = (0, 0)
    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        frames += 1
        lastSize = (CVPixelBufferGetWidth(pb), CVPixelBufferGetHeight(pb))
    }
}

func captureTest(displayID: CGDirectDisplayID, seconds: Double) async -> (frames: Int, size: (Int, Int))? {
    do {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        print("SCShareableContent.displays: \(content.displays.map { "\($0.displayID)(\($0.width)x\($0.height))" })")
        guard let target = content.displays.first(where: { $0.displayID == displayID }) else {
            print("RESULT: displayID \(displayID) NOT in SCShareableContent")
            return nil
        }
        let filter = SCContentFilter(display: target, excludingWindows: [])
        let cfg = SCStreamConfiguration()
        cfg.width = target.width
        cfg.height = target.height
        cfg.showsCursor = true
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        let stream = SCStream(filter: filter, configuration: cfg, delegate: nil)
        let counter = FrameCounter()
        try stream.addStreamOutput(counter, type: .screen, sampleHandlerQueue: DispatchQueue(label: "sck.probe"))
        try await stream.startCapture()
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        try await stream.stopCapture()
        print("captured \(counter.frames) frames in \(seconds)s from id=\(displayID), last buffer=\(counter.lastSize)")
        return (counter.frames, counter.lastSize)
    } catch {
        print("RESULT: SCK error: \(error)")
        return nil
    }
}

// MARK: - Subcommands

var retainedDisplays: [CGVirtualDisplay] = []   // keep-alive store

let args = CommandLine.arguments
let cmd = args.count > 1 ? args[1] : "help"

switch cmd {

case "list":
    listDisplays("current state")

case "fixlg":
    // Set the LG main display back to 3840x2160@60 (see dev-machine memory: must stay 60 Hz)
    guard let lg = onlineDisplays().first(where: { CGDisplayIsMain($0) != 0 }) else { print("no main display"); exit(1) }
    let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue!] as CFDictionary
    let modes = (CGDisplayCopyAllDisplayModes(lg, opts) as? [CGDisplayMode]) ?? []
    func isTarget(_ m: CGDisplayMode) -> Bool {
        let rrOK: Bool = abs(m.refreshRate - 60.0) < 0.6
        return m.width == 3840 && m.height == 2160 && rrOK && m.pixelWidth == 3840
    }
    guard let target = modes.first(where: isTarget) else {
        print("no 3840x2160@60 mode found; available:"); dumpAllModes(lg); exit(1)
    }
    var cfg: CGDisplayConfigRef?
    var err = CGBeginDisplayConfiguration(&cfg)
    print("begin=\(configError(err))")
    err = CGConfigureDisplayWithDisplayMode(cfg, lg, target, nil)
    print("setMode 3840x2160@60=\(configError(err))")
    err = CGCompleteDisplayConfiguration(cfg, .permanently)
    print("complete(permanently)=\(configError(err))")
    settle(2)
    let m = CGDisplayCopyDisplayMode(lg)
    print("LG now: \(m?.width ?? 0)x\(m?.height ?? 0) rr=\(m?.refreshRate ?? 0)")

case "create":
    // probes 1/2/8/10: create <logicalW> <logicalH> <hidpi 0|1> <holdSecs> [rate,rate,...]
    let w = UInt32(args[2])!, h = UInt32(args[3])!, hidpi = args[4] == "1", hold = Double(args[5])!
    let rates = args.count > 6 ? args[6].split(separator: ",").map { Double($0)! } : [60]
    let vendor = args.count > 7 ? UInt32(args[7], radix: 16)! : 0x4D58
    let product = args.count > 8 ? UInt32(args[8], radix: 16)! : 0x5641
    let serial = args.count > 9 ? UInt32(args[9], radix: 16)! : 0x0001
    let before = Set(onlineDisplays())
    let (display, applied) = makeVirtualDisplay(name: "POC4I Probe", logicalW: w, logicalH: h, hiDPI: hidpi, rates: rates,
                                                vendor: vendor, product: product, serial: serial)
    guard let vd = display else { exit(1) }
    retainedDisplays.append(vd)
    settle(1.5)  // registration settle
    let after = Set(onlineDisplays())
    print("new displayIDs after create: \(after.subtracting(before))")
    listDisplays("with virtual display (applied=\(applied))")
    dumpAllModes(vd.displayID)
    if hold > 0 { print("holding \(hold)s..."); settle(hold) }
    // probe 10: teardown — drop the reference, verify disappearance
    let vdID = vd.displayID
    retainedDisplays.removeAll()
    settle(2)
    print("after release: online contains \(vdID)? \(onlineDisplays().contains(vdID))")
    listDisplays("after release")

case "sck":
    // probe 3: sck <logicalW> <logicalH> <hidpi 0|1> [two]
    let w = UInt32(args[2])!, h = UInt32(args[3])!, hidpi = args[4] == "1"
    let twoDisplayTest = args.contains("two")
    let (d1, _) = makeVirtualDisplay(name: "POC4I SCK A", logicalW: w, logicalH: h, hiDPI: hidpi)
    guard let vd1 = d1 else { exit(1) }
    retainedDisplays.append(vd1)
    settle(1.5)
    let sem = DispatchSemaphore(value: 0)
    Task {
        _ = await captureTest(displayID: vd1.displayID, seconds: 2)
        if twoDisplayTest {
            print("--- two-display mis-routing test (FB17797423) ---")
            func createB(serial: UInt32, name: String) -> CGDirectDisplayID {
                var did: CGDirectDisplayID = 0
                autoreleasepool {
                    let (d2, _) = makeVirtualDisplay(name: name, logicalW: 1920, logicalH: 1080, hiDPI: false,
                                                     vendor: 0x4D59, product: 0x5642, serial: serial)
                    if let vd2 = d2 { retainedDisplays.append(vd2); did = vd2.displayID }
                }
                return did
            }
            let bID = createB(serial: 0x0002, name: "POC4I SCK B")
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            // keep a live stream on A across B's disconnect/reconnect (the FB trigger)
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
                  let scA = content.displays.first(where: { $0.displayID == vd1.displayID }) else {
                print("A not found for live stream"); sem.signal(); return
            }
            let liveFilter = SCContentFilter(display: scA, excludingWindows: [])
            let liveCfg = SCStreamConfiguration()
            liveCfg.width = scA.width; liveCfg.height = scA.height; liveCfg.showsCursor = true
            let liveStream = SCStream(filter: liveFilter, configuration: liveCfg, delegate: nil)
            let liveCounter = FrameCounter()
            try? liveStream.addStreamOutput(liveCounter, type: .screen, sampleHandlerQueue: DispatchQueue(label: "sck.live"))
            try? await liveStream.startCapture()
            print("live stream on A running; disconnecting B...")
            autoreleasepool { retainedDisplays.removeAll { $0.displayID == bID } }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            print("B gone? \(!onlineDisplays().contains(bID))")
            let b2ID = createB(serial: 0x0003, name: "POC4I SCK B2")
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            print("B2 online? \(onlineDisplays().contains(b2ID)) — now NEW stream on A (id=\(vd1.displayID)); expect 5120x1440, 1920x1080 = FB bug:")
            _ = await captureTest(displayID: vd1.displayID, seconds: 2)
            try? await liveStream.stopCapture()
        }
        sem.signal()
    }
    while sem.wait(timeout: .now()) == .timedOut { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
    retainedDisplays.removeAll()
    settle(1)

case "identity":
    // probe 9: identity <phase1|phase2> — fixed IDs, check arrangement persistence
    let phase = args[2]
    let (d, _) = makeVirtualDisplay(name: "POC4I Identity", logicalW: 2560, logicalH: 1440, hiDPI: false,
                                    vendor: 0x7E57, product: 0x1D51, serial: 0x00C1)
    guard let vd = d else { exit(1) }
    retainedDisplays.append(vd)
    settle(2)
    let b = CGDisplayBounds(vd.displayID)
    print("phase=\(phase) id=\(vd.displayID) origin=(\(Int(b.origin.x)),\(Int(b.origin.y)))")
    listDisplays("identity \(phase)")
    if phase == "phase3" {
        // un-hijack: permanently remove any mirror onto the virtual display
        for id in onlineDisplays() where CGDisplayMirrorsDisplay(id) == vd.displayID {
            var cfg: CGDisplayConfigRef?
            var err = CGBeginDisplayConfiguration(&cfg)
            err = CGConfigureDisplayMirrorOfDisplay(cfg, id, kCGNullDirectDisplay)
            print("un-mirror id=\(id)=\(configError(err))")
            err = CGConfigureDisplayOrigin(cfg, id, 3840, 504)  // Samsung's normal spot
            print("restore origin id=\(id)=\(configError(err))")
            err = CGCompleteDisplayConfiguration(cfg, .permanently)
            print("complete(permanently)=\(configError(err))")
        }
        settle(2)
        listDisplays("after permanent un-hijack")
    }
    if phase == "phase1" {
        var cfg: CGDisplayConfigRef?
        var err = CGBeginDisplayConfiguration(&cfg)
        err = CGConfigureDisplayOrigin(cfg, vd.displayID, 1234, -1440)
        print("setOrigin(1234,-1440)=\(configError(err))")
        err = CGCompleteDisplayConfiguration(cfg, .permanently)
        print("complete(permanently)=\(configError(err))")
        settle(2)
        let b2 = CGDisplayBounds(vd.displayID)
        print("post-move origin=(\(Int(b2.origin.x)),\(Int(b2.origin.y)))")
    }
    retainedDisplays.removeAll()
    settle(1)

case "sckenum":
    let sem = DispatchSemaphore(value: 0)
    Task {
        if let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) {
            print("SCShareableContent.displays: \(content.displays.map { "\($0.displayID)(\($0.width)x\($0.height))" })")
        } else { print("SCShareableContent failed") }
        sem.signal()
    }
    while sem.wait(timeout: .now()) == .timedOut { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }

case "unmirror-glasses":
    guard let glasses = findGlasses() else { print("glasses not online"); exit(1) }
    print("glasses id=\(glasses) mirrors=\(CGDisplayMirrorsDisplay(glasses))")
    var ucfg: CGDisplayConfigRef?
    var uerr = CGBeginDisplayConfiguration(&ucfg)
    uerr = CGConfigureDisplayMirrorOfDisplay(ucfg, glasses, kCGNullDirectDisplay)
    print("un-mirror=\(configError(uerr))")
    // FIX-1 lesson: restore the slave's own mode in the SAME transaction.
    // Prefer SBS (3840x1080); fall back to 2D (1920x1080).
    let uopts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue!] as CFDictionary
    let umodes = (CGDisplayCopyAllDisplayModes(glasses, uopts) as? [CGDisplayMode]) ?? []
    let sbs = umodes.filter { $0.pixelWidth == 3840 && $0.pixelHeight == 1080 }.max { $0.refreshRate < $1.refreshRate }
    let twoD = umodes.filter { $0.pixelWidth == 1920 && $0.pixelHeight == 1080 }.max { $0.refreshRate < $1.refreshRate }
    if let native = sbs ?? twoD {
        uerr = CGConfigureDisplayWithDisplayMode(ucfg, glasses, native, nil)
        print("restore mode \(native.pixelWidth)x\(native.pixelHeight)@\(native.refreshRate)=\(configError(uerr))")
    }
    uerr = CGConfigureDisplayOrigin(ucfg, glasses, -1920, 0)
    print("restore origin(-1920,0)=\(configError(uerr))")
    uerr = CGCompleteDisplayConfiguration(ucfg, .permanently)
    print("complete(permanently)=\(configError(uerr))")
    settle(2)
    listDisplays("after unmirror-glasses")

case "glassesmode":
    // restore glasses to native mode: args = <W> <H> (e.g. 1920 1080 for 2D, 3840 1080 for SBS)
    guard let glasses = findGlasses() else { print("glasses not online"); exit(1) }
    let tw = args.count > 2 ? Int(args[2])! : 1920
    let th = args.count > 3 ? Int(args[3])! : 1080
    let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue!] as CFDictionary
    let modes = (CGDisplayCopyAllDisplayModes(glasses, opts) as? [CGDisplayMode]) ?? []
    let candidates = modes.filter { $0.width == tw && $0.height == th && $0.pixelWidth == tw }
    print("candidate modes: \(candidates.map { "\($0.width)x\($0.height)@\($0.refreshRate)" })")
    guard let best = candidates.max(by: { $0.refreshRate < $1.refreshRate }) else {
        print("no \(tw)x\(th) mode"); dumpAllModes(glasses); exit(1)
    }
    // kick: set a different mode first, then the target, transactionally + permanently
    if let kick = candidates.first(where: { $0.refreshRate != best.refreshRate }) {
        var kcfg: CGDisplayConfigRef?
        _ = CGBeginDisplayConfiguration(&kcfg)
        let ke = CGConfigureDisplayWithDisplayMode(kcfg, glasses, kick, nil)
        let kc = CGCompleteDisplayConfiguration(kcfg, .permanently)
        print("kick to @\(kick.refreshRate): configure=\(configError(ke)) complete=\(configError(kc))")
        settle(2)
    }
    var tcfg: CGDisplayConfigRef?
    _ = CGBeginDisplayConfiguration(&tcfg)
    let te = CGConfigureDisplayWithDisplayMode(tcfg, glasses, best, nil)
    let tc = CGCompleteDisplayConfiguration(tcfg, .permanently)
    print("target \(tw)x\(th)@\(best.refreshRate): configure=\(configError(te)) complete=\(configError(tc))")
    settle(3)
    let gm2 = CGDisplayCopyDisplayMode(glasses)
    print("glasses now (CG): \(gm2?.width ?? 0)x\(gm2?.height ?? 0) rr=\(gm2?.refreshRate ?? 0)")

case "unmirror":
    // break any mirror where the Samsung (19501/3372) is a slave; restore its origin+mode
    guard let samsung = onlineDisplays().first(where: { CGDisplayVendorNumber($0) == 19501 && CGDisplayModelNumber($0) == 3372 }) else {
        print("no Samsung online"); exit(1)
    }
    let master = CGDisplayMirrorsDisplay(samsung)
    print("samsung id=\(samsung) mirrors=\(master)")
    if master != kCGNullDirectDisplay {
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue!] as CFDictionary
        let modes = (CGDisplayCopyAllDisplayModes(samsung, opts) as? [CGDisplayMode]) ?? []
        func isNative(_ m: CGDisplayMode) -> Bool {
            let rrOK: Bool = abs(m.refreshRate - 72.0) < 0.6
            return m.width == 1920 && m.height == 1080 && rrOK && m.pixelWidth == 1920
        }
        var cfg: CGDisplayConfigRef?
        var err = CGBeginDisplayConfiguration(&cfg)
        err = CGConfigureDisplayMirrorOfDisplay(cfg, samsung, kCGNullDirectDisplay)
        print("un-mirror=\(configError(err))")
        if let native = modes.first(where: isNative) {
            err = CGConfigureDisplayWithDisplayMode(cfg, samsung, native, nil)
            print("restore 1920x1080@72=\(configError(err))")
        }
        err = CGConfigureDisplayOrigin(cfg, samsung, 3840, 504)
        print("restore origin=\(configError(err))")
        err = CGCompleteDisplayConfiguration(cfg, .permanently)
        print("complete(permanently)=\(configError(err))")
        settle(2)
    }
    listDisplays("after unmirror")

case "samsungmode":
    guard let samsung = onlineDisplays().first(where: { CGDisplayVendorNumber($0) == 19501 && CGDisplayModelNumber($0) == 3372 }) else {
        print("no Samsung online"); exit(1)
    }
    dumpAllModes(samsung, limit: 60)
    let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue!] as CFDictionary
    let modes = (CGDisplayCopyAllDisplayModes(samsung, opts) as? [CGDisplayMode]) ?? []
    func isNative(_ m: CGDisplayMode) -> Bool {
        let rrOK: Bool = abs(m.refreshRate - 72.0) < 0.6
        return m.width == 1920 && m.height == 1080 && rrOK && m.pixelWidth == 1920
    }
    guard let native = modes.first(where: isNative) else { print("native mode not found"); exit(1) }
    let derr = CGDisplaySetDisplayMode(samsung, native, nil)
    print("CGDisplaySetDisplayMode=\(configError(derr))")
    settle(3)
    let m = CGDisplayCopyDisplayMode(samsung)
    print("samsung now: \(m?.width ?? 0)x\(m?.height ?? 0) px=\(m?.pixelWidth ?? 0)x\(m?.pixelHeight ?? 0) rr=\(m?.refreshRate ?? 0)")

case "captureseq":
    // probe 4: needs glasses. (a) capture held -> config should fail 1004; (b) config first -> capture ok
    guard let glasses = findGlasses() else { print("RESULT: glasses not connected"); exit(1) }
    print("glasses id=\(glasses)")
    let partBOnly = args.count > 2 && args[2] == "b"
    if partBOnly {
        print("--- (b, fresh process) config first, then capture ---")
        let (dB, appliedB) = makeVirtualDisplay(name: "POC4I PreCap", logicalW: 1920, logicalH: 1080, hiDPI: false)
        if let x = dB { retainedDisplays.append(x) }
        settle(1.5)
        print("  pre-capture create applied=\(appliedB) online=\(dB.map { onlineDisplays().contains($0.displayID) } ?? false)")
        let cerr = CGDisplayCapture(glasses)
        print("  CGDisplayCapture after config=\(configError(cerr))")
        settle(1)
        print("  virtual still online under capture? \(dB.map { onlineDisplays().contains($0.displayID) } ?? false)")
        CGDisplayRelease(glasses)
        retainedDisplays.removeAll()
        settle(1)
        exit(0)
    }
    print("--- (a) capture held, then reconfigure ---")
    var err = CGDisplayCapture(glasses)
    print("CGDisplayCapture=\(configError(err))")
    var cfg: CGDisplayConfigRef?
    err = CGBeginDisplayConfiguration(&cfg)
    print("CGBeginDisplayConfiguration=\(configError(err))")
    if err == .success {
        let e2 = CGConfigureDisplayOrigin(cfg, glasses, -3840, 0)
        print("CGConfigureDisplayOrigin=\(configError(e2))")
        let e3 = CGCompleteDisplayConfiguration(cfg, .forSession)
        print("CGCompleteDisplayConfiguration=\(configError(e3))")
    }
    print("virtual display create while capture held:")
    let (dA, appliedA) = makeVirtualDisplay(name: "POC4I CapHeld", logicalW: 1920, logicalH: 1080, hiDPI: false)
    print("  create-under-capture applied=\(appliedA) id=\(dA?.displayID ?? 0)")
    if let x = dA { retainedDisplays.append(x) }
    settle(1.5)
    if let x = dA { print("  online contains it? \(onlineDisplays().contains(x.displayID))") }
    retainedDisplays.removeAll()
    err = CGDisplayRelease(glasses)
    print("CGDisplayRelease=\(configError(err))")
    settle(1)
    print("--- (b) config first, then capture ---")
    let (dB, appliedB) = makeVirtualDisplay(name: "POC4I PreCap", logicalW: 1920, logicalH: 1080, hiDPI: false)
    if let x = dB { retainedDisplays.append(x) }
    settle(1.5)
    print("  pre-capture create applied=\(appliedB)")
    err = CGDisplayCapture(glasses)
    print("  CGDisplayCapture after config=\(configError(err))")
    CGDisplayRelease(glasses)
    retainedDisplays.removeAll()
    settle(1)

case "mirror":
    // probes 5+6: needs glasses. mirror <holdSecs>
    guard let glasses = findGlasses() else { print("RESULT: glasses not connected"); exit(1) }
    let hold = args.count > 2 ? Double(args[2])! : 30
    let gm = CGDisplayCopyDisplayMode(glasses)
    print("glasses id=\(glasses) mode=\(gm?.width ?? 0)x\(gm?.height ?? 0) px=\(gm?.pixelWidth ?? 0)x\(gm?.pixelHeight ?? 0) rr=\(gm?.refreshRate ?? 0)")
    let vw = args.count > 3 ? UInt32(args[3])! : UInt32(gm?.width ?? 3840)
    let vh = args.count > 4 ? UInt32(args[4])! : UInt32(gm?.height ?? 1080)
    let (d, applied) = makeVirtualDisplay(name: "POC4I Mirror Source", logicalW: vw, logicalH: vh, hiDPI: false)
    guard let vd = d, applied else { print("virtual display failed"); exit(1) }
    retainedDisplays.append(vd)
    settle(0.5)  // force-hidpi settle delay before mirror config
    var cfg: CGDisplayConfigRef?
    var err = CGBeginDisplayConfiguration(&cfg)
    print("begin=\(configError(err))")
    err = CGConfigureDisplayMirrorOfDisplay(cfg, glasses, vd.displayID)  // glasses mirror the virtual
    print("CGConfigureDisplayMirrorOfDisplay(glasses<-virtual)=\(configError(err))")
    err = CGCompleteDisplayConfiguration(cfg, .forSession)
    print("complete(.forSession)=\(configError(err))")
    settle(2)
    listDisplays("mirror active")
    // probe 6: cursor — try to place the cursor inside the glasses' pre-mirror rect
    let gb = CGDisplayBounds(glasses)
    print("glasses bounds under mirror: (\(Int(gb.origin.x)),\(Int(gb.origin.y)) \(Int(gb.width))x\(Int(gb.height)))")
    let targetPt = CGPoint(x: gb.midX, y: gb.midY)
    let werr = CGWarpMouseCursorPosition(targetPt)
    settle(0.3)
    let loc = CGEvent(source: nil)?.location ?? .zero
    print("cursor warp to (\(Int(targetPt.x)),\(Int(targetPt.y))) err=\(configError(werr)) -> cursor now at (\(Int(loc.x)),\(Int(loc.y)))")
    for id in onlineDisplays() where CGDisplayBounds(id).contains(loc) {
        print("  cursor is inside bounds of display id=\(id)")
    }
    // SCK enumeration under mirror
    let sem = DispatchSemaphore(value: 0)
    Task {
        if let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) {
            print("SCShareableContent.displays under mirror: \(content.displays.map { $0.displayID })")
        }
        sem.signal()
    }
    while sem.wait(timeout: .now()) == .timedOut { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
    print("holding mirror \(hold)s — check System Settings / system_profiler now...")
    settle(hold)
    // teardown: remove mirror FIRST, release display LAST (force-hidpi ordering).
    // FIX-1 lesson: restore the slave's mode in the SAME transaction or it wedges.
    var cfg2: CGDisplayConfigRef?
    err = CGBeginDisplayConfiguration(&cfg2)
    err = CGConfigureDisplayMirrorOfDisplay(cfg2, glasses, kCGNullDirectDisplay)
    print("un-mirror=\(configError(err))")
    let gopts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue!] as CFDictionary
    let gmodes = (CGDisplayCopyAllDisplayModes(glasses, gopts) as? [CGDisplayMode]) ?? []
    if let gw = gm?.width, let gh = gm?.height,
       let native = gmodes.filter({ $0.width == gw && $0.height == gh && $0.pixelWidth == gw })
                          .max(by: { $0.refreshRate < $1.refreshRate }) {
        err = CGConfigureDisplayWithDisplayMode(cfg2, glasses, native, nil)
        print("restore glasses mode \(gw)x\(gh)@\(native.refreshRate)=\(configError(err))")
    }
    err = CGConfigureDisplayOrigin(cfg2, glasses, -1920, 0)
    print("restore glasses origin=\(configError(err))")
    err = CGCompleteDisplayConfiguration(cfg2, .forSession)
    print("complete un-mirror=\(configError(err))")
    settle(1)
    retainedDisplays.removeAll()
    settle(1)
    listDisplays("after mirror teardown")

case "teardown":
    // probe 10: create in a tight scope, release, verify in-process disappearance
    func createAndRelease() -> CGDirectDisplayID {
        var id: CGDirectDisplayID = 0
        autoreleasepool {
            let (d, _) = makeVirtualDisplay(name: "POC4I Teardown", logicalW: 2560, logicalH: 1440, hiDPI: false)
            guard let vd = d else { exit(1) }
            id = vd.displayID
            settle(2)
            print("before release: online contains \(id)? \(onlineDisplays().contains(id))")
            // vd goes out of scope here; autoreleasepool drains on block exit
        }
        return id
    }
    let vdID = createAndRelease()
    for i in 1...5 {
        settle(1)
        let present = onlineDisplays().contains(vdID)
        print("t+\(i)s after release: online contains \(vdID)? \(present)")
        if !present { break }
    }
    listDisplays("after in-process teardown")

default:
    print("""
    usage: probes <cmd>
      list
      fixlg
      create <W> <H> <hidpi 0|1> <holdSecs> [rates]
      sck <W> <H> <hidpi 0|1> [two]
      identity <phase1|phase2>
      captureseq        (needs glasses)
      mirror [holdSecs] (needs glasses)
    """)
}
