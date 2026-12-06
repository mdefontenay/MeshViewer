import MeshCore

/// Moving meshes (DESIGN.md §5.13): the shown positions are written into the mesh's own buffers,
/// never while the GPU draws a frame from them; the box the helpers, the grid and the camera's
/// depth range use grows by the most a point moves over the run, so they stay still while it plays.
extension MeshRenderer {
    /// Runs `write` (it moves the mesh's points in place; true when the volume cells moved too)
    /// now, or when the frame on the GPU is done; then draws. A newer write replaces a waiting one.
    public func updateGeometry(_ write: @escaping @MainActor () -> Bool) {
        pendingGeometry = write
        guard frameGate.inFlight == 0 else { return }
        if applyPendingGeometry() { drawNowIfPossible() }
    }

    /// A write waits for the frame on the GPU (a video's frame waits for it to be made).
    public var hasPendingGeometry: Bool { pendingGeometry != nil }

    /// The waiting write, made; true when there was one.
    func applyPendingGeometry() -> Bool {
        guard let write = pendingGeometry else { return false }
        pendingGeometry = nil
        let signposter = Diagnostics.render
        let state = signposter.beginInterval("Move mesh")
        // What the write changes with it (the step's colors) is drawn with it: the caller draws after.
        let hold = beginHold()
        let volumeMoved = write()
        releaseFrames(hold, draws: false)
        signposter.endInterval("Move mesh", state)
        if volumeMoved, sectionCutter != nil { sectionsNeedingCut.formUnion(sections.map(\.slot)) }
        return true
    }

    // MARK: - A step in one frame

    /// Holds the view's frames: a frame asked for meanwhile is drawn when the last hold ends, so a
    /// moving mesh's step shows its geometry and its colors together (the mesh's own fields are
    /// made from the geometry once it's written). A hold not released within `timeout` ends by
    /// itself: the view never freezes. Returns the hold, for `releaseFrames`.
    public func holdFrames(timeout: Duration = .milliseconds(250)) -> Int {
        let hold = beginHold()
        Task { [weak self] in
            try? await Task.sleep(for: timeout)
            self?.releaseFrames(hold)
        }
        return hold
    }

    /// Whether a frame asked for now would wait.
    public var holdsFrames: Bool { !frameHolds.isEmpty }

    /// Ends a hold; the frame asked for meanwhile is drawn when it was the last (`draws` off: the caller draws).
    public func releaseFrames(_ hold: Int, draws: Bool = true) {
        guard frameHolds.remove(hold) != nil, frameHolds.isEmpty, heldFrameOwed else { return }
        heldFrameOwed = false
        if draws { drawNowIfPossible() }
    }

    /// Runs `body` drawing at most one frame, after it (changes made together show together).
    public func drawingOnce<T>(_ body: () -> T) -> T {
        let hold = beginHold()
        defer { releaseFrames(hold) }
        return body()
    }

    private func beginHold() -> Int {
        nextFrameHold += 1
        frameHolds.insert(nextFrameHold)
        return nextFrameHold
    }

    /// The margin the shown box grows by; set when the deformation or the reference frame change.
    public func setMotionReach(_ reach: Double) {
        let reach = reach.isFinite ? max(reach, 0) : 0
        guard reach != motionReach else { return }
        motionReach = reach
        sceneHelpers = nil
        axisPlacement = nil
        drawNowIfPossible()
    }
}
