import Foundation
import MeshCore

/// A case whose mesh moves (DESIGN.md §5.12): found in the background after the window opens,
/// shown as information only (the parts that move, one line under the parts list).
extension WindowModel {
    /// Static cases (no step with points of its own) find nothing to read and stay as they are.
    func detectMotion(of model: MeshModel) {
        motionTask?.cancel()
        clearCaseMotion() // Moving Mesh keeps looking (`MotionController.load`)
        guard let fields = model.fields, let reader = fields.points else { return }
        // The loader's order (the frames as they open): the first is the reference's.
        let steps = fields.steps
        motionTask = Task { [weak self] in
            let motion = await Self.motion(reader, steps: steps, model: model)
            guard !Task.isCancelled else { return }
            self?.setCaseMotion(motion) // nil: static, Moving Mesh says so
        }
    }

    @concurrent
    private static func motion(_ reader: any PointReader, steps: [TimeStep], model: MeshModel) async -> CaseMotion? {
        do {
            return try CaseMotion.detect(reader, steps: steps, model: model)
        } catch {
            Diagnostics.log.error("Case motion not found: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// The parts whose points move.
    var movingParts: Set<Int> {
        guard let caseMotion, caseMotion.isMoving else { return [] }
        return Set(caseMotion.movingParts)
    }

    /// "3 of 12 parts move · max displacement 0.25 m", "Topology changes at “0.5”: shown static
    /// from the first step", or nothing (a static case).
    var motionSummary: String? {
        guard let motion = caseMotion else { return nil }
        if let step = motion.topologyChange {
            return String(localized: "Topology changes at “\(step)”: shown static from the first step")
        }
        guard motion.isMoving else { return nil }
        let display = lengthDisplay
        let distance = display.withSymbol(display.length(motion.maxDisplacement).limited(significant: 3))
        let moving = motion.movingParts.count, total = parts.parts.count
        return String(localized: "\(moving) of \(total) parts move · max displacement \(distance)")
    }
}
