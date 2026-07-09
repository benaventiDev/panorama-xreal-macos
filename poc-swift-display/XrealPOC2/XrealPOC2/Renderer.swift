//
//  Renderer.swift
//  XrealPOC2
//

import Metal
import MetalKit
import QuartzCore
import simd

/// POC 4J-2 — one floating virtual monitor in the AR scene. Each has its own
/// world placement, size, aspect (from its display's resolution), and live
/// screen-capture texture. The head-tracking reference, billboard mode, IPD,
/// and motion prediction are GLOBAL (one head, one wall) and live on Renderer.
final class VirtualMonitor {
    let index: Int                 // 1-based, matches "Xreal Monitor <index>"
    var worldPosition: SIMD3<Float>
    var scale: Float
    /// width / height of the captured display — the quad's aspect, so text
    /// isn't distorted regardless of the monitor's resolution. POC 4J-3c: `var`
    /// so a source change (own↔mirror) can retarget the quad to the mirrored
    /// display's aspect.
    var aspect: Float
    /// POC 4J-3d — cosmetic AR ROLL, in DEGREES, about the panel's own view/Z
    /// (face) axis. Composed AFTER the yaw billboard + face-pitch (see draw()) so
    /// the tilt is always about the panel's face, whatever its position on the
    /// wall, and applies in full-billboard mode too. The desktop inside stays
    /// landscape — this only tilts the quad.
    var rollDegrees: Float
    /// The SCK capture feeding this monitor's texture. nil until the stream is
    /// wired (or after teardown); the renderer falls back to the test image.
    var capture: ScreenCapture?

    init(index: Int, worldPosition: SIMD3<Float>, scale: Float, aspect: Float,
         rollDegrees: Float = 0) {
        self.index = index
        self.worldPosition = worldPosition
        self.scale = scale
        self.aspect = aspect
        self.rollDegrees = rollDegrees
    }
}

class Renderer: NSObject, MTKViewDelegate {

    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let pipelineState: MTLRenderPipelineState
    let positionBuffer: MTLBuffer
    let uvBuffer: MTLBuffer
    let texture: MTLTexture          // POC 4A fallback (test-image.png)
    let whiteTexture: MTLTexture     // 1×1 white, tinted for the selection border
    let samplerState: MTLSamplerState

    var imu: XrealIMU?
    var referenceQuaternion: simd_quatf?
    var ipd: Float = 0.063
    var frameCount: Int = 0

    // POC 4J-3b — a rolling render FPS (EMA) surfaced in the Settings About tab.
    // Cheap; updated once per draw. AV-6 keeps the authoritative timing in the log.
    private(set) var measuredFPS: Double = 0
    private var lastDrawTime: CFTimeInterval = 0

    // POC 4J-2 — the monitors currently in the scene, index-ordered. Populated
    // by AppDelegate from the loaded/derived arrangement once the virtual
    // displays exist. `selectedIndex` (1-based) is the target of the resize /
    // nudge hotkeys and gets a highlight border.
    private(set) var monitors: [VirtualMonitor] = []
    private(set) var selectedIndex: Int = 1

    /// Invoked (main thread) after any PERSISTABLE change — a nudge, resize,
    /// depth change, or billboard toggle — so AppDelegate can save the
    /// arrangement (debounced). NOT called on selection or head recenter
    /// (those aren't part of the saved layout).
    var onArrangementChanged: (() -> Void)?

    // POC 4A — quad geometry is now a UNIT quad (−0.5…0.5) centered at origin.
    // Per-monitor world size is applied via a non-uniform scale matrix in the
    // model (width = baseMonitorHeight × aspect × userScale, height =
    // baseMonitorHeight × userScale), so one vertex buffer serves every
    // monitor whatever its resolution. Depth (Z) is nominally fixed — all
    // monitors on a virtual "wall" — but the ,/. keys can still nudge it for
    // debugging (design feedback: Z is debug-only, X/Y is the production UX).
    private let baseMonitorHeight: Float = 0.45   // metres, before userScale
    private let minQuadZ: Float = -0.3            // closest allowed (negative = in front)
    private let minQuadScale: Float = 0.25
    private let maxQuadScale: Float = 10.0
    /// POC 4J-3d — clamp for the cosmetic fine roll (Feature A). Beyond this a
    /// tilt stops reading as an intentional adjustment; the 90° case is the
    /// separate display-level portrait orientation (Feature B), not roll.
    private let maxRollDegrees: Float = 45.0
    /// Selection-highlight border thickness, in world metres, added around the
    /// selected monitor. Constant thickness regardless of monitor size.
    private let borderMargin: Float = 0.012
    private let highlightColor = SIMD4<Float>(0.15, 0.95, 0.55, 1.0) // vivid green frame

    // POC 4J-3b (Task 0.1) — the selection highlight no longer persists. Selecting
    // a monitor (⌘⌥1/2/3 or menu) flashes the green border for `selectionHold`
    // seconds, then fades over `selectionFade` seconds to nothing. Move Mode still
    // shows a persistent border (see draw()). Stamped in selectMonitor().
    private var selectionShownAt: CFTimeInterval = 0
    private let selectionHold: Double = 1.0
    private let selectionFade: Double = 0.4

