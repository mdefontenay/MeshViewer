import MeshCore
import MetalKit
import QuartzCore

/// Drawing into the view (MTKViewDelegate): one frame on the GPU at most (`FrameGate`), the
/// frame's timing for Instruments and the camera trace.
extension MeshRenderer {
    // MARK: - MTKViewDelegate

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        requestFrame()
    }

    public func draw(in view: MTKView) {
        let signposter = Diagnostics.render
        let state = signposter.beginInterval("Encode frame")
        defer { signposter.endInterval("Encode frame", state) }

        guard frameHolds.isEmpty else {
            heldFrameOwed = true // drawn when the hold ends (a step's geometry and colors together)
            return
        }
        guard frameGate.begin() else {
            CameraTrace.shared?.line("frame(deferred)", "a frame is on the GPU")
            return
        }
        let waitStart = CACurrentMediaTime()
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let commands = context.queue.makeCommandBuffer()
        else {
            frameGate.cancel()
            if !snapshotWaiters.isEmpty, frameGate.begin() { snapshotWaiters.removeFirst().resume() }
            return
        }
        let encodeStart = CACurrentMediaTime()
        encodeFrame(commands, pass: pass, target: drawable.texture, geometry: geometry)
        if let trace = CameraTrace.shared {
            trace.frame(self, drawableWait: (encodeStart - waitStart) * 1000, encode: (CACurrentMediaTime() - encodeStart) * 1000)
            commands.addCompletedHandler { buffer in
                let gpu = (buffer.gpuEndTime - buffer.gpuStartTime) * 1000
                Task { @MainActor in CameraTrace.shared?.line("gpu", String(format: "gpu=%.2f", gpu)) }
            }
        }

        // Keep the arrays alive until the GPU is done with them (DESIGN.md §2.7), and record the
        // frame's GPU time for Instruments.
        let mesh = self.mesh
        commands.addCompletedHandler { [weak self] buffer in
            withExtendedLifetime(mesh) {}
            Task { @MainActor in self?.frameFinished() }
            let milliseconds = (buffer.gpuEndTime - buffer.gpuStartTime) * 1000
            Diagnostics.render.emitEvent("GPU frame", "\(milliseconds, format: .fixed(precision: 2)) ms")
        }
        if let start = openStart, let mesh {
            openStart = nil
            let triangles = mesh.model.triangleCount
            drawable.addPresentedHandler { _ in
                let ms = Self.milliseconds(since: start)
                Diagnostics.log.info("First image of \(triangles) triangles \(ms, format: .fixed(precision: 0)) ms after the open started")
                Diagnostics.interaction.emitEvent("First image")
            }
        }
        if let (name, start) = pendingInteraction {
            // The work (CPU until the frame is sent, then GPU) and when it reached the screen,
            // which also includes waiting for the display's next refresh.
            pendingInteraction = nil
            let cpu = Self.milliseconds(since: start)
            commands.addCompletedHandler { buffer in
                let gpu = (buffer.gpuEndTime - buffer.gpuStartTime) * 1000
                Diagnostics.log.info("\(name, privacy: .public): CPU \(cpu, format: .fixed(precision: 2)) ms + GPU \(gpu, format: .fixed(precision: 2)) ms")
            }
            drawable.addPresentedHandler { _ in
                let ms = Self.milliseconds(since: start)
                Diagnostics.log.info("\(name, privacy: .public): on screen \(ms, format: .fixed(precision: 1)) ms after the action")
            }
        }
        commands.present(drawable)
        commands.commit()
    }

    /// A frame (the view's or an off-screen image's) left the GPU: the write that waited for it,
    /// then the frame asked for meanwhile.
    /// An off-screen image waiting for the GPU gets the turn before the view's next frame: the
    /// view, redrawing at once, would otherwise always take it first (Lessons §4).
    func frameFinished() {
        let deferred = frameGate.finish() || viewFrameOwed
        viewFrameOwed = false
        // Positions written only between frames (§5.13).
        let wrote = applyPendingGeometry()
        if !snapshotWaiters.isEmpty {
            viewFrameOwed = deferred || wrote // drawn when the image is done
            _ = frameGate.begin()
            snapshotWaiters.removeFirst().resume()
            return
        }
        if wrote || deferred { drawNowIfPossible() }
    }

    /// Waits for the GPU's frame slot (an off-screen image), without making the view redraw.
    func acquireFrameSlot() async {
        if frameGate.inFlight < frameGate.limit {
            _ = frameGate.begin()
            return
        }
        await withCheckedContinuation { snapshotWaiters.append($0) }
    }

    nonisolated static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = ContinuousClock.now - start
        return Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
    }
}
