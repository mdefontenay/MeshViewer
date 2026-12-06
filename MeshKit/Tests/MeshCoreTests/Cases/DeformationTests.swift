import Foundation
import MeshTestSupport
import Testing
@testable import MeshCore

/// Deformations (DESIGN.md §5.17): the Max and amplification math, the three ways the player
/// moves through one, and the positions written.
struct DeformationTests {
    static let ramp = Deformation(id: 0, label: "Static · Pull", playback: .ramp, steps: [0], isShape: false)
    static let mode = Deformation(id: 1, label: "Mode 1 · 10 Hz", playback: .oscillation, steps: [1], isShape: true)
    static let run = Deformation(id: 2, label: "Transient · Gust", playback: .sequence, steps: Array(10..<15), isShape: false)

    @Test func maxGivesTheAmplification() {
        #expect(DeformationScale.amplification(max: 50, largest: 0.5) == 100)
        #expect(DeformationScale.amplification(max: 0, largest: 0.5) == 0) // 0: the undeformed shape
        #expect(DeformationScale.amplification(max: 5, largest: 0) == 0) // nothing moves
        #expect(DeformationScale.defaultMax(modelSize: 1000) == 75) // 7.5 % of the model
        let values = SharedArray<Float>([3, 4, 0, 9, 9, 9, .nan, .nan, .nan, 0, 0, 1, 0, 0, 0, 0, 0, 0])
        #expect(DeformationScale.largest(values, stride: 6) == 5) // |T| only, NaN skipped
    }

    @Test func aStaticShapeRampsUpAndBack() {
        #expect(Self.ramp.position(at: 0.4) == (0, 0.4))
        var state = (fraction: 0.0, rising: true)
        state = Self.ramp.advance(from: state, elapsed: 0.75, seconds: 1)
        #expect(abs(state.fraction - 0.75) < 1e-12 && state.rising)
        state = Self.ramp.advance(from: state, elapsed: 0.5, seconds: 1)
        #expect(abs(state.fraction - 0.75) < 1e-12 && !state.rising) // past 100 %, back down
        state = Self.ramp.advance(from: state, elapsed: 0.75, seconds: 1)
        #expect(abs(state.fraction - 0) < 1e-12)
    }

    @Test func aModePlaysOneCycle() {
        #expect(Self.mode.position(at: 0).scale == 1)
        #expect(abs(Self.mode.position(at: 0.25).scale) < 1e-12)
        #expect(Self.mode.position(at: 0.5).scale == -1)
        let state = Self.mode.advance(from: (0.9, true), elapsed: 0.3, seconds: 2)
        #expect(abs(state.fraction - 0.05) < 1e-12) // wraps around
    }

    @Test func aRunPlaysThroughItsSteps() {
        #expect(Self.run.position(at: 0) == (0, 1))
        #expect(Self.run.position(at: 0.5) == (2, 1))
        #expect(Self.run.position(at: 1) == (4, 1))
        #expect(Self.run.label(atStep: 2) == "Transient · Gust · step 3/5")
        #expect(Self.ramp.label(atStep: 0) == "Static · Pull")
    }

    /// A displacement reader over a model's nodes (one point per node).
    struct Shift: DisplacementReader {
        let stride = 3
        let pointCount: Int
        let drawnNodePoints: SharedArray<UInt32>
        let values: SharedArray<Float>
        func displacements(at step: TimeStep) throws -> SharedArray<Float> { values }
    }

    @MainActor @Test func positionsAreTheOriginalPlusTheScaledDisplacement() throws {
        let model = try TestBoxes.read(try TestBoxes.stl([TestBoxes.unit]))
        let n = model.nodeCount
        let open = model.positions.array, normals = model.normals.array
        let values = SharedArray<Float>(count: n * 3)
        for i in 0..<n { values[i * 3 + 2] = Float(i) } // up by the node's number
        values[0] = .nan // node 0: no result, stays
        let reader = Shift(pointCount: n, drawnNodePoints: SharedArray((0..<n).map(UInt32.init)), values: values)
        let geometry = DeformationGeometry(model: model, reader: reader)
        geometry.show(values, factor: 2)
        for i in 1..<n { #expect(model.positions[i * 3 + 2] == open[i * 3 + 2] + 2 * Float(i)) }
        #expect(model.positions[0] == open[0])
        #expect(model.normals.array != normals) // made again around the moved nodes
        geometry.reset()
        #expect(model.positions.array == open)
        // As made at open (which rounds its normals to about 1e-4).
        #expect(zip(model.normals.array, normals).allSatisfy { abs($0 - $1) < 1e-3 })
        #expect(geometry.original.array == open)
    }
}