    // POC 4J-3b (Task 0.3) — "Identify Monitors": a big numeral rendered on each
    // monitor in AR (selected one in the highlight colour), all fading after a few
    // seconds. Triggered by the command layer (hotkey / menu / settings button).
    private var identifyShownAt: CFTimeInterval = 0
    private let identifyHold: Double = 3.0
    private let identifyFade: Double = 0.8

    // POC 4J-3b (Task 3) — first-run in-AR tutorial caption naming the three
    // essentials, shown once at the end of onboarding, then fading away.
    private var tutorialShownAt: CFTimeInterval = 0
    private let tutorialHold: Double = 7.0
    private let tutorialFade: Double = 1.0
    /// Stacked as separate lines in AR (one quad each) so the caption stays
    /// legible within the ~38° horizontal FoV. ⌘⌥ glyphs are literal.
    private let tutorialLines = [
        "\u{2318}\u{2325}R   Recenter",
        "\u{2318}\u{2325}M   Move Mode",
        "\u{2318}\u{2325}I   Identify monitors",
        "Menu-bar icon for the rest",
    ]

    // POC 4J-3c — a brief AR toast (source-change confirmation / auto-revert
    // notice), front-and-below-centre, fading after a short hold. Reuses the
    // overlay machinery + TextTextureFactory. Set by showToast().
    private var toastShownAt: CFTimeInterval = 0
    private var toastText: String = ""
    private let toastHold: Double = 2.2
    private let toastFade: Double = 0.6

    /// Renders the identify numerals + tutorial caption to textures (cached).
    private var textFactory: TextTextureFactory!

    // POC 4J-3a — Move Mode. While active, the selected monitor's border
    // switches to a distinct color and thickens so it's unmistakable that the
    // monitor is being manipulated (the 4J-2 selection frame, intensified for
    // the mode). Purely visual; the mode's input routing lives in
    // EventTapController + AppDelegate.
    var moveModeActive = false
    private let moveHighlightColor = SIMD4<Float>(1.0, 0.55, 0.10, 1.0) // vivid orange frame

    // POC 4E — billboard mode is GLOBAL (the whole wall shares one facing
    // rule). Default .yawOnly (wall-mounted feel) per the 4E wear-test.
    enum BillboardMode { case full, yawOnly }
    var billboardMode: BillboardMode = .yawOnly
    var isBillboardYawOnly: Bool { billboardMode == .yawOnly }

    // POC 3C — motion prediction (see draw()).
    var predictionAheadMs: Float = 20.0

    // Stability-based reference capture (unchanged from POC 4I).
    private var stabilityBuffer: [simd_quatf] = []
    private let stabilityBufferCapacity = 20
    private let stabilitySampleStride = 6
    private var lastSampleFrame: Int = -1_000_000
    private let stabilityAngleThreshold: Float = 2.0 * (.pi / 180.0)
    private var calibrationStartTime: CFAbsoluteTime?
    private var pendingRecenter: Bool = false
    // POC 4J-3c — a USER-initiated recenter must always resolve, even if the head
    // never holds still enough for the strict stability gate (natural micro-motion
    // in a worn HMD can keep it from ever capturing). If a pending recenter hasn't
    // captured within this timeout, capture the current pose anyway.
    private var recenterRequestedAt: CFTimeInterval = 0
    private let recenterTimeout: Double = 2.5

    let verticalFOV: Float = 22.0 * (.pi / 180.0)

    @MainActor
    init?(metalKitView: MTKView) {
        guard let device = metalKitView.device else { return nil }
        self.device = device

        guard let queue = device.makeCommandQueue() else { return nil }
        self.commandQueue = queue

        metalKitView.colorPixelFormat = .bgra8Unorm_srgb
        metalKitView.depthStencilPixelFormat = .invalid
        metalKitView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)

        guard let library = device.makeDefaultLibrary(),
              let vertFunc = library.makeFunction(name: "vertexShader"),
              let fragFunc = library.makeFunction(name: "fragmentShader") else {
            print("Failed to load shader functions")
            return nil
        }

        let pipelineDesc = MTLRenderPipelineDescriptor()
        pipelineDesc.vertexFunction = vertFunc
        pipelineDesc.fragmentFunction = fragFunc
        pipelineDesc.colorAttachments[0].pixelFormat = metalKitView.colorPixelFormat
        // POC 4J-3b — standard (straight) alpha blending so the in-AR overlays
        // (identify numerals, tutorial caption) and the fading selection border
        // composite over the monitor content. Existing content/border draws use
        // alpha 1 over a black background, so their output is unchanged.
        pipelineDesc.colorAttachments[0].isBlendingEnabled = true
        pipelineDesc.colorAttachments[0].rgbBlendOperation = .add
        pipelineDesc.colorAttachments[0].alphaBlendOperation = .add
        pipelineDesc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        pipelineDesc.colorAttachments[0].sourceAlphaBlendFactor = .sourceAlpha
        pipelineDesc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        pipelineDesc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        do {
            self.pipelineState = try device.makeRenderPipelineState(descriptor: pipelineDesc)
        } catch {
            print("Pipeline state creation failed: \(error)")
            return nil
        }

