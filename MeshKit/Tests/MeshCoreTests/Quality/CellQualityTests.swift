import Foundation
import MeshCore
import simd
import Testing

/// Cell Quality's measures on the CPU (DESIGN.md §8.10): known values on ideal, stretched,
/// skewed and inverted cells of every type, the threshold's sides, and the surface cells found
/// again from a 2D mesh's triangles.
struct CellQualityTests {
    static let s3 = 3.0.squareRoot(), s2 = 2.0.squareRoot()
    static let cube: [SIMD3<Double>] = [[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0], [0, 0, 1], [1, 0, 1], [1, 1, 1], [0, 1, 1]]
    static let regularTet: [SIMD3<Double>] = [[0, 0, 0], [1, 0, 0], [0.5, s3 / 2, 0], [0.5, s3 / 6, (2.0 / 3).squareRoot()]]
    static let cornerTet: [SIMD3<Double>] = [[0, 0, 0], [1, 0, 0], [0, 1, 0], [0, 0, 1]]
    static let prism: [SIMD3<Double>] = [[0, 0, 0], [1, 0, 0], [0.5, s3 / 2, 0], [0, 0, 1], [1, 0, 1], [0.5, s3 / 2, 1]]
    static let pyramid: [SIMD3<Double>] = [[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0], [0.5, 0.5, 1 / s2]]

    private func values(_ type: CellType, _ p: [SIMD3<Double>]) throws -> QualityValues {
        try #require(CellQuality.volume(type, p))
    }

    private func expect(_ v: QualityValues, skewness: Double, aspectRatio: Double, jacobian: Double, size: Double,
                        sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(abs(v.skewness - skewness) < 1e-9, "skewness \(v.skewness)", sourceLocation: sourceLocation)
        #expect(abs(v.aspectRatio - aspectRatio) < 1e-9, "aspect ratio \(v.aspectRatio)", sourceLocation: sourceLocation)
        #expect(abs(v.scaledJacobian - jacobian) < 1e-9, "Jacobian \(v.scaledJacobian)", sourceLocation: sourceLocation)
        #expect(abs(v.size - size) < 1e-9, "size \(v.size)", sourceLocation: sourceLocation)
    }

    @Test func idealCells() throws {
        expect(try values(.tetrahedron, Self.regularTet), skewness: 0, aspectRatio: 1, jacobian: 1, size: 1 / (6 * Self.s2))
        expect(try values(.hexahedron, Self.cube), skewness: 0, aspectRatio: 1, jacobian: 1, size: 1)
        expect(try values(.prism, Self.prism), skewness: 0, aspectRatio: 1, jacobian: 1, size: Self.s3 / 4)
        expect(try values(.pyramid, Self.pyramid), skewness: 0, aspectRatio: 1, jacobian: 1, size: 1 / (3 * Self.s2))
    }

    @Test func stretchedCells() throws {
        let long = Self.cube.map { SIMD3($0.x * 10, $0.y, $0.z) }
        expect(try values(.hexahedron, long), skewness: 0, aspectRatio: 10, jacobian: 1, size: 10)
        // Right-angled corner: faces 45-45-90 (skewness 0.25), edges 1 and √2.
        expect(try values(.tetrahedron, Self.cornerTet), skewness: 0.25, aspectRatio: Self.s2, jacobian: 1 / Self.s2, size: 1.0 / 6)
        let tallPrism = Self.prism.map { SIMD3($0.x, $0.y, $0.z * 5) }
        let v = try values(.prism, tallPrism)
        #expect(abs(v.aspectRatio - 5) < 1e-9 && abs(v.scaledJacobian - 1) < 1e-9 && v.skewness < 1e-9)
    }

    @Test func skewedCells() throws {
        // The top moved by 1 along x: the sides are parallelograms of 45° and 135°.
        let sheared = Self.cube.map { SIMD3($0.x + $0.z, $0.y, $0.z) }
        expect(try values(.hexahedron, sheared), skewness: 0.5, aspectRatio: Self.s2, jacobian: 1 / Self.s2, size: 1)
        // The pyramid's apex over a corner: skewed faces, same volume.
        var leaning = Self.pyramid
        leaning[4] = [0, 0, 1 / Self.s2]
        let v = try values(.pyramid, leaning)
        #expect(v.skewness > 0.3 && abs(v.size - 1 / (3 * Self.s2)) < 1e-9)
    }

    @Test func invertedCells() throws {
        var tet = Self.cornerTet
        tet.swapAt(1, 2)
        let t = try values(.tetrahedron, tet)
        #expect(t.size < 0 && abs(t.size + 1.0 / 6) < 1e-12 && t.scaledJacobian < 0)
        #expect(abs(t.skewness - 0.25) < 1e-9) // angles don't see the inversion
        let flipped = Array(Self.cube[4...] + Self.cube[..<4]) // top and bottom swapped
        let h = try values(.hexahedron, flipped)
        #expect(abs(h.size + 1) < 1e-12 && abs(h.scaledJacobian + 1) < 1e-12)
        // A flat hexahedron: zero volume, Jacobian 0.
        let flat = Self.cube.map { SIMD3($0.x, $0.y, 0) }
        let f = try values(.hexahedron, flat)
        #expect(abs(f.size) < 1e-12 && f.scaledJacobian == 0 && f.aspectRatio == CellQuality.aspectRatioCap)
        #expect(CellQuality.volume(.polyhedron, Self.cube) == nil)
    }

