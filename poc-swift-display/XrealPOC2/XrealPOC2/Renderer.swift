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
    /// POC 4J-3e — curvature amount in 0…1 (0 = flat, the default). Bends the
    /// panel into a concave cylinder toward the eye along its LONG axis
    /// (landscape → horizontal, portrait → vertical). See draw() + the shader.
    var curvature: Float
    /// BETA 5.2a — monotonic "last selected" stamp for overlap ordering. With no
    /// depth buffer, draw order IS the layering: farther monitors draw first, and
    /// among monitors at the SAME depth the most-recently-selected (highest tick)
    /// draws last so it sits on top. Bumped by `selectMonitor`.
    var lastSelectedTick: Int = 0
    /// The SCK capture feeding this monitor's texture. nil until the stream is
    /// wired (or after teardown); the renderer falls back to the test image.
    var capture: ScreenCapture?

    init(index: Int, worldPosition: SIMD3<Float>, scale: Float, aspect: Float,
         rollDegrees: Float = 0, curvature: Float = 0) {
        self.index = index
        self.worldPosition = worldPosition
        self.scale = scale
        self.aspect = aspect
        self.rollDegrees = rollDegrees
        self.curvature = curvature
    }
}

class Renderer: NSObject, MTKViewDelegate {

    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let pipelineState: MTLRenderPipelineState
    let positionBuffer: MTLBuffer
    let uvBuffer: MTLBuffer
    /// POC 4J-3e — vertex count of the tessellated unit grid (see init). Drives
    /// every drawPrimitives call; the grid replaces the old 6-vertex flat quad so
    /// the vertex shader can bend it into a curve.
    let quadVertexCount: Int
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
    /// BETA 5.2a — increments on every selection; stamped onto the selected monitor
    /// so overlap ties (equal depth) resolve to "most recently selected on top".
    private var selectionTick: Int = 0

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
    // BETA 5.2a — per-monitor DISTANCE (depth). The depth IS worldPosition.z (kept
    // negative = in front); this exposes it as a real control. `referenceDepth` is
    // the design "comfortable" wall depth (matches AppDelegate.wallDepth = −2 m) —
    // the 1.0× reference the UI/toasts express distance against. Range is 0.5×…3×
    // that (1.0–6.0 m); 1.0 m is a comfort near-limit (fixed-focus optics strain
    // closer than ~2 m — POC 2/3), still well clear of the minQuadZ backstop.
    let referenceDepthMeters: Float = 2.0
    private let minDepthMeters: Float = 1.0
    private let maxDepthMeters: Float = 6.0
    /// BETA 5.2a — when true (the default), a distance change DOLLIES the monitor
    /// along its eye-ray: world x/y AND size scale with depth so angular size AND
    /// position are preserved ("farther without shrinking"). When false, only z
    /// moves (raw depth — the monitor shrinks/grows). Global, like billboardMode;
    /// persisted in the arrangement (schema v6). The pure-depth hotkey modifier
    /// (⇧) flips this per-press. Wear-test verdict (2026-07-16): keep-apparent
    /// reads BACKWARDS in stereo (constant angular size + changing depth cue ⇒
    /// closer looks smaller — size-distance/Emmert). Natural pure depth (closer =
    /// bigger, farther = smaller) is the DEFAULT; keep-apparent is the opt-in.
    var distanceKeepsApparentSize: Bool = false
    /// POC 4J-3d — clamp for the cosmetic fine roll (Feature A). Beyond this a
    /// tilt stops reading as an intentional adjustment; the 90° case is the
    /// separate display-level portrait orientation (Feature B), not roll.
    private let maxRollDegrees: Float = 45.0
    /// POC 4J-3e — maps curvature (0…1) to the panel's edge bulge as a fraction of
    /// its curved-axis length: at curvature 1 the edges pull ~`curveGain/4` × the
    /// axis length toward the eye (the shader's parabola peaks at 0.25 in unit z).
    private let curveGain: Float = 0.5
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

    // FIX-2 follow-up (2026-07-25, user request) — a HEAD-LOCKED notice shown
    // dead-centre in the lenses. Anchored to the head (like the "Adjusting…"
    // overlay) so it sits at the centre of the FoV wherever the user looks — NOT
    // billboarded below the wall like the toast above (which the user reported
    // lands outside the glasses' view). Used for the distance readout "N:X.Xm" on a
    // distance change AND the ⌘⌥R recenter status ("…hold still…" / "Recentered"),
    // both moved here from showToast. Brief hold, then fades. Set by showCenterNotice().
    private var centerNoticeShownAt: CFTimeInterval = 0
    private var centerNoticeText: String = ""
    private let centerNoticeHold: Double = 1.8
    private let centerNoticeFade: Double = 0.7

    // POC 4J-3e follow-up — a full-FoV, head-locked black cover + "Adjusting
    // resolution…" caption shown while a monitor's virtual display is rebuilt for a
    // resolution change. Resizing a live virtual on 26.5 unavoidably churns the
    // topology (brief mirror-hijack / placeholder), so instead of showing that
    // mess we mask it behind a deliberate wait screen (user request 2026-07-09).
    // Timed: a generous hold that outlasts the ~5 s surgical rebuild, then fades.
    private var adjustingShownAt: CFTimeInterval = 0
    private let adjustingHold: Double = 5.5
    private let adjustingFade: Double = 0.8

    /// Renders the identify numerals + tutorial caption to textures (cached).
    private var textFactory: TextTextureFactory!

    // POC 4J-3a — Move Mode. While active, the selected monitor's border
    // switches to a distinct color and thickens so it's unmistakable that the
    // monitor is being manipulated (the 4J-2 selection frame, intensified for
    // the mode). Purely visual; the mode's input routing lives in
    // EventTapController + AppDelegate.
    var moveModeActive = false
    private let moveHighlightColor = SIMD4<Float>(1.0, 0.55, 0.10, 1.0) // vivid orange frame