        // Unit quad in local space (−0.5…0.5), centered at origin. Per-monitor
        // world size + placement are applied via the model matrix in draw().
        let h: Float = 0.5
        let positions: [SIMD4<Float>] = [
            SIMD4(-h, -h, 0, 1), SIMD4( h, -h, 0, 1), SIMD4( h,  h, 0, 1),
            SIMD4(-h, -h, 0, 1), SIMD4( h,  h, 0, 1), SIMD4(-h,  h, 0, 1),
        ]
        // UVs flip v (image origin top-left; quad local +y up).
        let uvs: [SIMD2<Float>] = [
            SIMD2(0, 1), SIMD2(1, 1), SIMD2(1, 0),
            SIMD2(0, 1), SIMD2(1, 0), SIMD2(0, 0),
        ]
        guard let pb = device.makeBuffer(bytes: positions,
                                          length: positions.count * MemoryLayout<SIMD4<Float>>.stride,
                                          options: .storageModeShared),
              let ub = device.makeBuffer(bytes: uvs,
                                          length: uvs.count * MemoryLayout<SIMD2<Float>>.stride,
                                          options: .storageModeShared) else {
            print("Failed to create vertex buffers")
            return nil
        }
        self.positionBuffer = pb
        self.uvBuffer = ub

        // POC 4A fallback texture (shown until each monitor's first capture
        // frame arrives, or if Screen Recording is denied).
        let loader = MTKTextureLoader(device: device)
        let textureOptions: [MTKTextureLoader.Option: Any] = [
            .SRGB: true,
            .generateMipmaps: true,
            .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue),
        ]
        guard let url = Bundle.main.url(forResource: "test-image", withExtension: "png") else {
            print("Failed to locate test-image.png in bundle")
            return nil
        }
        do {
            self.texture = try loader.newTexture(URL: url, options: textureOptions)
        } catch {
            print("Texture load failed: \(error)")
            return nil
        }

        // POC 4J-2 — 1×1 white texture for the selection border (tinted by the
        // fragment shader's `tint` uniform).
        let whiteDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        whiteDesc.usage = .shaderRead
        guard let white = device.makeTexture(descriptor: whiteDesc) else {
            print("Failed to create white texture")
            return nil
        }
        var whitePixel: [UInt8] = [255, 255, 255, 255]
        white.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0,
                      withBytes: &whitePixel, bytesPerRow: 4)
        self.whiteTexture = white

        let samplerDesc = MTLSamplerDescriptor()
        samplerDesc.minFilter = .linear
        samplerDesc.magFilter = .linear
        samplerDesc.mipFilter = .linear
        samplerDesc.sAddressMode = .clampToEdge
        samplerDesc.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: samplerDesc) else {
            print("Failed to create sampler state")
            return nil
        }
        self.samplerState = sampler

        super.init()

        self.textFactory = TextTextureFactory(device: device)
    }

    // MARK: - POC 4J-2 monitor management

    /// Replace the scene's monitors from the (loaded or default) arrangement.
    /// Captures are wired separately via `attachCapture` once the SCK streams
    /// start. Clamps the selection into range.
    func setMonitors(_ specs: [(index: Int, aspect: Float, position: SIMD3<Float>, scale: Float, roll: Float)]) {
        monitors = specs.map {
            VirtualMonitor(index: $0.index, worldPosition: $0.position, scale: $0.scale,
                           aspect: $0.aspect, rollDegrees: $0.roll)
        }
        if !monitors.contains(where: { $0.index == selectedIndex }) {
            selectedIndex = monitors.first?.index ?? 1
        }
        print("Monitors set: \(monitors.map { "#\($0.index) aspect=\(String(format: "%.2f", $0.aspect))" })")
    }

    func attachCapture(_ capture: ScreenCapture, toMonitorIndex index: Int) {
        monitors.first { $0.index == index }?.capture = capture
    }

    /// POC 4J-3a — add a single monitor quad WITHOUT disturbing the existing
    /// ones (their live positions + capture textures survive). Used by the
    /// menu-bar "Add Monitor" path. Its SCK capture is wired separately.
    func addMonitor(index: Int, aspect: Float, position: SIMD3<Float>, scale: Float,
                    rollDegrees: Float = 0) {
        guard !monitors.contains(where: { $0.index == index }) else { return }
        monitors.append(VirtualMonitor(index: index, worldPosition: position,
                                       scale: scale, aspect: aspect, rollDegrees: rollDegrees))
        monitors.sort { $0.index < $1.index }
        print("Added monitor #\(index) (now \(monitors.count) in scene)")
    }

    /// POC 4J-3a — remove a single monitor quad (menu-bar "Remove Monitor").
    /// Its ScreenCapture is stopped/released by AppDelegate; dropping the
    /// VirtualMonitor also drops its texture ref. Fixes the selection if the
    /// removed monitor was selected.
    func removeMonitor(index: Int) {
        monitors.removeAll { $0.index == index }
        if selectedIndex == index { selectedIndex = monitors.last?.index ?? 1 }
        print("Removed monitor #\(index) (now \(monitors.count) in scene)")
    }

    func detachAllCaptures() {
        for m in monitors { m.capture = nil }
    }

    /// POC 4J-3c — drop one monitor's capture (source switch): it falls back to
    /// the test image until the new stream's first frame arrives.
    func detachCapture(fromMonitorIndex index: Int) {
        monitors.first { $0.index == index }?.capture = nil
    }

    /// POC 4J-3c — update a monitor's quad aspect when its source changes and the
    /// mirrored display's aspect differs from the monitor's own resolution.
    func setMonitorAspect(index: Int, _ aspect: Float) {
        guard aspect > 0, let m = monitors.first(where: { $0.index == index }) else { return }
        m.aspect = aspect
    }

    /// Select the monitor the resize / nudge / depth hotkeys target. Shows a
    /// highlight border. No-op (with a log) for an out-of-range index.
    func selectMonitor(_ index: Int) {
        guard monitors.contains(where: { $0.index == index }) else {
            print("Select monitor \(index): no such monitor (have \(monitors.count))")
            return
        }
        selectedIndex = index
        selectionShownAt = CACurrentMediaTime()   // flash-and-fade (Task 0.1)
        print("Selected monitor \(index)")
    }

    // MARK: - POC 4J-3b overlays + absolute placement

    /// Trigger the "Identify Monitors" overlay (Task 0.3) — big numerals on each
    /// monitor in AR, fading after a few seconds. Purely visual.
    func identify() {
        identifyShownAt = CACurrentMediaTime()
        print("Identify monitors — showing numerals")
    }

    /// Show the first-run tutorial caption in AR once (Task 3), then let it fade.
    func showTutorial() {
        tutorialShownAt = CACurrentMediaTime()
        print("Tutorial overlay shown")
    }

    /// POC 4J-3c — flash a short caption in AR (source change / auto-revert), then
    /// let it fade. Purely visual.
    func showToast(_ text: String) {
        toastText = text
        toastShownAt = CACurrentMediaTime()
        print("Toast: \(text)")
    }

    /// POC 4J-3b — set the selected/other monitor's ABSOLUTE on-wall position
    /// (Settings X/Y steppers). Same depth clamp as nudge; persists.
    func setMonitorPosition(index: Int, x: Float, y: Float) {
        guard let m = monitors.first(where: { $0.index == index }) else { return }
        m.worldPosition.x = x
        m.worldPosition.y = y
        if m.worldPosition.z > minQuadZ { m.worldPosition.z = minQuadZ }
        print(String(format: "Monitor %d position set: (x=%+.2f, y=%+.2f) m", index, x, y))
        onArrangementChanged?()
    }

    /// POC 4J-3b — set a monitor's ABSOLUTE scale (Settings size stepper), clamped.
    func setMonitorScale(index: Int, _ scale: Float) {
        guard let m = monitors.first(where: { $0.index == index }) else { return }
        m.scale = max(minQuadScale, min(maxQuadScale, scale))
        print(String(format: "Monitor %d scale set: %.2fx", index, m.scale))
        onArrangementChanged?()
    }

    /// POC 4J-3d (Feature A) — roll the SELECTED monitor by `delta` degrees
    /// (hotkeys ⌘⌥[ / ⌘⌥], ⇧ = coarse). Clamped to ±maxRollDegrees; persists.
    func rotateSelected(byDegrees delta: Float) {
        guard let m = selectedMonitor else { return }
        m.rollDegrees = max(-maxRollDegrees, min(maxRollDegrees, m.rollDegrees + delta))
        print(String(format: "Monitor %d roll: %+.0f°", m.index, m.rollDegrees))
        onArrangementChanged?()
    }

    /// POC 4J-3d (Feature A) — set a monitor's ABSOLUTE roll in degrees (Settings
    /// stepper; reset-to-0 passes 0). Clamped; persists.
    func setMonitorRoll(index: Int, degrees: Float) {
        guard let m = monitors.first(where: { $0.index == index }) else { return }
        m.rollDegrees = max(-maxRollDegrees, min(maxRollDegrees, degrees))
        print(String(format: "Monitor %d roll set: %+.0f°", index, m.rollDegrees))
        onArrangementChanged?()
    }

    /// Linear flash-and-fade weight for a timed overlay: 1 during `hold`, ramping
    /// to 0 across `fade`, then 0. Returns 0 if never shown.
    private func overlayAlpha(shownAt: CFTimeInterval, hold: Double, fade: Double,
                              now: CFTimeInterval) -> Float {
        guard shownAt > 0 else { return 0 }
        let age = now - shownAt
        if age < 0 { return 0 }
        if age <= hold { return 1 }
        if age <= hold + fade { return Float(1.0 - (age - hold) / fade) }
        return 0
    }

    private var selectedMonitor: VirtualMonitor? {
        monitors.first { $0.index == selectedIndex } ?? monitors.first
    }

    /// Nudge the selected monitor along the wall. `delta` is world metres;
    /// callers pass X/Y for on-wall moves and Z (,/.) for debug depth.
    func nudgeSelected(by delta: SIMD3<Float>) {
        guard let m = selectedMonitor else { return }
        m.worldPosition += delta
        if m.worldPosition.z > minQuadZ { m.worldPosition.z = minQuadZ }
        print(String(format: "Monitor %d position: (x=%+.2f, y=%+.2f, z=%+.2f) m",
                     m.index, m.worldPosition.x, m.worldPosition.y, m.worldPosition.z))
        onArrangementChanged?()
    }

    func adjustSelectedScale(by multiplier: Float) {
        guard let m = selectedMonitor else { return }
        let target = m.scale * multiplier
        let clamped = max(minQuadScale, min(maxQuadScale, target))
        let atBound = (clamped != target)
        m.scale = clamped
        let w = baseMonitorHeight * m.aspect * m.scale
        let hgt = baseMonitorHeight * m.scale
        print(String(format: "Monitor %d scale: %.2fx (%.2f m × %.2f m)%@",
                     m.index, m.scale, w, hgt, atBound ? " [at bound]" : ""))
        onArrangementChanged?()
    }

    /// POC 4J-3a — continuous (mouse-drag) move of the selected monitor along
    /// the wall. Same clamp as `nudgeSelected` but SILENT: Move Mode fires this
    /// dozens of times per second, so it skips the per-call log and lets the
    /// debounced arrangement save collapse the burst into one write.
    func moveSelected(by delta: SIMD3<Float>) {
        guard let m = selectedMonitor else { return }
        m.worldPosition += delta
        if m.worldPosition.z > minQuadZ { m.worldPosition.z = minQuadZ }
        onArrangementChanged?()
    }

    /// POC 4J-3a — continuous (scroll-wheel) resize of the selected monitor.
    /// Silent counterpart of `adjustSelectedScale`, for the same reason.
    func scaleSelected(by multiplier: Float) {
        guard let m = selectedMonitor else { return }
        m.scale = max(minQuadScale, min(maxQuadScale, m.scale * multiplier))
        onArrangementChanged?()
    }

    /// POC 4J-3a — per-monitor recenter (select + R): bring ONLY the selected
    /// monitor back to dead-center of the wall (x=y=0 → straight ahead of the
    /// recentered head), leaving depth, size, and every other monitor untouched.
    /// The rigid-group "recenter the whole wall" is `recenter()` (⌘⌥R).
    func recenterSelectedMonitor() {
        guard let m = selectedMonitor else { return }
        m.worldPosition.x = 0
        m.worldPosition.y = 0
        print("Monitor \(m.index) recentered to front-center")
        onArrangementChanged?()
    }

    /// Current world placement of every monitor, for serialization.
    func arrangementSnapshot() -> [(index: Int, position: SIMD3<Float>, scale: Float, roll: Float)] {
        monitors.map { ($0.index, $0.worldPosition, $0.scale, $0.rollDegrees) }
    }

    func recenter() {
        // GLOBAL head recenter: re-anchor the whole wall to the current head pose.
        // Prefers a still moment (strict gate) but ALWAYS resolves within
        // recenterTimeout so it never silently does nothing. Not part of the saved
        // arrangement.
        pendingRecenter = true
        stabilityBuffer.removeAll()
        calibrationStartTime = CFAbsoluteTimeGetCurrent()
        recenterRequestedAt = CACurrentMediaTime()
        selectionShownAt = CACurrentMediaTime()   // flash the anchor monitor now
        showToast("Recentering on Monitor \(selectedIndex) — hold still…")
        poc4jLog("recenter", "requested — anchor = monitor \(selectedIndex), " +
            "waiting for a still moment (timeout \(recenterTimeout)s)")
    }

    func adjustIPD(by delta: Float) {
        ipd += delta
        print(String(format: "IPD: %.1f mm", ipd * 1000))
    }

    func toggleBillboardMode() {
        switch billboardMode {
        case .full:
            billboardMode = .yawOnly
            print("Billboard mode: YAW-ONLY (upright under pitch/roll)")
        case .yawOnly:
            billboardMode = .full
            print("Billboard mode: FULL (faces eye on all axes)")
        }
        onArrangementChanged?()
    }

    // MARK: - Matrix helpers

    private func perspectiveMatrix(fovY: Float, aspect: Float, near: Float, far: Float) -> float4x4 {
        let yScale = 1.0 / tan(fovY / 2.0)
        let xScale = yScale / aspect
        let zScale = far / (near - far)
        return float4x4(columns: (
            SIMD4(xScale, 0, 0, 0),
            SIMD4(0, yScale, 0, 0),
            SIMD4(0, 0, zScale, -1),
            SIMD4(0, 0, zScale * near, 0)
        ))
    }

    private func translationMatrix(_ t: SIMD3<Float>) -> float4x4 {
        return float4x4(columns: (
            SIMD4(1, 0, 0, 0),
            SIMD4(0, 1, 0, 0),
            SIMD4(0, 0, 1, 0),
            SIMD4(t.x, t.y, t.z, 1)
        ))
    }

    /// Rotation about the X (horizontal) axis by `angle` radians. Positive tilts a
    /// panel's face downward (its +Z normal rotates toward −Y).
    private func rotationXMatrix(_ angle: Float) -> float4x4 {
        let c = cos(angle), s = sin(angle)
        return float4x4(columns: (
            SIMD4(1, 0, 0, 0),
            SIMD4(0, c, s, 0),
            SIMD4(0, -s, c, 0),
            SIMD4(0, 0, 0, 1)
        ))
    }

    /// Rotation about the Z (view/face) axis by `angle` radians — the panel's own
    /// roll. Composed after the billboard + face-pitch so it tilts the quad in its
    /// own plane regardless of where the monitor hangs (POC 4J-3d Feature A).
    private func rotationZMatrix(_ angle: Float) -> float4x4 {
        let c = cos(angle), s = sin(angle)
        return float4x4(columns: (
            SIMD4( c, s, 0, 0),
            SIMD4(-s, c, 0, 0),
            SIMD4( 0, 0, 1, 0),
            SIMD4( 0, 0, 0, 1)
        ))
    }

    /// POC 4J-3c — pitch (radians about the panel's horizontal axis) that aims a
    /// monitor at the eye (origin) vertically, based on its world height: 0 at eye
    /// level, tilting its face down as it rises, up as it drops. Yaw is handled
    /// separately by the billboard. Only meaningful in yaw-only mode.
    private func facePitch(for pos: SIMD3<Float>) -> Float {
        let horizontal = sqrt(pos.x * pos.x + pos.z * pos.z)
        guard horizontal > 1e-3 else { return 0 }
        return atan2(pos.y, horizontal)
    }

    private func scaleMatrix(_ x: Float, _ y: Float, _ z: Float) -> float4x4 {
        return float4x4(columns: (
            SIMD4(x, 0, 0, 0),
            SIMD4(0, y, 0, 0),
            SIMD4(0, 0, z, 0),
            SIMD4(0, 0, 0, 1)
        ))
    }

    /// The heading-only (yaw about world-up = +Y) component of a Metal-frame
    /// rotation, discarding pitch/roll. Same extraction the yaw-only billboard
    /// uses; also used to build a heading-only recenter reference so the wall
    /// stays gravity-vertical.
    private static func yawOnly(_ q: simd_quatf) -> simd_quatf {
        let qw = q.real, qx = q.imag.x, qy = q.imag.y, qz = q.imag.z
        let yaw = atan2(2 * (qw * qy + qx * qz), 1 - 2 * (qy * qy + qx * qx))
        return simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0))
    }

    // Largest pairwise axis-angle distance in the buffer, in radians.
    private func maxPairwiseAxisAngle(_ quats: [simd_quatf]) -> Float {
        var minAbsDot: Float = 1.0
        for i in 0..<quats.count {
            let vi = quats[i].vector
            for j in (i + 1)..<quats.count {
                let vj = quats[j].vector
                let d = abs(vi.x * vj.x + vi.y * vj.y + vi.z * vj.z + vi.w * vj.w)
                if d < minAbsDot { minAbsDot = d }
            }
        }
        return 2.0 * acos(max(-1.0, min(1.0, minAbsDot)))
    }

    // MARK: - MTKViewDelegate

    func draw(in view: MTKView) {
        frameCount += 1
        if frameCount % 60 == 1 {
            pocPrint("[draw] frame=\(frameCount) monitors=\(monitors.count) sel=\(selectedIndex) imu=\(imu != nil ? "set" : "nil") ref=\(referenceQuaternion != nil ? "captured" : "nil")")
        }
        var headRotation = matrix_identity_float4x4
        var billboardRotation = matrix_identity_float4x4

        if let raw = imu?.latestQuaternion() {
            // POC 3C — extrapolate forward by predictionAheadMs (see original
            // derivation notes; unchanged).
            let dt = predictionAheadMs / 1000.0
            let predicted: simd_quatf
            if let omegaBody = imu?.latestAngularVelocity() {
                let omegaNED = SIMD3<Float>(-omegaBody.z, omegaBody.x, -omegaBody.y)
                let omegaMag = simd_length(omegaNED)
                let deltaQ: simd_quatf
                if omegaMag > 1e-6 {
                    deltaQ = simd_quatf(angle: omegaMag * dt, axis: omegaNED / omegaMag)
                } else {
                    deltaQ = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
                }
                predicted = raw * deltaQ
            } else {
                predicted = raw
            }

            if frameCount - lastSampleFrame >= stabilitySampleStride {
                lastSampleFrame = frameCount

                if calibrationStartTime == nil {
                    calibrationStartTime = CFAbsoluteTimeGetCurrent()
                    print("Calibrating — waiting for AHRS to stabilize…")
                }

                stabilityBuffer.append(predicted)
                if stabilityBuffer.count > stabilityBufferCapacity {
                    stabilityBuffer.removeFirst()
                }

                let wantsCapture = (referenceQuaternion == nil) || pendingRecenter
                if wantsCapture {
                    var stillEnough = false
                    if stabilityBuffer.count == stabilityBufferCapacity {
                        let spread = maxPairwiseAxisAngle(stabilityBuffer)
                        if lastSampleFrame % (stabilitySampleStride * 20) < stabilitySampleStride {
                            pocPrint(String(format: "[stability] spread=%.2f° (need <%.2f°)",
                                            spread * 180.0 / .pi,
                                            stabilityAngleThreshold * 180.0 / .pi))
                        }
                        stillEnough = spread < stabilityAngleThreshold
                    }
                    // POC 4J-3c: a user recenter also captures on timeout so it can't
                    // silently do nothing when the head never fully settles.
                    let recenterTimedOut = pendingRecenter
                        && (CACurrentMediaTime() - recenterRequestedAt) > recenterTimeout
                    if stillEnough || recenterTimedOut {
                        let isFirstCapture = (referenceQuaternion == nil)
                        referenceQuaternion = predicted
                        pendingRecenter = false
                        let elapsed = CFAbsoluteTimeGetCurrent() - (calibrationStartTime ?? 0)
                        let label = isFirstCapture ? "Calibration complete" : "Recentered"
                        print(String(format: "%@ after %.1f s — reference captured", label, elapsed))
                        if !isFirstCapture {
                            // POC 4J-3c: rigid-group shift so the SELECTED monitor's
                            // centre lands exactly where you're LOOKING — on the gaze
                            // ray at the monitor's depth, not just at the world origin
                            // (which is only dead-centre when the gaze is perfectly
                            // level). Relative layout + depth preserved; the selection
                            // border flashes so the anchor is obvious.
                            if let sel = selectedMonitor {
                                let ned2m = simd_quatf(ix: 0.5, iy: 0.5, iz: -0.5, r: 0.5)
                                let headMetal = ned2m * predicted * ned2m.inverse
                                let renderRot = headMetal * Self.yawOnly(headMetal).inverse
                                let gaze = renderRot.act(SIMD3<Float>(0, 0, -1))
                                // Intersect the gaze ray (from the eye at origin) with
                                // the monitor's depth plane. Skip at extreme pitch
                                // (near-parallel to the plane) to avoid blow-up.
                                if abs(gaze.z) > 0.2 {
                                    let t = sel.worldPosition.z / gaze.z   // both negative → t>0
                                    let targetX = t * gaze.x, targetY = t * gaze.y
                                    let shiftX = targetX - sel.worldPosition.x
                                    let shiftY = targetY - sel.worldPosition.y
                                    if shiftX != 0 || shiftY != 0 {
                                        for m in monitors {
                                            m.worldPosition.x += shiftX
                                            m.worldPosition.y += shiftY
                                        }
                                        onArrangementChanged?()
                                    }
                                }
                            }
                            selectionShownAt = CACurrentMediaTime()
                            showToast("Recentered")
                            poc4jLog("recenter", String(format: "captured after %.1fs (%@) — " +
                                "selected monitor %d centred", elapsed,
                                recenterTimedOut ? "timeout" : "still", selectedIndex))
                        }
                    }
                }
            }

            if let ref = referenceQuaternion {
                let nedToMetalQuat = simd_quatf(ix: 0.5, iy: 0.5, iz: -0.5, r: 0.5)
                // Absolute head + reference orientations in the Metal frame (Y-up,
                // gravity-referenced — the IMU's AHRS fuses the accelerometer, so
                // pitch/roll are absolute and only yaw drifts).
                let headMetal = nedToMetalQuat * predicted * nedToMetalQuat.inverse
                let refMetal = nedToMetalQuat * ref * nedToMetalQuat.inverse
                // POC 4J-3c: remove ONLY the reference's heading (yaw about world-up),
                // NOT its pitch/roll — so the wall stays truly gravity-vertical no
                // matter how the head was angled at recenter. Fixes the side-monitor
                // horizontal-axis tilt and the "whole wall pitched because I
                // recentered while looking up" case. (Was: `head * ref.inverse`,
                // which baked the reference's full pitch/roll into the world.)
                let renderRot = headMetal * Self.yawOnly(refMetal).inverse
                headRotation = float4x4(renderRot)

                switch billboardMode {
                case .full:
                    billboardRotation = headRotation
                case .yawOnly:
                    billboardRotation = float4x4(Self.yawOnly(renderRot))
                }
            }
        }

        let invRotation = headRotation.inverse
        let aspect: Float = 1920.0 / 1080.0
        let projection = perspectiveMatrix(fovY: verticalFOV, aspect: aspect, near: 0.1, far: 100.0)

        let leftView  = invRotation * translationMatrix(SIMD3( ipd / 2, 0, 0))
        let rightView = invRotation * translationMatrix(SIMD3(-ipd / 2, 0, 0))

        guard let passDesc = view.currentRenderPassDescriptor,
              let cmdBuf = commandQueue.makeCommandBuffer(),
              let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: passDesc) else { return }

        let w = view.drawableSize.width
        let h = view.drawableSize.height
        let halfW = w / 2.0

        encoder.setRenderPipelineState(pipelineState)
        encoder.setVertexBuffer(positionBuffer, offset: 0, index: 0)
        encoder.setVertexBuffer(uvBuffer, offset: 0, index: 2)
        encoder.setFragmentSamplerState(samplerState, index: 0)

        // Draw both eyes. Each eye: draw every monitor (selection border first,
        // then content on top — no depth buffer, so paint order is the layering).
        let eyes: [(viewport: MTLViewport, view: float4x4)] = [
            (MTLViewport(originX: 0, originY: 0, width: halfW, height: h, znear: 0, zfar: 1), leftView),
            (MTLViewport(originX: halfW, originY: 0, width: halfW, height: h, znear: 0, zfar: 1), rightView),
        ]

        // POC 4J-3b — overlay fade weights, computed once per frame. Move Mode
        // keeps a persistent border; otherwise selection flashes then fades.
        let now = CACurrentMediaTime()
        if lastDrawTime > 0 {
            let dt = now - lastDrawTime
            if dt > 0 {
                let inst = 1.0 / dt
                measuredFPS = measuredFPS == 0 ? inst : measuredFPS * 0.9 + inst * 0.1
            }
        }
        lastDrawTime = now
        let selectionAlpha: Float = moveModeActive ? 1.0
            : overlayAlpha(shownAt: selectionShownAt, hold: selectionHold,
                           fade: selectionFade, now: now)
        let identifyAlpha = overlayAlpha(shownAt: identifyShownAt, hold: identifyHold,
                                         fade: identifyFade, now: now)
        let tutorialAlpha = overlayAlpha(shownAt: tutorialShownAt, hold: tutorialHold,
                                         fade: tutorialFade, now: now)
        let toastAlpha = overlayAlpha(shownAt: toastShownAt, hold: toastHold,
                                      fade: toastFade, now: now)

        for eye in eyes {
            encoder.setViewport(eye.viewport)
            let vp = projection * eye.view
            for m in monitors {
                let widthM = baseMonitorHeight * m.aspect * m.scale
                let heightM = baseMonitorHeight * m.scale
                // POC 4J-3c: in yaw-only mode, additionally pitch each panel to face
                // the eye vertically by its height (level = flat, higher/lower tilt
                // toward you). Full-billboard already faces the eye on all axes.
                let pitch = billboardMode == .yawOnly ? facePitch(for: m.worldPosition) : 0
                // POC 4J-3d (Feature A): compose the cosmetic roll LAST — after the
                // billboard facing + face-pitch — so it tilts about the panel's own
                // face axis wherever it hangs, in both billboard modes. Applied
                // before the (non-uniform) scale so the panel is sized correctly
                // then tilted, not sheared.
                let roll = m.rollDegrees * (.pi / 180.0)
                let base = translationMatrix(m.worldPosition) * billboardRotation
                    * rotationXMatrix(pitch) * rotationZMatrix(roll)

                if m.index == selectedIndex && selectionAlpha > 0 {
                    // Highlight frame: a slightly larger quad behind the content,
                    // tinted with the highlight colour. Move Mode = persistent,
                    // orange, slim (4J-3b Task 0.2); selection = green, fading
                    // (Task 0.1). Alpha in the tint drives the fade.
                    let margin = moveModeActive ? borderMargin * 1.1 : borderMargin
                    let rgb = moveModeActive ? moveHighlightColor : highlightColor
                    let color = SIMD4<Float>(rgb.x, rgb.y, rgb.z, selectionAlpha)
                    let borderModel = base * scaleMatrix(widthM + 2 * margin,
                                                         heightM + 2 * margin, 1)
                    drawQuad(encoder: encoder, mvp: vp * borderModel,
                             texture: whiteTexture, tint: color)
                }

                let contentModel = base * scaleMatrix(widthM, heightM, 1)
                let fragmentTexture = m.capture?.latestTexture() ?? texture
                drawQuad(encoder: encoder, mvp: vp * contentModel,
                         texture: fragmentTexture, tint: SIMD4<Float>(1, 1, 1, 1))
            }

            // Identify overlay (Task 0.3) — a big numeral centred on each monitor,
            // selected one in the highlight colour, all fading together.
            if identifyAlpha > 0 {
                for m in monitors {
                    guard let numTex = textFactory.texture(for: "\(m.index)") else { continue }
                    let heightM = baseMonitorHeight * m.scale * 0.55
                    let widthM = heightM * Float(numTex.width) / Float(numTex.height)
                    let model = translationMatrix(m.worldPosition) * billboardRotation
                        * scaleMatrix(widthM, heightM, 1)
                    let rgb = (m.index == selectedIndex) ? highlightColor : SIMD4<Float>(1, 1, 1, 1)
                    drawQuad(encoder: encoder, mvp: vp * model, texture: numTex,
                             tint: SIMD4<Float>(rgb.x, rgb.y, rgb.z, identifyAlpha))
                }
            }

            // Tutorial caption (Task 3) — stacked lines, front-and-centre,
            // billboarded, fading after the hold.
            if tutorialAlpha > 0 {
                let lineH: Float = 0.085
                let gap: Float = 0.04
                let maxW: Float = 1.0
                let count = tutorialLines.count
                let totalH = Float(count) * lineH + Float(count - 1) * gap
                for (i, line) in tutorialLines.enumerated() {
                    guard let t = textFactory.texture(for: line, fontSize: 96) else { continue }
                    let ratio = Float(t.width) / Float(t.height)
                    var lh = lineH
                    var lw = lineH * ratio
                    if lw > maxW { lw = maxW; lh = maxW / ratio }
                    let y = totalH / 2 - lineH / 2 - Float(i) * (lineH + gap)
                    let pos = SIMD3<Float>(0, y - 0.25, -1.4)
                    let model = translationMatrix(pos) * billboardRotation
                        * scaleMatrix(lw, lh, 1)
                    drawQuad(encoder: encoder, mvp: vp * model, texture: t,
                             tint: SIMD4<Float>(1, 1, 1, tutorialAlpha))
                }
            }

            // Toast (Task 4J-3c) — one caption line below centre, billboarded,
            // fading after the hold.
            if toastAlpha > 0, let t = textFactory.texture(for: toastText, fontSize: 96) {
                let ratio = Float(t.width) / Float(t.height)
                var lh: Float = 0.09
                var lw = lh * ratio
                let maxW: Float = 1.3
                if lw > maxW { lw = maxW; lh = maxW / ratio }
                let pos = SIMD3<Float>(0, -0.42, -1.4)
                let model = translationMatrix(pos) * billboardRotation
                    * scaleMatrix(lw, lh, 1)
                drawQuad(encoder: encoder, mvp: vp * model, texture: t,
                         tint: SIMD4<Float>(1, 1, 1, toastAlpha))
            }
        }

        encoder.endEncoding()

        if let drawable = view.currentDrawable {
            cmdBuf.present(drawable)
        }
        cmdBuf.commit()
    }

    /// Encode one quad. `mvp` and `tint` change per draw; buffers/sampler are
    /// set once by the caller.
    private func drawQuad(encoder: MTLRenderCommandEncoder, mvp: float4x4,
                          texture: MTLTexture, tint: SIMD4<Float>) {
        var m = mvp
        var t = tint
        encoder.setVertexBytes(&m, length: MemoryLayout<float4x4>.stride, index: 1)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentBytes(&t, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        print("Drawable size: \(Int(size.width))x\(Int(size.height))")
    }
}
