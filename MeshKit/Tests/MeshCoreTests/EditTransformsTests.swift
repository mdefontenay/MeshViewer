import Foundation
import simd
import Testing
@testable import MeshCore

/// The Edit tool's maths (DESIGN.md §8.9): each edit's motion in file coordinates, their product per
/// part relative to the model's origin, boxes, planes for the volume cells, and points carried.
struct EditTransformsTests {
    private func close(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Bool { simd_distance(a, b) < 1e-12 }

    private func file(_ edits: [ModelEdit], _ p: SIMD3<Double>, part: Int = 0, origin: SIMD3<Double> = [5, -2, 1]) -> SIMD3<Double> {
        EditTransforms(edits: edits, partCount: 2, origin: origin).apply(p - origin, part: part) + origin
    }

    @Test func rotateAboutTheOriginAndTheCenter() {
        let quarter = ModelEdit(kind: .rotate(axis: .z, degrees: 90))
        #expect(file([quarter], [1, 0, 0]) == [0, 1, 0]) // exact: no 6e-17 left over
        #expect(file([quarter], [0, 1, 3]) == [-1, 0, 3])
        let x = ModelEdit(kind: .rotate(axis: .x, degrees: 90))
        #expect(file([x], [0, 1, 0]) == [0, 0, 1]) // right-handed
        let centered = ModelEdit(kind: .rotate(axis: .z, degrees: 180), pivot: .center, pivotPoint: [2, 2, 0])
        #expect(file([centered], [3, 2, 7]) == [1, 2, 7])
        let thirty = ModelEdit(kind: .rotate(axis: .y, degrees: 30))
        #expect(close(file([thirty], [1, 0, 0]), [cos(.pi / 6), 0, -sin(.pi / 6)]))
        // The origin pivot ignores any point given.
        #expect(ModelEdit(kind: .mirror(axis: .x), pivot: .origin, pivotPoint: [9, 9, 9]).pivotPoint == .zero)
    }

    @Test func mirrorAcrossThePlanePerpendicularToTheAxis() {
        #expect(file([ModelEdit(kind: .mirror(axis: .x))], [2, 3, 4]) == [-2, 3, 4]) // across YZ
        #expect(file([ModelEdit(kind: .mirror(axis: .y))], [2, 3, 4]) == [2, -3, 4])
        #expect(file([ModelEdit(kind: .mirror(axis: .z), pivot: .center, pivotPoint: [0, 0, 1])], [2, 3, 4]) == [2, 3, -2])
        let mirrored = EditTransforms(edits: [ModelEdit(kind: .mirror(axis: .x))], partCount: 1, origin: .zero)
        #expect(mirrored.mirrors(part: 0))
        let twice = EditTransforms(edits: [ModelEdit(kind: .mirror(axis: .x)), ModelEdit(kind: .mirror(axis: .y))],
                                   partCount: 1, origin: .zero)
        #expect(!twice.mirrors(part: 0)) // two mirrors are a half turn
    }

    @Test func moveAndOrder() {
        let move = ModelEdit(kind: .move([1, 2, 3]))
        #expect(file([move], [0, 0, 0]) == [1, 2, 3])
        let quarter = ModelEdit(kind: .rotate(axis: .z, degrees: 90))
        #expect(file([move, quarter], [0, 0, 0]) == [-2, 1, 3]) // moved, then turned
        #expect(file([quarter, move], [0, 0, 0]) == [1, 2, 3])
    }

    @Test func partsWholeModelAndVolume() {
        let onlyOne = ModelEdit(kind: .move([1, 0, 0]), parts: [1])
        let t = EditTransforms(edits: [onlyOne], partCount: 3, origin: [10, 0, 0])
        #expect(t.apply([0, 0, 0], part: 0) == .zero && t.apply([0, 0, 0], part: 1) == [1, 0, 0])
        #expect(t.volume == matrix_identity_double4x4) // parts only: the cells stay
        #expect(t.groups[0] == t.groups[2] && t.groups[0] != t.groups[1])
        let all = EditTransforms(edits: [ModelEdit(kind: .move([0, 0, 2]))], partCount: 3, origin: .zero)
        #expect(all.apply(.zero, part: -1) == [0, 0, 2] && Set(all.groups).count == 1)
        // Undone by its opposite: nothing moved.
        #expect(EditTransforms(edits: [onlyOne, ModelEdit(kind: .move([-1, 0, 0]), parts: [1])],
                               partCount: 3, origin: .zero).isIdentity)
        #expect(EditTransforms(edits: [], partCount: 3, origin: .zero) == .none)
    }

    @Test func boxesPlanesAndCarriedPoints() {
        let box = BoundingBox(min: [0, 0, 0], max: [2, 1, 1])
        let quarter = EditTransforms(edits: [ModelEdit(kind: .rotate(axis: .z, degrees: 90))], partCount: 1, origin: .zero)
        #expect(quarter.box(box, part: 0) == BoundingBox(min: [-1, 0, 0], max: [0, 2, 1]))
        // A plane where it's shown, in the cells' coordinates: same points on it.
        let moved = EditTransforms(edits: [ModelEdit(kind: .move([3, 0, 0])), ModelEdit(kind: .rotate(axis: .z, degrees: 30))],
                                   partCount: 1, origin: .zero)
        let plane = SectionPlane(normal: simd_normalize([1, 1, 0]), offset: 2)
        let inCells = moved.volumePlane(plane)
        for p in [SIMD3<Double>(0.3, -1, 2), [4, 0, 0], [-1, 5, 3]] {
            #expect(abs(inCells.distance(p) - plane.distance(moved.apply(p, part: -1))) < 1e-12)
        }
        // A point on a part follows it; a point elsewhere stays.
        let before = EditTransforms.none
        let after = EditTransforms(edits: [ModelEdit(kind: .move([0, 5, 0]), parts: [0])], partCount: 2, origin: .zero)
        #expect(after.carry([1, 1, 1], part: 0, from: before) == [1, 6, 1])
        #expect(after.carry([1, 1, 1], part: 1, from: before) == [1, 1, 1])
        #expect(before.carry([1, 6, 1], part: 0, from: after) == [1, 1, 1])
    }

    @Test func editsAreStoredAndReadBack() throws {
        let edits = [ModelEdit(kind: .rotate(axis: .y, degrees: 45), pivot: .center, pivotPoint: [1, 2, 3], parts: [0, 4]),
                     ModelEdit(kind: .mirror(axis: .z)), ModelEdit(kind: .move([0.5, -1, 2]))]
        let data = try JSONEncoder().encode(edits)
        #expect(try JSONDecoder().decode([ModelEdit].self, from: data) == edits)
    }
}