    // MARK: - Beta 5.2y — gaze zoom ("magnifier")
    //
    // A user-driven, drift-free zoom (the safe alternative to the abandoned
    // lean parallax): you point your head at a monitor, engage an analog
    // control (trackpad pinch, or the ⌘⌥Z key-hold fallback), and that monitor
    // eases CLOSER. Uses ONLY the orientation quaternion (drift-free) to pick
    // the target + the user's own input for the amount, so it cannot swim,
    // glide, or drift — the failure modes that killed lean parallax. The zoom
    // is a TRANSIENT render-time dolly of the target monitor's position about
    // the eye (worldPosition·k, which keeps whatever you look at centred as it
    // grows); worldPosition itself is never mutated, so nothing is saved and
    // release restores the layout exactly.
    //
    // Three selectable "feels" (Settings picker → `zoomMode`):
    //  • analog      — hold → grows at a constant speed; RELEASE FREEZES it
    //                  wherever you stopped (stop at any level you like) and it
    //                  stays there; ⌘⌥X springs it back to normal.
    //  • fixedHold   — engage → eases to ONE fixed level and holds while held;
    //                  release → springs back. Like holding a loupe up.
    //  • fixedToggle — a press snaps to the fixed level and stays hands-free;
    //                  press again (or reset) → back.
    enum GazeZoomMode: String, CaseIterable, Identifiable {
        case analog, fixedHold, fixedToggle
        var id: String { rawValue }
        /// Human label for the Settings picker.
        var displayName: String {
            switch self {
            case .analog:      return "Analog — grow & hold anywhere"
            case .fixedHold:   return "Fixed — hold to view"
            case .fixedToggle: return "Fixed — press to toggle"
            }
        }
    }
    /// Set by AppDelegate from the persisted `gazeZoomMode` preference.
    var zoomMode: GazeZoomMode = .analog

    private var zoomProgress: Float = 0        // 0 = neutral … 1 = max
    private var zoomTargetIndex: Int?          // monitor captured at engage
    private var zoomResetting = false          // springing back to normal (⌘⌥X / pinch-close)
    private var zoomToggleActive = false       // fixedToggle: latched on by a press
    private var zoomKeyDown = false            // ⌘⌥Z key-hold path
    private var zoomPinchActiveUntil: CFTimeInterval = 0  // pinch path (recent activity)
    private var zoomWasEngaged = false
    private var zoomLastTime: CFTimeInterval?
    /// Regular grow speed (progress/sec): full zoom in ~1.7 s.
    private let zoomRampPerSec: Float = 0.6
    /// Spring-back speed on release (faster than grow, still smooth).
    private let zoomSpringPerSec: Float = 1.4
    /// Closest the target dollies at full zoom: 0.45 = 45% of its distance
    /// (≈2.2× larger). Text stays crisp — it's a nearer virtual screen, not a
    /// magnified bitmap.
    private let zoomMinDepthFactor: Float = 0.45
    /// A pinch is "active" if a zoom-in gesture arrived within this window.
    private let zoomPinchHold: CFTimeInterval = 0.18
    /// Progress the fixed modes ease to and hold (1.0 = same closeness as
    /// analog-max, so the three feels reach the same magnification).
    private let zoomFixedLevel: Float = 1.0

    // FIX-2 (2026-07-25) — occlusion draw-order.
    /// Two monitors within this many metres of depth count as "equal distance":
    /// the raw `!=` float compare almost never ties, so the `lastSelectedTick`
    /// tie-break never fired. Real distinct depths differ by ≥ one 0.15 m step,
    /// so 1 mm cleanly separates float-noise ties from genuine ordering.
    private let depthEqualEpsilon: Float = 1e-3
    /// Last logged draw-order signature — the regression-guard log only emits
    /// when the resolved order (or a depth in it) actually changes.
    private var lastLoggedDrawSig = ""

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
    // fix-facedown-reference DIAGNOSTIC — IMU-based wear (take-off) heuristic.
    // The driver exposes no proximity sensor, so we infer "taken off / set down"
    // from the AHRS: sustained stillness (gyro≈0) while non-upright = likely off;
    // return to upright or motion = likely back on. Heuristic only — pair it with
    // the display connect/disconnect lines (topology/reconfig) for ground truth.
    private var wearLikelyOff = false
    private var wearStillSince: CFTimeInterval?
    private var pendingRecenter: Bool = false
    // POC 4J-3g — on a recenter press, snap the wall to the new point of view on the
    // NEXT frame (instant feedback / a virtual reference), then let `pendingRecenter`
    // refine to a stable reference while the anchor border holds. Also set on the
    // initial calibration so the main monitor lands dead-ahead, not at its last
    // saved off-to-the-side position.
    private var immediateRecenter: Bool = false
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