    @Test func surfaceCells() throws {
        let up = SIMD3<Double>(0, 0, 1)
        let triangle: [SIMD3<Double>] = [[0, 0, 0], [1, 0, 0], [0.5, Self.s3 / 2, 0]]
        expect(try #require(CellQuality.surface(triangle, reference: up)), skewness: 0, aspectRatio: 1, jacobian: 1, size: Self.s3 / 4)
        expect(try #require(CellQuality.surface(triangle, reference: nil)), skewness: 0, aspectRatio: 1, jacobian: 1, size: Self.s3 / 4)
        let square: [SIMD3<Double>] = [[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0]]
        expect(try #require(CellQuality.surface(square, reference: up)), skewness: 0, aspectRatio: 1, jacobian: 1, size: 1)
        let strip = square.map { SIMD3($0.x * 4, $0.y, 0) }
        expect(try #require(CellQuality.surface(strip, reference: up)), skewness: 0, aspectRatio: 4, jacobian: 1, size: 4)
        // A rhombus of 60° and 120°.
        let rhombus: [SIMD3<Double>] = [[0, 0, 0], [1, 0, 0], [1.5, Self.s3 / 2, 0], [0.5, Self.s3 / 2, 0]]
        expect(try #require(CellQuality.surface(rhombus, reference: up)), skewness: 1.0 / 3, aspectRatio: 1, jacobian: Self.s3 / 2, size: Self.s3 / 2)
        // Turned the other way in a 2D mesh facing +z: inverted.
        let back = try #require(CellQuality.surface(triangle.reversed(), reference: up))
        #expect(abs(back.size + Self.s3 / 4) < 1e-12 && abs(back.scaledJacobian + 1) < 1e-12)
        #expect(CellQuality.surface(Array(square.prefix(2)), reference: up) == nil)
    }

    @Test func thresholds() {
        #expect(QualityMetric.skewness.isBad(0.95, threshold: 0.9) && !QualityMetric.skewness.isBad(0.9, threshold: 0.9))
        #expect(QualityMetric.aspectRatio.isBad(101, threshold: 100) && !QualityMetric.aspectRatio.isBad(50, threshold: 100))
        #expect(QualityMetric.scaledJacobian.isBad(0.1, threshold: 0.2) && !QualityMetric.scaledJacobian.isBad(0.2, threshold: 0.2))
        #expect(QualityMetric.size.isBad(0, threshold: 0) && QualityMetric.size.isBad(-1, threshold: 0) && !QualityMetric.size.isBad(1e-9, threshold: 0))
        #expect(QualityMetric.allCases.map(\.defaultThreshold) == [0.9, 100, 0.2, 0])
        #expect(QualityMetric.allCases.map(\.comparison.symbol) == [">", ">", "<", "≤"])
        // The aspect ratio's log scale: 1 at the left end, its largest value at the right.
        let scale = QualityScale.make(.aspectRatio, minimum: 1, maximum: 1000)
        #expect(scale.isLog && abs(scale.position(1000) - 1) < 1e-12 && scale.position(1) == 0)
        #expect(abs(scale.value(at: 0.5) - 1000.0.squareRoot()) < 1e-9)
        #expect(QualityScale.make(.size, minimum: 2, maximum: 2).high > 2) // one value: widened
    }

    /// A 2D Gmsh mesh facing +z: a quadrilateral and two triangles (one of them stretched).
    @Test func surfaceCellsFromTriangles() throws {
        let text = """
            $MeshFormat
            2.2 0 8
            $EndMeshFormat
            $Nodes
            6
            1 0 0 0
            2 1 0 0
            3 1 1 0
            4 0 1 0
            5 2 0 0
            6 5 1 0
            $EndNodes
            $Elements
            3
            1 3 2 1 1 1 2 3 4
            2 2 2 1 1 2 5 3
            3 2 2 1 1 5 6 3
            $EndElements

            """
        let url = FileManager.default.temporaryDirectory.appending(path: "quality-2d-\(UUID()).msh")
        try text.write(to: url, atomically: true, encoding: .utf8)
        let model = try MeshFileReader.read(url)
        #expect(model.volumeInfo != nil && model.volumeCells == nil) // a mesh file without volume cells
        let cells = SurfaceCells.build(model)
        #expect(cells.count == 3 && cells.skipped == 0)
        let reference = try #require(cells.reference)
        #expect(abs(abs(reference.z) - 1) < 1e-9)
        let values = (0..<cells.count).compactMap { CellQuality.values(of: $0, in: cells, positions: model.positions) }
        #expect(values.count == 3)
        // Every cell faces the reference: positive areas 1 + 0.5 + 2.
        #expect(values.allSatisfy { $0.size > 0 })
        #expect(abs(values.reduce(0) { $0 + $1.size } - 3.5) < 1e-6)
        let quad = try #require(values.first { abs($0.size - 1) < 1e-6 && $0.skewness < 1e-6 })
        #expect(abs(quad.aspectRatio - 1) < 1e-6 && abs(quad.scaledJacobian - 1) < 1e-6)
        // Every triangle points at its cell; the quadrilateral's two share one.
        let shared = (0..<model.triangleCount).map { cells.triangleCells[$0] }
        #expect(Set(shared).count == 3 && shared.count == 4)
    }
}
