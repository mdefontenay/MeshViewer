import Foundation
import simd

/// A deformation a case offers (DESIGN.md §5.17): a static shape, a mode or buckling shape, or a
/// run of steps (transient, nonlinear). Shown at `original + amplification × displacement`; the
/// player is the same for all, only how it moves through the deformation differs (`Playback`).
/// Generic: Nastran results make them now, CFD moving meshes can later (displacement = points −
/// reference).
public struct Deformation: Sendable, Equatable, Identifiable {
    public enum Playback: Sendable, Equatable {
        /// 0 → 100 % → 0 (static and buckling shapes).
        case ramp
        /// One oscillation cycle (normal modes): the shape at cos(2π × fraction).
        case oscillation
        /// Through the steps in order (transient and nonlinear runs).
        case sequence
    }

    /// Its place in the case's list, from 0 (shown numbered from 1).
    public let id: Int
    /// "Static · Wing load", "Mode 3 · 12.4 Hz", "Buckling 1 · factor 1.8", "Transient · Gust".
    public let label: String
    public let playback: Playback
    /// The case's step ids (`TimeStep.id`), in order: one, except for a sequence.
    public let steps: [Int]
    /// Normalized (mode and buckling shapes): its values have no physical unit.
    public let isShape: Bool

    public init(id: Int, label: String, playback: Playback, steps: [Int], isShape: Bool) {
        self.id = id
        self.label = label
        self.playback = playback
        self.steps = steps
        self.isShape = isShape
    }

    /// "Transient · Gust · step 12/200" for a sequence at a step (its place, from 0); the label otherwise.
    public func label(atStep place: Int) -> String {
        guard playback == .sequence, steps.count > 1 else { return label }
        return String(localized: "\(label) · step \(place + 1)/\(steps.count)")
    }

    /// Where the player's fraction (0–1) puts it: the step's place and the scale of its displacement
    /// (a sequence: the nearest step, scale 1; a ramp: the fraction; an oscillation: cos 2πf).
    public func position(at fraction: Double) -> (step: Int, scale: Double) {
        let f = min(max(fraction.isFinite ? fraction : 1, 0), 1)
        switch playback {
        case .ramp: return (0, f)
        case .oscillation: return (0, cos(2 * .pi * f))
        case .sequence: return (Int((f * Double(max(steps.count - 1, 0))).rounded()), 1)
        }
    }

    /// The fraction after `elapsed` seconds of playing, starting at `start`, a full pass (0 → 1)
    /// taking `seconds`: a ramp goes up and back down; an oscillation and a sequence wrap around.
    /// A ramp's position on the way back is returned as the fraction it shows (1 − …), with
    /// `rising` telling which way it goes.
    public func advance(from start: (fraction: Double, rising: Bool), elapsed: Double, seconds: Double) -> (fraction: Double, rising: Bool) {
        let step = elapsed / max(seconds, 1e-3)
        switch playback {
        case .ramp:
            // Along a saw of period 2: 0…1 up, 1…2 down.
            var phase = (start.rising ? start.fraction : 2 - start.fraction) + step
            phase = phase.truncatingRemainder(dividingBy: 2)
            if phase < 0 { phase += 2 }
            return phase <= 1 ? (phase, true) : (2 - phase, false)
        case .oscillation, .sequence:
            var f = (start.fraction + step).truncatingRemainder(dividingBy: 1)
            if f < 0 { f += 1 }
            return (f, true)
        }
    }
}

/// Each point's displacement from where it is at open, per step (DESIGN.md §5.17): what a case
/// that deforms gives (`SimulationCase.displacements`). Read lazily, kept by the reader.
public protocol DisplacementReader: Sendable {
    /// Floats per point (`stride` ≥ 3: the first three are the translation in the model's axes and
    /// length unit; Nastran: T1 T2 T3 R1 R2 R3). NaN: the point has none (it isn't moved).
    var stride: Int { get }
    /// The points: as many as the model's grids (`VolumeCells` numbering when it has volume cells).
    var pointCount: Int { get }
    /// Drawn node → point (`UInt32.max`: none).
    var drawnNodePoints: SharedArray<UInt32> { get }
    /// A step's displacements, `stride` per point. Blocking: call it off the main thread.
    func displacements(at step: TimeStep) throws -> SharedArray<Float>
}

/// The deformation's amplification: the user gives the largest displacement shown, as a length
/// (`Max`); the factor follows from the largest displacement in the results.
public enum DeformationScale {
    /// The default Max: this share of the model's size (its box's diagonal).
    public static let defaultShare = 0.075

    /// The largest translation (|T|) of any point in a step's displacements. Parallel.
    public static func largest(_ values: SharedArray<Float>, stride: Int) -> Double {
        let count = values.count / max(stride, 1)
        let p = SharedPointer(values.pointer)
        let ranges = Parallel.ranges(count, minimum: 65_536)
        let maxima = Parallel.map(ranges.count) { r -> Float in
            var top: Float = 0
            for i in ranges[r] {
                let d = SIMD3(p[i * stride], p[i * stride + 1], p[i * stride + 2])
                let l2 = simd_length_squared(d)
                if l2 > top { top = l2 } // NaN compares false: skipped
            }
            return top
        }
        withExtendedLifetime(values) {}
        return Double(maxima.max() ?? 0).squareRoot()
    }

    /// The factor that shows `largest` as `max` (0: undeformed; nothing to amplify: 0).
    public static func amplification(max: Double, largest: Double) -> Double {
        guard largest > 0, largest.isFinite, max.isFinite else { return 0 }
        return max / largest
    }

    /// The default Max for a model of `size` (its box's diagonal).
    public static func defaultMax(modelSize: Double) -> Double { modelSize * defaultShare }
}