        // POC 4J-3e — a tessellated unit grid in local space (−0.5…0.5), centered
        // at origin, replacing the old single 6-vertex quad. Subdividing both axes
        // lets the vertex shader bend the panel into a curve (POC 4J-3e); a flat
        // monitor (curvature 0) renders it as the same plane as before. Per-monitor
        // world size + placement + curve depth are applied via the model matrix in
        // draw(). UV convention matches the old quad: u = x+0.5, v = 0.5−y (image
        // origin top-left, local +y up).
        let seg = 24
        var positions: [SIMD4<Float>] = []
        var uvs: [SIMD2<Float>] = []
        positions.reserveCapacity(seg * seg * 6)
        uvs.reserveCapacity(seg * seg * 6)
        for iy in 0..<seg {
            for ix in 0..<seg {
                let x0 = Float(ix) / Float(seg) - 0.5
                let x1 = Float(ix + 1) / Float(seg) - 0.5
                let y0 = Float(iy) / Float(seg) - 0.5
                let y1 = Float(iy + 1) / Float(seg) - 0.5
                let u0 = x0 + 0.5, u1 = x1 + 0.5
                let v0 = 0.5 - y0, v1 = 0.5 - y1
                positions.append(SIMD4(x0, y0, 0, 1)); uvs.append(SIMD2(u0, v0))
                positions.append(SIMD4(x1, y0, 0, 1)); uvs.append(SIMD2(u1, v0))
                positions.append(SIMD4(x1, y1, 0, 1)); uvs.append(SIMD2(u1, v1))
                positions.append(SIMD4(x0, y0, 0, 1)); uvs.append(SIMD2(u0, v0))
                positions.append(SIMD4(x1, y1, 0, 1)); uvs.append(SIMD2(u1, v1))
                positions.append(SIMD4(x0, y1, 0, 1)); uvs.append(SIMD2(u0, v1))
            }
        }
        self.quadVertexCount = positions.count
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
    func setMonitors(_ specs: [(index: Int, aspect: Float, position: SIMD3<Float>, scale: Float, roll: Float, curvature: Float)]) {
        monitors = specs.map {
            VirtualMonitor(index: $0.index, worldPosition: $0.position, scale: $0.scale,
                           aspect: $0.aspect, rollDegrees: $0.roll, curvature: $0.curvature)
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
                    rollDegrees: Float = 0, curvature: Float = 0) {
        guard !monitors.contains(where: { $0.index == index }) else { return }
        monitors.append(VirtualMonitor(index: index, worldPosition: position,
                                       scale: scale, aspect: aspect,
                                       rollDegrees: rollDegrees, curvature: curvature))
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
        // BETA 5.2a — bump this monitor to the top of the same-depth overlap order.
        selectionTick += 1
        monitors.first { $0.index == index }?.lastSelectedTick = selectionTick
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

    /// FIX-2 follow-up — flash a HEAD-LOCKED notice dead-centre in the lenses (vs
    /// showToast, which billboards below the wall, out of the FoV). Used for the
    /// distance readout and the ⌘⌥R recenter status. Purely visual.
    func showCenterNotice(_ text: String) {
        centerNoticeText = text
        centerNoticeShownAt = CACurrentMediaTime()
        print("Notice: \(text)")
    }

    // MARK: - Beta 5.2y — gaze zoom input + update

    /// Trackpad-pinch input. `magnification` > 0 = pinch OPEN (zoom in) — keeps
    /// the zoom engaged; < 0 = pinch CLOSE — releases + un-latches.
    func zoomPinch(magnification: Double) {
        if magnification > 0 {
            zoomPinchActiveUntil = CACurrentMediaTime() + zoomPinchHold
            Log.info(.tracking, tag: "zoom", String(format: "pinch open %.3f", magnification))
        } else if magnification < 0 {
            zoomResetting = true
            zoomToggleActive = false
            zoomPinchActiveUntil = 0
            zoomKeyDown = false
            Log.info(.tracking, tag: "zoom", String(format: "pinch close %.3f — release", magnification))
        }
    }

    /// ⌘⌥Z key-hold input (guaranteed to work even if global pinch capture
    /// doesn't): held = engage (grow), released = spring back.
    ///
    /// macOS delivers auto-repeat keyDowns while the key is held, so act ONLY on
    /// the rising edge (up→down). Clearing the latch on every repeat would
    /// un-latch then re-latch each frame — re-firing the "Zoom locked" toast
    /// forever and spamming the log.
    func zoomKeyHold(_ down: Bool) {
        let rising = down && !zoomKeyDown
        if rising { Log.info(.tracking, tag: "zoom", "key-hold engage") }
        if !down && zoomKeyDown { Log.info(.tracking, tag: "zoom", "key-hold release") }
        zoomKeyDown = down
        if rising { zoomResetting = false }   // a fresh press cancels a reset-in-progress → keep growing
    }

    /// Reset (⌘⌥X) — spring the target back to its real size.
    func resetZoom() {
        zoomResetting = true
        zoomToggleActive = false
        zoomKeyDown = false
        zoomPinchActiveUntil = 0
        showToast("Zoom released")
        Log.info(.tracking, tag: "zoom", "reset")
    }

    /// Which monitor is the head pointing at right now? (drift-free: uses only
    /// the render rotation.) Returns the monitor whose centre direction is
    /// closest to head-forward, if within a generous cone.
    private func gazeTargetIndex(headRotation: float4x4) -> Int? {
        // Camera forward in world = headRotation · (0,0,-1).
        let f4 = headRotation * SIMD4<Float>(0, 0, -1, 0)
        let fwd = simd_normalize(SIMD3<Float>(f4.x, f4.y, f4.z))
        var best: Int?
        var bestDot: Float = 0.5   // ~60° cone; ignore monitors off to the side
        for m in monitors {
            let c = m.worldPosition
            let len = simd_length(c)
            guard len > 1e-4 else { continue }
            let d = simd_dot(fwd, c / len)
            if d > bestDot { bestDot = d; best = m.index }
        }
        return best
    }

    /// Per-frame zoom state machine: resolve engagement, ramp/spring the
    /// progress at a constant rate, capture the gaze target on a fresh engage.
    /// The shared ramp-up/spring-down machine differs by mode only in (a) what
    /// counts as "active" and (b) the cap it ramps toward.
    private func updateZoom(now: CFTimeInterval, headRotation: float4x4) {
        let dt = Float(min(max(now - (zoomLastTime ?? now), 0), 0.05))
        zoomLastTime = now

        // Level engagement: is the control held/active right now?
        let engaged = zoomKeyDown || now < zoomPinchActiveUntil
        let rising = engaged && !zoomWasEngaged

        // Rising edge with no zoom in progress → capture what we're looking at.
        if rising && zoomProgress <= 0.001 {
            zoomTargetIndex = gazeTargetIndex(headRotation: headRotation)
            Log.info(.tracking, tag: "zoom", "engage — target monitor \(zoomTargetIndex.map(String.init) ?? "none")")
        }

        // fixedToggle: a rising edge flips the hands-free latch.
        if zoomMode == .fixedToggle && rising {
            zoomToggleActive.toggle()
            Log.info(.tracking, tag: "zoom", "toggle → \(zoomToggleActive ? "on" : "off")")
        }
        zoomWasEngaged = engaged

        // Does the current mode want the zoom growing/held this frame?
        let active: Bool
        switch zoomMode {
        case .analog, .fixedHold: active = engaged
        case .fixedToggle:        active = zoomToggleActive
        }
        // The cap the progress ramps toward while active.
        let cap: Float = (zoomMode == .analog) ? 1.0 : zoomFixedLevel

        if zoomResetting {
            // ⌘⌥X (or pinch-close) requested a full spring back to normal.
            zoomProgress -= zoomSpringPerSec * dt
            if zoomProgress <= 0 {
                zoomProgress = 0
                zoomResetting = false
                zoomTargetIndex = nil
            }
        } else if active && zoomTargetIndex != nil {
            // Grow toward the cap at the steady rate.
            zoomProgress = min(cap, zoomProgress + zoomRampPerSec * dt)
        } else if zoomMode == .analog {
            // Analog: releasing FREEZES the zoom wherever you stopped — it holds
            // there until ⌘⌥X. (The "stop at any point" behaviour.)
        } else {
            // Fixed modes: releasing springs back to normal on its own.
            zoomProgress -= zoomSpringPerSec * dt
            if zoomProgress <= 0 {
                zoomProgress = 0
                zoomTargetIndex = nil
            }
        }
    }

    /// The transient depth multiplier for a monitor this frame (1 = unchanged).
    /// Only the gaze target is affected; worldPosition is never mutated.
    private func zoomDepthFactor(for index: Int) -> Float {
        guard zoomProgress > 0.001, index == zoomTargetIndex else { return 1 }
        return 1 - zoomProgress * (1 - zoomMinDepthFactor)
    }

    /// POC 4J-3e follow-up — show the full-view "Adjusting resolution…" wait cover
    /// (masks the topology churn of a live resolution rebuild). Auto-fades after
    /// the hold. Call `hideAdjustingResolution()` to end it early once the monitor
    /// is back.
    func showAdjustingResolution() {
        adjustingShownAt = CACurrentMediaTime()
        print("Adjusting-resolution wait cover shown")
    }

    /// End the wait cover early (e.g. once the rebuilt monitor's capture is live).
    func hideAdjustingResolution() {
        // Leave a short tail so it fades out rather than snapping.
        let now = CACurrentMediaTime()
        let visibleFor = now - adjustingShownAt
        if adjustingShownAt > 0, visibleFor < adjustingHold {
            adjustingShownAt = now - adjustingHold   // jump to the start of the fade
        }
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

    /// POC 4J-3e — set a monitor's ABSOLUTE curvature (Settings slider), clamped to
    /// 0…1 (0 = flat). Persists.
    func setMonitorCurvature(index: Int, _ curvature: Float) {
        guard let m = monitors.first(where: { $0.index == index }) else { return }
        m.curvature = max(0, min(1, curvature))
        print(String(format: "Monitor %d curvature set: %.2f", index, m.curvature))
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

    // MARK: - BETA 5.2a per-monitor distance (depth)

    /// A monitor's current distance from the eye, in positive metres (= −z).
    private func depthMeters(_ m: VirtualMonitor) -> Float { -m.worldPosition.z }

    /// FIX-2 (2026-07-25) — occlusion draw order as a PURE, unit-testable function
    /// (see `XrealPOC2Tests/OcclusionOrderTests`). The renderer has no depth buffer,
    /// so paint order IS occlusion: return `items` sorted FAR→NEAR so the last
    /// element paints on top. `effectiveZ` MUST be the depth actually drawn — i.e.
    /// `worldPosition.z · zoomDepthFactor` — not the stored z, so a held gaze zoom
    /// (Beta 5.2y) can't make the sort key disagree with the rendered depth. Depths
    /// within `epsilon` are "equal distance" and break by `tick` (the higher
    /// `lastSelectedTick` sorts last → most-recently-selected on top); a raw `!=`
    /// float compare almost never ties, so that tie-break used never to fire.
    static func occlusionSorted<T>(_ items: [T], epsilon: Float,
                                   effectiveZ: (T) -> Float,
                                   tick: (T) -> Int) -> [T] {
        items.sorted { a, b in
            let za = effectiveZ(a), zb = effectiveZ(b)
            if abs(za - zb) > epsilon { return za < zb }
            return tick(a) < tick(b)
        }
    }

    /// Move `m` to an absolute distance (positive metres), clamped to the comfort
    /// range. The whole position is DOLLIED along the eye-ray (world x/y AND z scale
    /// by the depth ratio) so the monitor's centre keeps its DIRECTION in the view —
    /// it stays where you see it and doesn't slide sideways, exactly like a centred
    /// (x=y=0) monitor. For an off-centre monitor this is the only way to change depth
    /// without a lateral slide (holding world x/y fixed instead makes it drift across
    /// the view — wear-test 2026-07-16). `keepApparentSize` ALSO scales world size, so
    /// the angular size is constant; otherwise size is left, so nearer = larger.
    /// facePitch, curvature radius, and the border all read worldPosition/scale, so
    /// both modes compose for free. Returns the applied distance (post-clamp).
    @discardableResult
    private func applyDepth(_ m: VirtualMonitor, meters: Float, keepApparentSize: Bool) -> Float {
        let target = max(minDepthMeters, min(maxDepthMeters, meters))
        let old = depthMeters(m)
        guard old > 1e-4 else { m.worldPosition.z = -target; return target }
        let k = target / old
        m.worldPosition.x *= k
        m.worldPosition.y *= k
        m.worldPosition.z = -target        // = old·k → x/y/z all scale by k: pure dolly
        if keepApparentSize {
            m.scale = max(minQuadScale, min(maxQuadScale, m.scale * k))
        }
        return target
    }

    /// Format + flash the distance readout, and log. Central so every distance path
    /// (hotkey, Settings, reset) reports identically. `pure` marks a shrink change.
    /// The AR feedback is the head-locked "N:X.Xm" readout centred in the lenses
    /// (user request 2026-07-25) — showing the absolute distance in metres rather
    /// than the old ×-factor toast.
    private func announceDepth(index: Int, meters: Float, pure: Bool) {
        let factor = meters / referenceDepthMeters
        showCenterNotice(String(format: "%d:%.1fm", index, meters))
        print(String(format: "Monitor %d distance: %.2f m (%.2f×)%@",
                     index, meters, factor, pure ? " [pure depth]" : ""))
    }

    /// Nudge the SELECTED monitor's distance by ±`stepMeters` (+ = farther). Discrete
    /// (hotkey / Move-Mode +/−); toasts. `keepApparentSize` already resolved by the
    /// caller (global default XOR the pure-depth modifier).
    func changeSelectedDepth(byMeters stepMeters: Float, keepApparentSize: Bool) {
        guard let m = selectedMonitor else { return }
        let applied = applyDepth(m, meters: depthMeters(m) + stepMeters, keepApparentSize: keepApparentSize)
        announceDepth(index: m.index, meters: applied, pure: !keepApparentSize)
        onArrangementChanged?()
    }

    /// Continuous (Move-Mode Shift+scroll) distance change of the selected monitor.
    /// Silent counterpart of `changeSelectedDepth` — the receding panel is its own
    /// feedback, and the debounced save collapses the burst (cf. `scaleSelected`).
    func changeSelectedDepthContinuous(byMeters stepMeters: Float, keepApparentSize: Bool) {
        guard let m = selectedMonitor else { return }
        _ = applyDepth(m, meters: depthMeters(m) + stepMeters, keepApparentSize: keepApparentSize)
        onArrangementChanged?()
    }

    /// Settings — set a monitor's ABSOLUTE distance (metres). Toasts + persists.
    func setMonitorDepth(index: Int, meters: Float, keepApparentSize: Bool) {
        guard let m = monitors.first(where: { $0.index == index }) else { return }
        let applied = applyDepth(m, meters: meters, keepApparentSize: keepApparentSize)
        announceDepth(index: index, meters: applied, pure: !keepApparentSize)
        onArrangementChanged?()
    }

    /// Settings reset-to-default — return a monitor to the reference (1.0×) depth.
    func resetMonitorDepth(index: Int, keepApparentSize: Bool) {
        setMonitorDepth(index: index, meters: referenceDepthMeters, keepApparentSize: keepApparentSize)
    }

    /// Global apparent-size-mode toggle (Settings). Persists via the arrangement.
    func setDistanceKeepsApparentSize(_ on: Bool) {
        distanceKeepsApparentSize = on
        print("Distance mode: \(on ? "keep apparent size (dolly)" : "raw depth (shrink)")")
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

    /// POC 4J-3g — rigid-group shift so the SELECTED (main) monitor's CENTRE lands on
    /// the current line of sight, i.e. dead-centre of the field of view at the moment
    /// of capture. Using the SAME roll-free rotation the view uses, the monitor's
    /// centre projects to exactly screen-centre (view-space (0,0)). Relative layout +
    /// depth preserved, so the whole wall moves as one. Shared by the initial
    /// calibration, the immediate recenter snap, and the refined recenter capture.
    private func centerSelectedMonitorInFOV(_ predicted: simd_quatf) {
        guard let sel = selectedMonitor else { return }
        let ned2m = simd_quatf(ix: 0.5, iy: 0.5, iz: -0.5, r: 0.5)
        let headMetal = ned2m * predicted * ned2m.inverse
        // Match the view's frame (heading removed, roll removed) so the centre lands
        // precisely at FOV centre regardless of yaw.
        let renderRot = Self.rollFree(headMetal * Self.yawOnly(headMetal).inverse)
        let gaze = renderRot.act(SIMD3<Float>(0, 0, -1))
        guard abs(gaze.z) > 0.2 else { return }        // skip near straight up/down
        let t = sel.worldPosition.z / gaze.z           // both negative → t > 0
        let shiftX = t * gaze.x - sel.worldPosition.x
        let shiftY = t * gaze.y - sel.worldPosition.y
        guard abs(shiftX) > 1e-5 || abs(shiftY) > 1e-5 else { return }
        for m in monitors {
            m.worldPosition.x += shiftX
            m.worldPosition.y += shiftY
        }
        onArrangementChanged?()
    }

    /// Current world placement of every monitor, for serialization.
    func arrangementSnapshot() -> [(index: Int, position: SIMD3<Float>, scale: Float, roll: Float, curvature: Float)] {
        monitors.map { ($0.index, $0.worldPosition, $0.scale, $0.rollDegrees, $0.curvature) }
    }

    func recenter() {
        // GLOBAL head recenter: re-anchor the whole wall to the current head pose.
        // Prefers a still moment (strict gate) but ALWAYS resolves within
        // recenterTimeout so it never silently does nothing. Not part of the saved
        // arrangement.
        pendingRecenter = true
        immediateRecenter = true   // 4J-3g: snap to the new POV next frame, then refine
        stabilityBuffer.removeAll()
        calibrationStartTime = CFAbsoluteTimeGetCurrent()
        recenterRequestedAt = CACurrentMediaTime()
        selectionShownAt = CACurrentMediaTime()   // flash the anchor monitor now
        showCenterNotice("Recentering Monitor \(selectedIndex)\nhold still…")
        Log.info(.tracking, tag: "recenter", "requested — anchor = monitor \(selectedIndex), " +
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

    /// POC 4J-3g — a ROLL-FREE (gravity-level) version of `q`: same forward
    /// direction (so yaw + pitch are preserved), but the "up" is re-derived from
    /// world-up so the horizon is never tilted about the line of sight. Removing
    /// only the reference's Euler-yaw (`yawOnly`) left a residual ROLL in the render
    /// frame whenever the head was turned sideways AND slightly pitched (the yaw/
    /// pitch coupling of Euler extraction) — so recenter after a left/right turn
    /// tilted the whole wall like a diamond. Reconstructing the orientation from
    /// (forward, world-up) drops that roll entirely, making the wall gravity-level
    /// regardless of heading. Falls back to `q` near straight-up/down (where the
    /// forward is ~parallel to world-up and a level basis is undefined).
    private static func rollFree(_ q: simd_quatf) -> simd_quatf {
        let forward = q.act(SIMD3<Float>(0, 0, -1))
        let worldUp = SIMD3<Float>(0, 1, 0)
        let r = simd_cross(forward, worldUp)
        let rlen = simd_length(r)
        guard rlen > 1e-4 else { return q }
        let right = r / rlen
        let up = simd_cross(right, forward)          // unit: right ⟂ forward
        // Columns map local +X→right, +Y→up, +Z→−forward, so local −Z→forward:
        // same look direction, zero roll. right × up = −forward ⇒ proper rotation.
        return simd_quatf(simd_float3x3(columns: (right, up, -forward)))
    }

    /// The NED(IMU)→Metal basis change. Single source of truth (was an inline
    /// literal in the render loop; also used by the reference-uprightness gate).
    static let nedToMetalQuat = simd_quatf(ix: 0.5, iy: 0.5, iz: -0.5, r: 0.5)

    /// fix-facedown-reference — true when the head's forward axis sits within
    /// ~asin(maxVerticalSin) of vertical (pointing near-straight up or down),
    /// i.e. too close to the `yawOnly()` heading singularity to safely latch the
    /// INITIAL reference. Glasses resting face-down (or face-up) on a table sit
    /// exactly here (forward ≈ 90° off horizontal, |forward.y| ≈ 1); that latched
    /// a garbage heading and bled pitch into the wall (monitors followed when you
    /// looked up/down). Worn use never approaches it — worst measured look-down
    /// was 57° (|forward.y| = 0.84) vs face-down's 0.9998. INITIAL capture only;
    /// user recenters are exempt (they happen while worn and must always resolve).
    static func forwardTooVerticalForReference(_ nedQuat: simd_quatf,
                                               maxVerticalSin: Float = 0.94) -> Bool {
        let headMetal = nedToMetalQuat * nedQuat * nedToMetalQuat.inverse
        let forwardY = headMetal.act(SIMD3<Float>(0, 0, -1)).y
        return abs(forwardY) > maxVerticalSin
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
            Log.debug(.tracking, tag: "draw", "frame=\(frameCount) monitors=\(monitors.count) sel=\(selectedIndex) imu=\(imu != nil ? "set" : "nil") ref=\(referenceQuaternion != nil ? "captured" : "nil")")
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

            // fix-facedown-reference DIAGNOSTIC (temporary, no behaviour change) —
            // throttled ~2 Hz window on the AHRS output so we can watch gravity/
            // pitch converge across face-down launches. The pitch-follow bug is
            // pseudo-random and independent of the captured reference quaternion,
            // so the suspect is the IMU AHRS gravity estimate being mis-seeded when
            // the glasses init while still & non-upright, then re-converging over
            // seconds once worn. Smoking gun to look for: while the head is HELD
            // STILL (gyro≈0), pitch / upTilt should NOT drift — if they do, gravity
            // is re-converging. Also: when worn, physical head pitch must move
            // `pitch` 1:1; if `pitch` barely changes as you look up/down, the AHRS
            // pitch axis is dead/mis-calibrated this session (= the bug).
            if frameCount % 30 == 0 {
                let nedToMetal = simd_quatf(ix: 0.5, iy: 0.5, iz: -0.5, r: 0.5)
                let hm = nedToMetal * predicted * nedToMetal.inverse
                let fwd = hm.act(SIMD3<Float>(0, 0, -1))
                let up  = hm.act(SIMD3<Float>(0, 1, 0))
                let pitch = asin(max(-1, min(1, fwd.y))) * 180 / .pi   // + up / − down
                let yaw   = atan2(fwd.x, -fwd.z) * 180 / .pi           // heading
                let upTilt = acos(max(-1, min(1, up.y))) * 180 / .pi   // device-up vs world-up
                let gyro = simd_length(imu?.latestAngularVelocity() ?? .zero) * 180 / .pi
                let elapsed = CFAbsoluteTimeGetCurrent()
                    - (calibrationStartTime ?? CFAbsoluteTimeGetCurrent())
                Log.info(.tracking, tag: "ahrs", String(format:
                    "t=%.1fs pitch=%+.1f° yaw=%+.1f° upTilt=%.1f° gyro=%.1f°/s ref=%@",
                    elapsed, pitch, yaw, upTilt, gyro,
                    referenceQuaternion == nil ? "none" : "set"))

                // Wear (take-off) heuristic — see wearLikelyOff declaration. Taken
                // off/set down: non-upright AND still for ≥3 s. Back on: upright
                // again, or clear motion. Logged only on a state CHANGE so the file
                // stays greppable (`grep wear`). The user asked for this so a "it
                // broke right after I took them off" report has a timestamp to anchor to.
                let now = CACurrentMediaTime()
                let settledOff = (upTilt > 50.0) && (gyro < 2.0)
                if settledOff {
                    if wearStillSince == nil { wearStillSince = now }
                    if !wearLikelyOff, let since = wearStillSince, now - since > 3.0 {
                        wearLikelyOff = true
                        Log.info(.tracking, tag: "wear", String(format:
                            "likely TAKEN OFF / set down — upTilt=%.1f° gyro=%.1f°/s pitch=%+.1f° (heuristic)",
                            upTilt, gyro, pitch))
                    }
                } else {
                    wearStillSince = nil
                    if wearLikelyOff && (upTilt < 30.0 || gyro > 15.0) {
                        wearLikelyOff = false
                        Log.info(.tracking, tag: "wear", String(format:
                            "likely PUT ON / worn again — upTilt=%.1f° gyro=%.1f°/s pitch=%+.1f° (heuristic)",
                            upTilt, gyro, pitch))
                    }
                }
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

                // POC 4J-3g — instant snap: on a recenter press, re-anchor to the new
                // point of view on the NEXT frame and slide the wall to the current
                // gaze right away (a live virtual reference), THEN let the still-gate
                // below refine to a stable reference. Provisional, so it uses the
                // current (possibly still-moving) pose; the refine cleans it up.
                if immediateRecenter {
                    referenceQuaternion = predicted
                    centerSelectedMonitorInFOV(predicted)
                    immediateRecenter = false
                }

                let wantsCapture = (referenceQuaternion == nil) || pendingRecenter
                if wantsCapture {
                    var stillEnough = false
                    if stabilityBuffer.count == stabilityBufferCapacity {
                        let spread = maxPairwiseAxisAngle(stabilityBuffer)
                        if lastSampleFrame % (stabilitySampleStride * 20) < stabilitySampleStride {
                            Log.debug(.tracking, tag: "stability", String(format: "spread=%.2f° (need <%.2f°)",
                                            spread * 180.0 / .pi,
                                            stabilityAngleThreshold * 180.0 / .pi))
                        }
                        stillEnough = spread < stabilityAngleThreshold
                    }
                    // POC 4J-3c: a user recenter also captures on timeout so it can't
                    // silently do nothing when the head never fully settles.
                    let recenterTimedOut = pendingRecenter
                        && (CACurrentMediaTime() - recenterRequestedAt) > recenterTimeout
                    // fix-facedown-reference — never latch the INITIAL reference while
                    // the HMD isn't being worn upright. A device resting face-down/up on
                    // a table points its forward axis nearly straight along gravity — the
                    // yawOnly() heading singularity — so it latched a garbage heading and
                    // pitch bled into the wall (monitors followed on look up/down). When
                    // that's the case we skip the latch (leaving referenceQuaternion nil,
                    // so the frame keeps rendering in the normal pre-capture state) and
                    // retry on a later frame once it's picked up and worn. User recenters
                    // are exempt: they happen while worn and MUST always resolve (4J-3c).
                    let deferFacedown = (referenceQuaternion == nil)
                        && Self.forwardTooVerticalForReference(predicted)
                    if (stillEnough || recenterTimedOut) && deferFacedown {
                        if lastSampleFrame % (stabilitySampleStride * 20) < stabilitySampleStride {
                            Log.info(.tracking, tag: "reference",
                                "FIRST capture DEFERRED — HMD not upright " +
                                "(resting face-down/up?); waiting until worn")
                        }
                    } else if stillEnough || recenterTimedOut {
                        let isFirstCapture = (referenceQuaternion == nil)
                        referenceQuaternion = predicted
                        pendingRecenter = false
                        let elapsed = CFAbsoluteTimeGetCurrent() - (calibrationStartTime ?? 0)
                        // Beta 5.0a Task W — log the latched reference quaternion and
                        // WHICH path fired: the strict stability gate, or the 2.5 s
                        // recenterTimeout escape hatch. Covers BOTH the first (initial
                        // calibration) capture and user recenters. This is the line
                        // that will confirm or kill the 07-25 hypothesis — glasses
                        // resting motionless face-down on a table pass the stability
                        // gate instantly and latch a face-down pose as the head
                        // reference. INSTRUMENTATION ONLY; no behaviour change.
                        let captureCause = recenterTimedOut ? "recenterTimeout(2.5s escape)"
                                                            : "stability gate"
                        Log.info(.tracking, tag: "reference", String(format:
                            "%@ latched after %.1fs via %@ — referenceQuaternion=" +
                            "[r %+.4f, x %+.4f, y %+.4f, z %+.4f]",
                            isFirstCapture ? "FIRST capture" : "recenter", elapsed, captureCause,
                            predicted.real, predicted.imag.x, predicted.imag.y, predicted.imag.z))
                        if isFirstCapture {
                            // POC 4J-3g — the INITIAL run reuses the EXACT recenter flow
                            // that works on ⌘⌥R (immediate snap + refine), instead of a
                            // one-shot centre. Kicking a recenter now — AHRS stable, head
                            // still, and crucially AFTER the saved arrangement was applied
                            // at attach — makes the centering land LAST so it isn't
                            // overwritten, and matches recenter's behaviour exactly.
                            pendingRecenter = true
                            immediateRecenter = true
                            recenterRequestedAt = CACurrentMediaTime()
                            stabilityBuffer.removeAll()
                        } else {
                            // POC 4J-3g — centre the SELECTED (main) monitor on the line of
                            // sight (FOV centre); relative layout + depth preserved. Then
                            // start the anchor border's fade-out (held solid while calibrating).
                            centerSelectedMonitorInFOV(predicted)
                            selectionShownAt = CACurrentMediaTime()
                            showCenterNotice("Recentered")
                            Log.info(.tracking, tag: "recenter", String(format: "captured after %.1fs (%@) — " +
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
                // POC 4J-3g — strip any residual ROLL so the wall is gravity-level
                // no matter how far the head was turned at recenter (fixes the
                // "recenter after a left/right yaw tilts the whole wall like a
                // diamond" case). Heading removal (yawOnly) + roll removal (rollFree)
                // together = a genuinely upright wall; pitch (look up/down) is
                // preserved because the forward direction is unchanged.
                let renderRot = Self.rollFree(headMetal * Self.yawOnly(refMetal).inverse)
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

        // Beta 5.2y — advance the gaze-zoom state machine (target pick + ramp).
        // headRotation is identity until the reference is captured, so the gaze
        // pick simply finds nothing meaningful and progress springs to 0.
        updateZoom(now: now, headRotation: headRotation)

        // POC 4J-3g — while a (re)calibration is in flight (initial calibration or a
        // pending recenter waiting for a still moment), hold the anchor monitor's
        // border SOLID as progress feedback; it fades out once the reference locks
        // (selectionShownAt is stamped on capture). Move Mode also stays solid.
        let calibrating = pendingRecenter || referenceQuaternion == nil
        let selectionAlpha: Float = (moveModeActive || calibrating) ? 1.0
            : overlayAlpha(shownAt: selectionShownAt, hold: selectionHold,
                           fade: selectionFade, now: now)
        let identifyAlpha = overlayAlpha(shownAt: identifyShownAt, hold: identifyHold,
                                         fade: identifyFade, now: now)
        let tutorialAlpha = overlayAlpha(shownAt: tutorialShownAt, hold: tutorialHold,
                                         fade: tutorialFade, now: now)
        let toastAlpha = overlayAlpha(shownAt: toastShownAt, hold: toastHold,
                                      fade: toastFade, now: now)
        let centerNoticeAlpha = overlayAlpha(shownAt: centerNoticeShownAt,
                                             hold: centerNoticeHold,
                                             fade: centerNoticeFade, now: now)
        let adjustingAlpha = overlayAlpha(shownAt: adjustingShownAt, hold: adjustingHold,
                                          fade: adjustingFade, now: now)

        // BETA 5.2a — no depth buffer, so paint order = occlusion. Draw farther
        // monitors first (more-negative z), so a closer one covers a farther one.
        // Ties (equal depth): lower lastSelectedTick first, so the most-recently
        // selected monitor draws last and sits on top of overlapping peers.
        //
        // FIX-2 (2026-07-25) — the SORT KEY must be the depth we actually DRAW at.
        // Beta 5.2y gaze zoom renders each monitor at worldPosition·zoomDepthFactor
        // (a transient dolly about the eye), so a held zoom made the drawn depth
        // (effPos.z) diverge from the old sort key (worldPosition.z) → a nearer
        // monitor could paint behind a farther one. Compute the effective position
        // ONCE here and reuse it for both the sort and the draw. With zoom idle the
        // factor is 1, so effPos.z == worldPosition.z and pure-depth ordering is
        // unchanged from 5.2a. Also: use an epsilon so the tie-break actually fires
        // for equal distances (raw float `!=` almost never ties).
        var effPositions: [Int: SIMD3<Float>] = [:]
        effPositions.reserveCapacity(monitors.count)
        for m in monitors {
            effPositions[m.index] = m.worldPosition * zoomDepthFactor(for: m.index)
        }
        let drawOrder = Renderer.occlusionSorted(
            monitors, epsilon: depthEqualEpsilon,
            effectiveZ: { effPositions[$0.index]!.z },
            tick: { $0.lastSelectedTick })

        // FIX-2 regression guard — occlusion has now needed fixing twice, and with
        // no depth buffer a stale/mismatched sort key shows up directly as wrong
        // layering. Log the resolved order (far→near; the RIGHTMOST paints on top)
        // whenever it changes, annotated with the effective drawn distance, the
        // stored distance, the zoom factor (1 = idle), and the selection tick — so
        // a third regression, or a diverging sort key, is visible in the log.
        let drawSig = drawOrder.map { m -> String in
            let effDist = -effPositions[m.index]!.z
            return String(format: "%d@%.3fm(store %.3f,zf %.2f,t %d)", m.index,
                          effDist, -m.worldPosition.z,
                          zoomDepthFactor(for: m.index), m.lastSelectedTick)
        }.joined(separator: " < ")
        if drawSig != lastLoggedDrawSig {
            lastLoggedDrawSig = drawSig
            Log.debug(.tracking, tag: "occlusion", "draw order far→near (rightmost on top): \(drawSig)")
        }

        for eye in eyes {
            encoder.setViewport(eye.viewport)
            let vp = projection * eye.view
            for m in drawOrder {
                let widthM = baseMonitorHeight * m.aspect * m.scale
                let heightM = baseMonitorHeight * m.scale
                // Beta 5.2y — gaze zoom: dolly the target monitor closer about
                // the eye (worldPosition·k) THIS FRAME ONLY. k<1 = nearer/larger,
                // and scaling about the eye keeps its viewing direction fixed so
                // it grows in place around where you're looking. worldPosition is
                // never mutated — release restores the layout exactly. FIX-2:
                // reuse the SAME effective position the draw-order sort keyed off.
                let effPos = effPositions[m.index]!
                // POC 4J-3c: in yaw-only mode, additionally pitch each panel to face
                // the eye vertically by its height (level = flat, higher/lower tilt
                // toward you). Full-billboard already faces the eye on all axes.
                let pitch = billboardMode == .yawOnly ? facePitch(for: effPos) : 0
                // POC 4J-3d (Feature A): compose the cosmetic roll LAST — after the
                // billboard facing + face-pitch — so it tilts about the panel's own
                // face axis wherever it hangs, in both billboard modes. Applied
                // before the (non-uniform) scale so the panel is sized correctly
                // then tilted, not sheared.
                let roll = m.rollDegrees * (.pi / 180.0)
                let base = translationMatrix(effPos) * billboardRotation
                    * rotationXMatrix(pitch) * rotationZMatrix(roll)

                // POC 4J-3e — curve along the LONG axis: landscape (aspect ≥ 1)
                // bends the width (local x), portrait bends the height (local y).
                // The shader adds a local-z bulge on the selected axis; its
                // magnitude rides in the model's Z scale (curveGain·curvature·
                // axis-length), so flat (curvature 0) → zero selector + neutral
                // Z scale = the same plane as before.
                let curving = m.curvature > 0.0001
                let landscape = m.aspect >= 1.0
                let curveSel: SIMD2<Float> = curving
                    ? (landscape ? SIMD2(1, 0) : SIMD2(0, 1)) : SIMD2(0, 0)

                if m.index == selectedIndex && selectionAlpha > 0 {
                    // Highlight frame: a slightly larger quad behind the content,
                    // tinted with the highlight colour. Move Mode = persistent,
                    // orange, slim (4J-3b Task 0.2); selection = green, fading
                    // (Task 0.1). Alpha in the tint drives the fade.
                    let margin = moveModeActive ? borderMargin * 1.1 : borderMargin
                    let rgb = moveModeActive ? moveHighlightColor : highlightColor
                    let color = SIMD4<Float>(rgb.x, rgb.y, rgb.z, selectionAlpha)
                    let borderExtent = landscape ? widthM + 2 * margin : heightM + 2 * margin
                    let zB = curving ? curveGain * m.curvature * borderExtent : 1
                    let borderModel = base * scaleMatrix(widthM + 2 * margin,
                                                         heightM + 2 * margin, zB)
                    drawQuad(encoder: encoder, mvp: vp * borderModel,
                             texture: whiteTexture, tint: color, curve: curveSel)
                }

                let contentExtent = landscape ? widthM : heightM
                let zC = curving ? curveGain * m.curvature * contentExtent : 1
                let contentModel = base * scaleMatrix(widthM, heightM, zC)
                let fragmentTexture = m.capture?.latestTexture() ?? texture
                drawQuad(encoder: encoder, mvp: vp * contentModel,
                         texture: fragmentTexture, tint: SIMD4<Float>(1, 1, 1, 1),
                         curve: curveSel)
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

            // FIX-2 follow-up — head-locked centre notice (distance readout
            // "N:X.Xm" / ⌘⌥R recenter status), dead-centre in the lenses (HEAD-LOCKED
            // via headRotation, like the "Adjusting…" caption, so it stays centred
            // wherever the user looks — not billboarded to the wall like the toast).
            // Multi-line: split on "\n" and stack the lines vertically-centred, each
            // width-clamped, so a long caption (recenter) wraps to fit the FoV
            // instead of overflowing. A single-line notice lands dead-centre.
            if centerNoticeAlpha > 0 {
                let lines = centerNoticeText.components(separatedBy: "\n")
                let lineH: Float = 0.10
                let gap: Float = 0.035
                let maxW: Float = 1.4
                let count = lines.count
                let totalH = Float(count) * lineH + Float(max(0, count - 1)) * gap
                for (i, line) in lines.enumerated() {
                    guard let t = textFactory.texture(for: line, fontSize: 96) else { continue }
                    let ratio = Float(t.width) / Float(t.height)
                    var lh = lineH
                    var lw = lineH * ratio
                    if lw > maxW { lw = maxW; lh = maxW / ratio }
                    let y = totalH / 2 - lineH / 2 - Float(i) * (lineH + gap)
                    let model = headRotation * translationMatrix(SIMD3(0, y, -1.4))
                        * scaleMatrix(lw, lh, 1)
                    drawQuad(encoder: encoder, mvp: vp * model, texture: t,
                             tint: SIMD4<Float>(1, 1, 1, centerNoticeAlpha))
                }
            }

            // "Adjusting resolution…" wait cover (POC 4J-3e) — a HEAD-LOCKED
            // opaque black quad filling the FoV, with a centered caption, drawn
            // last so it hides every monitor + the topology churn behind it.
            // Head-locked (uses the full headRotation, so invRotation·headRotation
            // = identity → fixed in front of the eye) so it covers wherever the
            // user looks.
            if adjustingAlpha > 0 {
                let cover = headRotation * translationMatrix(SIMD3(0, 0, -1.5))
                    * scaleMatrix(8, 5, 1)
                drawQuad(encoder: encoder, mvp: vp * cover, texture: whiteTexture,
                         tint: SIMD4<Float>(0, 0, 0, adjustingAlpha))
                if let t = textFactory.texture(for: "Adjusting resolution…", fontSize: 96) {
                    let ratio = Float(t.width) / Float(t.height)
                    let lh: Float = 0.12
                    let lw = lh * ratio
                    let model = headRotation * translationMatrix(SIMD3(0, 0, -1.4))
                        * scaleMatrix(lw, lh, 1)
                    drawQuad(encoder: encoder, mvp: vp * model, texture: t,
                             tint: SIMD4<Float>(1, 1, 1, adjustingAlpha))
                }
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
    /// POC 4J-3e — `curve` is the per-axis bend selector (x = width, y = height;
    /// the non-zero component is 1). (0,0) = flat, used for every overlay so the
    /// numerals / captions never bend. The bend magnitude is carried by `mvp`'s
    /// model Z scale (see draw()).
    private func drawQuad(encoder: MTLRenderCommandEncoder, mvp: float4x4,
                          texture: MTLTexture, tint: SIMD4<Float>,
                          curve: SIMD2<Float> = SIMD2(0, 0)) {
        var m = mvp
        var t = tint
        var c = curve
        encoder.setVertexBytes(&m, length: MemoryLayout<float4x4>.stride, index: 1)
        encoder.setVertexBytes(&c, length: MemoryLayout<SIMD2<Float>>.stride, index: 3)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentBytes(&t, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: quadVertexCount)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        print("Drawable size: \(Int(size.width))x\(Int(size.height))")
    }
}
