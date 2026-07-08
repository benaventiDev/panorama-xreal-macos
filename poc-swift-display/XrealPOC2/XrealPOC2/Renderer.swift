//
//  Renderer.swift
//  XrealPOC2
//

import Metal
import MetalKit
import simd

class Renderer: NSObject, MTKViewDelegate {

    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let pipelineState: MTLRenderPipelineState
    let positionBuffer: MTLBuffer
    let uvBuffer: MTLBuffer
    let texture: MTLTexture
    let samplerState: MTLSamplerState

    var imu: XrealIMU?
    var referenceQuaternion: simd_quatf?
    var ipd: Float = 0.063
    var frameCount: Int = 0

    // POC 4B — live screen capture source. `screenCapture` is set by the
    // AppDelegate after the renderer is constructed. Each draw, we ask it
    // for the most recent frame and bind that texture instead of the
    // static `texture` POC 4A loaded from `test-image.png`. Until the
    // first capture frame arrives (or if Screen Recording permission is
    // denied), `latestTexture()` returns nil and we fall back to the
    // static test image so the user always sees *something*.
    var screenCapture: ScreenCapture?

    // POC 4A — mutable quad position so the user can move the rectangle
    // around the world with the arrow keys. Vertex positions live in the
    // quad's local frame (centered at origin); this translation places it
    // in the world before view+projection.
    private var quadWorldPosition = SIMD3<Float>(0, 0, -2)
    private let minQuadZ: Float = -0.3  // closest allowed (negative = in front of camera)

    // POC 4E — uniform aspect-preserving scale applied via a scale matrix
    // in the model. The vertex buffer keeps the base 1.6 m × 0.45 m (32:9)
    // geometry — matched to the "Xreal Monitor 1" content display's
    // 5120×1440 aspect so captured text isn't distorted (POC 4I; a 16:9
    // quad would squash it 2× horizontally). Multiplying by S(s)
    // grows/shrinks the quad around its local origin without disturbing
    // the world-space anchor in `quadWorldPosition`. Bounds: 0.25× ≈ 0.4 m
    // wide (smallest still-readable size), 10.0× = 16 m wide (a "fills
    // your FoV" giant monitor).
    private var quadScale: Float = 1.0
    private let minQuadScale: Float = 0.25
    private let maxQuadScale: Float = 10.0
    private let baseQuadWidth: Float = 1.6
    private let baseQuadHeight: Float = 0.45

    // POC 4E — billboard mode. `.full` is the POC 4D behavior
    // (model = T(P) * R_cam): the quad always faces the eye, including
    // rolling and tilting with the head. `.yawOnly` projects R_cam onto
    // the world-vertical axis (model = T(P) * R_yaw(R_cam)): the quad
    // rotates around world-Y to face the viewer horizontally, but stays
    // upright under pitch and roll — the "wall-mounted monitor" feel.
    // Default is `.yawOnly` per the POC 4E wear-test: the user strongly
    // preferred the wall-mounted feel for monitor-style use; `B` toggles
    // to `.full` for comparison.
    enum BillboardMode { case full, yawOnly }
    var billboardMode: BillboardMode = .yawOnly

    // POC 3C — motion prediction. End-to-end latency from IMU sample to
    // pixels on the OLEDs is roughly: ~1 ms IMU/Rust pipeline + ~1 ms
    // Swift poll + ~16.7 ms render+present at 60 Hz + ~3 ms OLED pixel
    // response = ~20 ms. We extrapolate the AHRS quaternion forward by
    // this interval using the latest angular velocity so the rendered
    // pose matches where the head actually IS when the frame appears,
    // not where it was when we polled.
    var predictionAheadMs: Float = 20.0

    // Stability-based reference capture. We sample latestQuaternion() at ~10 Hz
    // (every 6 frames at 60 fps) into a ring buffer of 20 samples == 2 s history,
    // and capture the reference the first time the max pairwise axis-angle
    // distance in that window drops below `stabilityAngleThreshold`. This
    // replaces the old fixed-time 2 s warmup, which was too short for the AHRS
    // to converge after the new NED-aligned fusion settings landed.
    private var stabilityBuffer: [simd_quatf] = []
    private let stabilityBufferCapacity = 20
    private let stabilitySampleStride = 6
    // Sentinel that ensures the first sample passes the stride check without
    // triggering a `frameCount - Int.min` arithmetic-overflow trap.
    private var lastSampleFrame: Int = -1_000_000
    // 2° spread. Empirically determined from wear-test: 0.5° (from the
    // original prompt) was achievable only with the glasses sitting on a
    // desk. A user wearing the glasses on their head and sitting still
    // typically produces 1°–2° of jitter from breathing + micro-movement,
    // and the AHRS itself contributes some noise during its rejection
    // window after recent motion. 2° converges in a few seconds for a
    // still-sitting user without capturing during real head motion.
    private let stabilityAngleThreshold: Float = 2.0 * (.pi / 180.0)
    private var calibrationStartTime: CFAbsoluteTime?
    // When the user presses R, we don't capture the reference immediately —
    // we re-run the stability gate so we don't lock in a reference while the
    // AHRS is still settling after recent motion.
    private var pendingRecenter: Bool = false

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

        do {
            self.pipelineState = try device.makeRenderPipelineState(descriptor: pipelineDesc)
        } catch {
            print("Pipeline state creation failed: \(error)")
            return nil
        }

        // 32:9 quad in local space (the content monitor's aspect), centered
        // at origin. World placement is applied via a translation matrix in
        // draw(in:) so the user can move it with the arrow keys.
        let halfW: Float = 0.8   // 1.6 m wide
        let halfH: Float = 0.225 // 0.45 m tall
        let positions: [SIMD4<Float>] = [
            SIMD4(-halfW, -halfH, 0, 1), SIMD4( halfW, -halfH, 0, 1), SIMD4( halfW,  halfH, 0, 1),
            SIMD4(-halfW, -halfH, 0, 1), SIMD4( halfW,  halfH, 0, 1), SIMD4(-halfW,  halfH, 0, 1),
        ]
        // UVs flip v because image origin is top-left while quad local +y
        // points up. Bottom-left=(0,1), bottom-right=(1,1), top-right=(1,0),
        // top-left=(0,0).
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

        // Load the test image. Bundled as a top-level resource by Xcode's
        // synchronized file group.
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
    }

    func recenter() {
        // Don't capture immediately. The user often presses R right after
        // moving (e.g., after putting the glasses on, after yawing), when
        // the AHRS is still settling. Capturing a still-converging reference
        // makes the rendered scene appear to drift afterward. Instead,
        // re-run the stability gate: clear the buffer, set a pending flag,
        // and let draw(in:) capture once the spread settles below
        // `stabilityAngleThreshold`.
        pendingRecenter = true
        stabilityBuffer.removeAll()
        calibrationStartTime = CFAbsoluteTimeGetCurrent()
        print("Recenter requested — hold still…")
    }

    func adjustIPD(by delta: Float) {
        ipd += delta
        print(String(format: "IPD: %.1f mm", ipd * 1000))
    }

    func adjustQuadPosition(by delta: SIMD3<Float>) {
        quadWorldPosition += delta
        // Clamp so the quad never crosses to or past the camera. Z is
        // negative in front of the camera; values closer to 0 are nearer.
        if quadWorldPosition.z > minQuadZ {
            quadWorldPosition.z = minQuadZ
        }
        print(String(format: "Quad position: (x=%+.2f, y=%+.2f, z=%+.2f) m",
                     quadWorldPosition.x, quadWorldPosition.y, quadWorldPosition.z))
    }

    func adjustQuadScale(by multiplier: Float) {
        let target = quadScale * multiplier
        let clamped = max(minQuadScale, min(maxQuadScale, target))
        let atBound = (clamped != target)
        quadScale = clamped
        let w = baseQuadWidth * quadScale
        let h = baseQuadHeight * quadScale
        print(String(format: "Quad scale: %.2fx (%.2f m × %.2f m)%@",
                     quadScale, w, h, atBound ? " [at bound]" : ""))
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

    private func uniformScaleMatrix(_ s: Float) -> float4x4 {
        return float4x4(columns: (
            SIMD4(s, 0, 0, 0),
            SIMD4(0, s, 0, 0),
            SIMD4(0, 0, s, 0),
            SIMD4(0, 0, 0, 1)
        ))
    }

    // Largest pairwise axis-angle distance in the buffer, in radians.
    // Uses |q1 · q2| (4-D dot, abs handles the q / -q double cover).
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
        // Diagnostic: prove draw(in:) is running by emitting a line once per
        // second (assuming ~60 fps). Also reports whether `imu` is attached.
        if frameCount % 60 == 1 {
            pocPrint("[draw] frame=\(frameCount) imu=\(imu != nil ? "set" : "nil") ref=\(referenceQuaternion != nil ? "captured" : "nil")")
        }
        var headRotation = matrix_identity_float4x4
        // POC 4E — separate matrix for the quad's billboard orientation.
        // The view always uses the full head rotation so the world looks
        // right; only the model branches between full and yaw-only.
        var billboardRotation = matrix_identity_float4x4

        if let raw = imu?.latestQuaternion() {
            // POC 3C — extrapolate the quaternion forward by predictionAheadMs
            // using the latest angular velocity. The FFI returns ω in the
            // ar-drivers' Y-up body frame (gx=pitch, gy=yaw, gz=roll), while
            // the quaternion is in NED. The Rust FusionPipeline applies an
            // `NzPxNy` axis_swap on gyro before handing it to the AHRS
            // (xreal_imu.h:30-32): (x, y, z) → (-z, x, -y). Apply the same
            // swap here so Δq and raw share a frame.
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
                if wantsCapture && stabilityBuffer.count == stabilityBufferCapacity {
                    let spread = maxPairwiseAxisAngle(stabilityBuffer)
                    // Log progress every 20 stride-samples (~2 s at 10 Hz)
                    // while waiting so the user gets feedback on how stable
                    // their pose currently is. Threshold is 2°.
                    if lastSampleFrame % (stabilitySampleStride * 20) < stabilitySampleStride {
                        pocPrint(String(format: "[stability] spread=%.2f° (need <%.2f°)",
                                        spread * 180.0 / .pi,
                                        stabilityAngleThreshold * 180.0 / .pi))
                    }
                    if spread < stabilityAngleThreshold {
                        let isFirstCapture = (referenceQuaternion == nil)
                        referenceQuaternion = predicted
                        pendingRecenter = false
                        let elapsed = CFAbsoluteTimeGetCurrent() - (calibrationStartTime ?? 0)
                        let label = isFirstCapture ? "Calibration complete" : "Recenter complete"
                        print(String(format: "%@ after %.1f s — reference captured", label, elapsed))
                    }
                }
            }

            if let ref = referenceQuaternion {
                let relative = predicted * ref.inverse
                // NED → Metal frame conjugation. The AHRS quaternion's
                // imaginary components live on (North, East, Down). The
                // renderer's camera frame is Metal: (+X right, +Y up,
                // +Z out-of-screen). Without this conjugation the rotation
                // axes are cyclically permuted (pitch→yaw, yaw→roll,
                // roll→pitch). Derivation: see POC3B_RENDERER_FIX_NOTES.md.
                let nedToMetalQuat = simd_quatf(ix: 0.5, iy: 0.5, iz: -0.5, r: 0.5)
                let renderRot = nedToMetalQuat * relative * nedToMetalQuat.inverse
                headRotation = float4x4(renderRot)

                // POC 4E — compute the billboard rotation per mode. For
                // .yawOnly, project renderRot onto world-Y by extracting
                // the yaw angle directly from the quaternion components,
                // then rebuild a pure Y-axis rotation. Working at the
                // quaternion level (not the matrix) avoids ambiguity from
                // matrix Euler decomposition.
                switch billboardMode {
                case .full:
                    billboardRotation = headRotation
                case .yawOnly:
                    let qw = renderRot.real
                    let qx = renderRot.imag.x
                    let qy = renderRot.imag.y
                    let qz = renderRot.imag.z
                    let yaw = atan2(2 * (qw * qy + qx * qz),
                                    1 - 2 * (qy * qy + qx * qx))
                    let yawQuat = simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0))
                    billboardRotation = float4x4(yawQuat)
                }
            }
        }

        let invRotation = headRotation.inverse
        let aspect: Float = 1920.0 / 1080.0
        let projection = perspectiveMatrix(fovY: verticalFOV, aspect: aspect, near: 0.1, far: 100.0)

        // POC 4D / 4E — billboarded, scaled model matrix. Composition:
        //   T(P) * R_billboard * S(scale)
        // The scale is applied first (in local space), so the quad grows
        // and shrinks around its center; R_billboard then rotates the
        // already-sized quad to face the camera (full or yaw-only depending
        // on mode); finally T(P) places it at its world anchor. Uniform
        // scale commutes with rotation, so the order S↔R is free — placing
        // S innermost keeps the geometry interpretation cleanest.
        let model = translationMatrix(quadWorldPosition) * billboardRotation * uniformScaleMatrix(quadScale)

        let leftView  = invRotation * translationMatrix(SIMD3( ipd / 2, 0, 0))
        let rightView = invRotation * translationMatrix(SIMD3(-ipd / 2, 0, 0))

        let leftMVP  = projection * leftView  * model
        let rightMVP = projection * rightView * model

        guard let passDesc = view.currentRenderPassDescriptor,
              let cmdBuf = commandQueue.makeCommandBuffer(),
              let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: passDesc) else { return }

        let w = view.drawableSize.width
        let h = view.drawableSize.height
        let halfW = w / 2.0

        // POC 4B — prefer the live screen-capture texture; fall back to the
        // POC 4A static test image during the warmup window before the
        // first SCStream frame arrives, or if Screen Recording permission
        // was denied. The static texture stays in the project as a
        // permanent fallback.
        let fragmentTexture = screenCapture?.latestTexture() ?? texture

        encoder.setRenderPipelineState(pipelineState)
        encoder.setVertexBuffer(positionBuffer, offset: 0, index: 0)
        encoder.setVertexBuffer(uvBuffer, offset: 0, index: 2)
        encoder.setFragmentTexture(fragmentTexture, index: 0)
        encoder.setFragmentSamplerState(samplerState, index: 0)

        encoder.setViewport(MTLViewport(originX: 0, originY: 0, width: halfW, height: h, znear: 0, zfar: 1))
        var mvp = leftMVP
        encoder.setVertexBytes(&mvp, length: MemoryLayout<float4x4>.stride, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)

        encoder.setViewport(MTLViewport(originX: halfW, originY: 0, width: halfW, height: h, znear: 0, zfar: 1))
        mvp = rightMVP
        encoder.setVertexBytes(&mvp, length: MemoryLayout<float4x4>.stride, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)

        encoder.endEncoding()

        if let drawable = view.currentDrawable {
            cmdBuf.present(drawable)
        }
        cmdBuf.commit()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        print("Drawable size: \(Int(size.width))x\(Int(size.height))")
    }
}
