import Foundation
import simd
import Testing
@testable import MeshCore

/// DXF drawings written by the tests.
struct DXFReaderTests {
    /// Code/value pairs, written as DXF text.
    struct Drawing {
        var pairs: [(Int, String)] = []

        mutating func add(_ code: Int, _ value: Any) { pairs.append((code, "\(value)")) }

        mutating func entity(_ type: String, layer: String, _ values: [(Int, Any)]) {
            add(0, type)
            add(8, layer)
            for (code, value) in values { add(code, value) }
        }

        mutating func point(_ index: Int, _ p: SIMD3<Double>) {
            add(10 + index, p.x); add(20 + index, p.y); add(30 + index, p.z)
        }

        mutating func face(layer: String, _ corners: [SIMD3<Double>]) {
            add(0, "3DFACE"); add(8, layer)
            for k in 0..<4 { point(k, corners[min(k, corners.count - 1)]) }
        }

        func text(lineEnd: String = "\n") -> String {
            pairs.map { String(format: "%3d", $0.0) + lineEnd + $0.1 + lineEnd }.joined()
        }
    }

    /// Wraps entities in a minimal file: header, layer table, blocks, entities.
    static func file(units: Int? = 4, layers: [(name: String, color: Int, flags: Int)] = [],
                     blocks: (inout Drawing) -> Void = { _ in }, entities: (inout Drawing) -> Void) -> Drawing {
        var d = Drawing()
        d.add(999, "Written by DXFReaderTests")
        d.add(0, "SECTION"); d.add(2, "HEADER")
        if let units { d.add(9, "$INSUNITS"); d.add(70, units) }
        d.add(9, "$ACADVER"); d.add(1, "AC1015")
        d.add(0, "ENDSEC")
        d.add(0, "SECTION"); d.add(2, "TABLES")
        d.add(0, "TABLE"); d.add(2, "LAYER"); d.add(70, layers.count)
        for layer in layers {
            d.add(0, "LAYER"); d.add(2, layer.name); d.add(70, layer.flags); d.add(62, layer.color); d.add(6, "CONTINUOUS")
        }
        d.add(0, "ENDTAB"); d.add(0, "ENDSEC")
        d.add(0, "SECTION"); d.add(2, "BLOCKS")
        blocks(&d)
        d.add(0, "ENDSEC")
        d.add(0, "SECTION"); d.add(2, "ENTITIES")
        entities(&d)
        d.add(0, "ENDSEC")
        d.add(0, "SECTION"); d.add(2, "OBJECTS"); d.add(0, "DICTIONARY"); d.add(5, "C"); d.add(0, "ENDSEC")
        d.add(0, "EOF")
        return d
    }

    /// The drawing of the request: 3DFACEs on one layer, a polyface mesh on another, a block
    /// inserted twice (once directly, once inside another block), splines and text to skip,
    /// a layer that's off and one that's frozen.
    static var tiny: Drawing {
        file(layers: [("Faces", 1, 0), ("Poly", 5, 0), ("Lines", -3, 0), ("Frozen", 7, 1)]) { d in
            d.add(0, "BLOCK"); d.add(8, "0"); d.add(2, "Peg"); d.add(70, 0); d.point(0, SIMD3(1, 0, 0))
            d.face(layer: "0", [SIMD3(1, 0, 0), SIMD3(2, 0, 0), SIMD3(1, 1, 0)])
            d.entity("LINE", layer: "Pegs", [(10, 1), (20, 0), (30, 0), (11, 1), (21, 0), (31, 1)])
            d.add(0, "ENDBLK"); d.add(8, "0")
            d.add(0, "BLOCK"); d.add(8, "0"); d.add(2, "Pair"); d.add(70, 0); d.point(0, .zero)
            d.entity("INSERT", layer: "0", [(2, "PEG"), (10, 1), (20, 0), (30, 0)])
            d.add(0, "ENDBLK")
        } entities: { d in
            d.face(layer: "Faces", [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(1, 1, 0), SIMD3(0, 1, 0)])
            d.face(layer: "faces", [SIMD3(2, 0, 0), SIMD3(3, 0, 0), SIMD3(2, 1, 0)])
            // A tetrahedron as a polyface mesh: 4 position vertices, then 4 face records.
            d.entity("POLYLINE", layer: "Poly", [(66, 1), (10, 0), (20, 0), (30, 0), (70, 64), (71, 4), (72, 4)])
            for p in [SIMD3<Double>(0, 0, 5), SIMD3(1, 0, 5), SIMD3(0, 1, 5), SIMD3(0, 0, 6)] {
                d.entity("VERTEX", layer: "Poly", [(10, p.x), (20, p.y), (30, p.z), (70, 192)])
            }
            for f in [[1, 3, 2], [1, 2, -4], [2, 3, 4], [1, 4, 3]] {
                d.entity("VERTEX", layer: "Poly", [(10, 0), (20, 0), (30, 0), (70, 128), (71, f[0]), (72, f[1]), (73, f[2])])
            }
            d.entity("SEQEND", layer: "Poly", [])
            d.entity("LINE", layer: "Lines", [(10, 0), (20, 0), (30, 0), (11, 10), (21, 0), (31, 0)])
            d.entity("LWPOLYLINE", layer: "Frozen", [(90, 4), (70, 1), (10, 0), (20, 0), (10, 1), (20, 0), (10, 1), (20, 1), (10, 0), (20, 1)])
            // Peg at (10, 0, 0), turned 90° and twice as big; Pair (holding a Peg) at (0, 20, 0).
            d.entity("INSERT", layer: "Faces", [(2, "Peg"), (10, 10), (20, 0), (30, 0), (41, 2), (42, 2), (43, 2), (50, 90)])
            d.entity("INSERT", layer: "Poly", [(2, "Pair"), (10, 0), (20, 20), (30, 0)])
            for _ in 0..<2 {
                d.entity("SPLINE", layer: "Faces", [(70, 8), (71, 3), (72, 0), (73, 0), (74, 0)])
            }
            d.entity("TEXT", layer: "Faces", [(10, 0), (20, 0), (30, 0), (40, 1), (1, "Hello")])
            d.entity("CIRCLE", layer: "Faces", [(10, 0), (20, 0), (30, 0), (40, 1), (67, 1)]) // paper space: not counted
        }
    }

    private func fileBounds(_ model: MeshModel, _ part: Int) -> BoundingBox {
        let b = model.parts[part].bounds
        return BoundingBox(min: b.min + model.origin, max: b.max + model.origin)
    }

    private func expectClose(_ a: SIMD3<Double>, _ b: SIMD3<Double>, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(simd_distance(a, b) < 1e-4, "\(a) ≠ \(b)", sourceLocation: sourceLocation)
    }

    /// Curves are cut into segments: bounds can be short of the true extreme by the tolerance.
    private func expectNear(_ a: SIMD3<Double>, _ b: SIMD3<Double>, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(simd_distance(a, b) < 5e-3, "\(a) ≠ \(b)", sourceLocation: sourceLocation)
    }

    @Test(arguments: ["\n", "\r\n"])
    func tinyDrawing(lineEnd: String) throws {
        let url = try Fixtures.write("tiny\(lineEnd.utf8.count).dxf", Self.tiny.text(lineEnd: lineEnd))
        let model = try MeshFileReader.read(url)
        #expect(model.parts.map(\.name) == ["Faces", "Poly", "Lines", "Frozen", "Pegs"])
        #expect(model.parts.map(\.triangleCount) == [3 + 1, 4 + 1, 0, 0, 0])
        #expect(model.parts.map(\.lineCount) == [0, 0, 1, 4, 2])
        #expect(model.parts.map(\.startsHidden) == [false, false, true, true, false])
        #expect(model.parts[0].fileColor == SIMD3(1, 0, 0))
        #expect(model.parts[1].fileColor == SIMD3(0, 0, 1))
        #expect(model.parts[2].fileColor == SIMD3(0, 1, 0)) // off: the color is negative
        #expect(model.parts[3].fileColor == nil) // 7, white or black: the palette's
        #expect(model.triangleCount == 9)
        #expect(model.lineCount == 7)
        #expect(model.details == FileDetails(unit: .millimeter, skipped: [.init(type: "SPLINE", count: 2), .init(type: "TEXT", count: 1)]))

        // The Peg placed at (10, 0, 0), turned and scaled: its corners at (10,0,0), (10,2,0), (8,0,0).
        let faces = fileBounds(model, 0)
        expectClose(faces.min, SIMD3(0, 0, 0))
        expectClose(faces.max, SIMD3(10, 2, 0))
        // The nested Peg: Pair at (0, 20, 0) holds a Peg at (1, 0, 0), whose base is (1, 0, 0).
        let poly = fileBounds(model, 1)
        expectClose(poly.min, SIMD3(0, 0, 0))
        expectClose(poly.max, SIMD3(2, 21, 6))
        let pegs = fileBounds(model, 4)
        expectClose(pegs.min, SIMD3(1, 0, 0))
        expectClose(pegs.max, SIMD3(10, 20, 2))
        expectClose(fileBounds(model, 3).max, SIMD3(1, 1, 0))
    }

    @Test func otherEntities() throws {
        let d = Self.file(units: nil) { _ in } entities: { d in
            // MESH: 4 vertices, one quad face → 2 triangles.
            d.entity("MESH", layer: "Mesh", [(100, "AcDbSubDMesh"), (71, 2), (72, 0), (91, 0), (92, 4),
                                             (10, 0), (20, 0), (30, 0), (10, 1), (20, 0), (30, 0),
                                             (10, 1), (20, 1), (30, 0), (10, 0), (20, 1), (30, 0),
                                             (93, 5), (90, 4), (90, 0), (90, 1), (90, 2), (90, 3), (94, 0), (95, 0), (90, 0)])
            // SOLID: corners 1 2 4 3 around → 2 triangles.
            d.entity("SOLID", layer: "Solid", [(10, 0), (20, 0), (30, 0), (11, 1), (21, 0), (31, 0),
                                               (12, 0), (22, 1), (32, 0), (13, 1), (23, 1), (33, 0)])
            // A 3 × 2 polygon mesh → 2 × 1 quads → 4 triangles.
            d.entity("POLYLINE", layer: "Grid", [(66, 1), (70, 16), (71, 3), (72, 2)])
            for i in 0..<3 {
                for j in 0..<2 { d.entity("VERTEX", layer: "Grid", [(10, i), (20, j), (30, 0), (70, 64)]) }
            }
            d.entity("SEQEND", layer: "Grid", [])
            // A closed 3D polyline of 3 vertices → 3 segments.
            d.entity("POLYLINE", layer: "Wire", [(66, 1), (70, 9)])
            for p in [SIMD3<Double>(0, 0, 0), SIMD3(1, 0, 1), SIMD3(0, 1, 2)] {
                d.entity("VERTEX", layer: "Wire", [(10, p.x), (20, p.y), (30, p.z), (70, 32)])
            }
            d.entity("SEQEND", layer: "Wire", [])
            // A half circle from (0, 0) to (2, 0) counterclockwise (bulge 1), at elevation 3.
            d.entity("LWPOLYLINE", layer: "Arc", [(90, 2), (70, 0), (38, 3), (10, 0), (20, 0), (42, 1), (10, 2), (20, 0)])
            // A block that doesn't exist.
            d.entity("INSERT", layer: "Arc", [(2, "Nowhere"), (10, 0), (20, 0), (30, 0)])
        }
        let model = try DXFReader.read(MappedFile(url: try Fixtures.write("other.dxf", d.text())), cornerOrigin: false)
        #expect(model.parts.map(\.name) == ["Mesh", "Solid", "Grid", "Wire", "Arc"])
        #expect(model.parts.map(\.triangleCount) == [2, 2, 4, 0, 0])
        #expect(model.parts.map(\.lineCount) == [0, 0, 0, 3, 18])
        #expect(model.details == FileDetails(unit: nil, skipped: [.init(type: "INSERT", count: 1)]))
        let arc = fileBounds(model, 4)
        expectClose(arc.min, SIMD3(0, -1, 3))
        expectClose(arc.max, SIMD3(2, 0, 3))
    }

    /// No unit in the header: a note naming exactly one unit gives it; two, or none, give nothing;
    /// the header wins; abbreviations and words inside other words ("diameter") don't count.
    @Test(arguments: [
        (nil, ["ALL DIMENSIONS IN INCHES"], LengthUnit?.some(.inch)),
        (nil, ["Dimensions in millimeters", "Millimeter"], .some(.millimeter)),
        (nil, ["inches", "millimeters"], nil),
        (nil, ["DIAMETER 5 MM, IN"], nil),
        (4, ["ALL DIMENSIONS IN INCHES"], .some(.millimeter)),
    ] as [(Int?, [String], LengthUnit?)])
    func unitFromNotes(header: Int?, notes: [String], expected: LengthUnit?) throws {
        let d = Self.file(units: header) { _ in } entities: { d in
            d.entity("LINE", layer: "L", [(10, 0), (20, 0), (30, 0), (11, 1), (21, 0), (31, 0)])
            for note in notes { d.entity("TEXT", layer: "L", [(1, note)]) }
        }
        let model = try DXFReader.read(MappedFile(url: try Fixtures.write("notes-\(UUID().uuidString).dxf", d.text())), cornerOrigin: false)
        #expect(model.details?.unit == expected)
    }

    /// Every segment end of a part, in file coordinates.
    private func ends(_ model: MeshModel, part: Int) -> [SIMD3<Double>] {
        let range = model.lines!.partRanges[part]
        let nodes = model.lines!.nodes.pointer
        return (range.lowerBound * 2..<range.upperBound * 2).map { model.filePosition(ofNode: Int(nodes[$0])) }
    }

    private func curves(_ entities: (inout Drawing) -> Void, blocks: (inout Drawing) -> Void = { _ in }) throws -> MeshModel {
        let d = Self.file(blocks: blocks, entities: entities)
        return try DXFReader.read(MappedFile(url: try Fixtures.write("curves-\(UUID()).dxf", d.text())), cornerOrigin: false)
    }

    @Test func circleArcEllipse() throws {
        let model = try curves { d in
            d.entity("CIRCLE", layer: "Circle", [(10, 1), (20, 2), (30, 0), (40, 3)])
            // A quarter arc, and one that crosses 0° (350° → 10°).
            d.entity("ARC", layer: "Arc", [(10, 0), (20, 0), (30, 0), (40, 2), (50, 0), (51, 90)])
            d.entity("ARC", layer: "Wrap", [(10, 0), (20, 0), (30, 0), (40, 1), (50, 350), (51, 10)])
            // Ellipse: major axis 4 along y, minor 2; then its upper half only.
            d.entity("ELLIPSE", layer: "Ellipse", [(10, 0), (20, 0), (30, 0), (11, 0), (21, 4), (31, 0), (40, 0.5), (41, 0), (42, 2 * Double.pi)])
            d.entity("ELLIPSE", layer: "Half", [(10, 0), (20, 0), (30, 0), (11, 4), (21, 0), (31, 0), (40, 0.5), (41, 0), (42, Double.pi)])
            // A circle in a tilted plane (extrusion along x): it lies in x = 0.
            d.entity("CIRCLE", layer: "Tilted", [(10, 0), (20, 0), (30, 0), (40, 1), (210, 1), (220, 0), (230, 0)])
        }
        #expect(model.parts.map(\.name) == ["Circle", "Arc", "Wrap", "Ellipse", "Half", "Tilted"])
        for p in ends(model, part: 0) { #expect(abs(simd_distance(p, SIMD3(1, 2, 0)) - 3) < 1e-5) }
        #expect(model.parts[0].lineCount > 24)
        let circle = fileBounds(model, 0)
        expectNear(circle.min, SIMD3(-2, -1, 0)); expectNear(circle.max, SIMD3(4, 5, 0))
        let arc = fileBounds(model, 1)
        expectNear(arc.min, SIMD3(0, 0, 0)); expectNear(arc.max, SIMD3(2, 2, 0))
        let wrap = fileBounds(model, 2)
        expectNear(wrap.max, SIMD3(1, sin(10 * Double.pi / 180), 0)); #expect(abs(wrap.min.x - cos(10 * Double.pi / 180)) < 5e-3)
        let ellipse = fileBounds(model, 3)
        expectNear(ellipse.min, SIMD3(-2, -4, 0)); expectNear(ellipse.max, SIMD3(2, 4, 0))
        let half = fileBounds(model, 4) // from (4, 0) through (0, 2) to (-4, 0)
        expectNear(half.min, SIMD3(-4, 0, 0)); expectNear(half.max, SIMD3(4, 2, 0))
        let tilted = fileBounds(model, 5)
        #expect(abs(tilted.min.x) < 5e-3 && abs(tilted.max.x) < 5e-3)
        #expect(abs(tilted.max.y - 1) < 5e-3 && abs(tilted.max.z - 1) < 5e-3)
        #expect(model.details?.skipped.isEmpty == true)
    }

    /// The tolerance follows the drawing's size: a small circle beside a huge line isn't cut finer.
    @Test func toleranceFollowsDrawingSize() throws {
        func count(extent: Double) throws -> Int {
            let model = try curves { d in
                d.entity("CIRCLE", layer: "C", [(10, 0), (20, 0), (30, 0), (40, 1)])
                d.entity("LINE", layer: "L", [(10, 0), (20, 0), (30, 0), (11, extent), (21, 0), (31, 0)])
            }
            return model.parts[0].lineCount
        }
        let small = try count(extent: 2), large = try count(extent: 2000)
        #expect(small > large)
        #expect(large <= 5) // as coarse as it gets: a quarter turn per segment
    }

    /// An INSERT's non-uniform scale turns circles and arcs into ellipses; rotation and offset apply.
    @Test func curvesInBlocks() throws {
        let model = try curves { d in
            d.entity("INSERT", layer: "Out", [(2, "Round"), (10, 10), (20, 0), (30, 0), (41, 2), (42, 1), (43, 1)])
            d.entity("INSERT", layer: "Turned", [(2, "Round"), (10, 0), (20, 0), (30, 0), (41, 2), (42, 1), (43, 1), (50, 90)])
        } blocks: { d in
            d.add(0, "BLOCK"); d.add(8, "0"); d.add(2, "Round"); d.add(70, 0); d.point(0, .zero)
            d.entity("CIRCLE", layer: "0", [(10, 0), (20, 0), (30, 0), (40, 1)])
            d.add(0, "ENDBLK")
        }
        let out = fileBounds(model, 0)
        expectNear(out.min, SIMD3(8, -1, 0)); expectNear(out.max, SIMD3(12, 1, 0))
        let turned = fileBounds(model, 1)
        expectNear(turned.min, SIMD3(-1, -2, 0)); expectNear(turned.max, SIMD3(1, 2, 0))
        // Every point of the stretched circle is on the ellipse (x / 2)² + y² = 1.
        for p in ends(model, part: 0) { #expect(abs(pow((p.x - 10) / 2, 2) + p.y * p.y - 1) < 5e-3) }
    }

    @Test func splines() throws {
        let model = try curves { d in
            // Degree 2 Bézier: the middle of its polygon (0,0) (1,2) (2,0) is at height 1.
            d.entity("SPLINE", layer: "Bezier", [(70, 8), (71, 2), (72, 6), (73, 3), (40, 0), (40, 0), (40, 0), (40, 1), (40, 1), (40, 1),
                                                 (10, 0), (20, 0), (30, 0), (10, 1), (20, 2), (30, 0), (10, 2), (20, 0), (30, 0)])
            // Rational quarter circle of radius 5: weights 1, √2/2, 1.
            d.entity("SPLINE", layer: "Rational", [(70, 12), (71, 2), (72, 6), (73, 3), (40, 0), (40, 0), (40, 0), (40, 1), (40, 1), (40, 1),
                                                   (41, 1), (41, 0.5.squareRoot()), (41, 1),
                                                   (10, 5), (20, 0), (30, 0), (10, 5), (20, 5), (30, 0), (10, 0), (20, 5), (30, 0)])
            // Degree 3 with no knots in the file (clamped uniform), and degree 1 (the polygon itself).
            d.entity("SPLINE", layer: "Cubic", [(70, 8), (71, 3), (73, 5), (10, 0), (20, 0), (30, 0), (10, 1), (20, 3), (30, 0), (10, 2), (20, -3), (30, 0),
                                                (10, 3), (20, 3), (30, 0), (10, 4), (20, 0), (30, 0)])
            d.entity("SPLINE", layer: "Linear", [(70, 8), (71, 1), (72, 4), (73, 3), (40, 0), (40, 0), (40, 1), (40, 2),
                                                 (10, 0), (20, 0), (30, 0), (10, 1), (20, 1), (30, 0), (10, 2), (20, 0), (30, 0)])
            // Fit points only: the curve goes through them.
            d.entity("SPLINE", layer: "Fit", [(70, 1024), (71, 3), (74, 4), (11, 0), (21, 0), (31, 0), (11, 1), (21, 1), (31, 0),
                                              (11, 2), (21, 0), (31, 0), (11, 3), (21, 1), (31, 0)])
        }
        #expect(model.parts.map(\.name) == ["Bezier", "Rational", "Cubic", "Linear", "Fit"])
        let bezier = ends(model, part: 0)
        expectNear(bezier.first!, .zero); expectNear(bezier.last!, SIMD3(2, 0, 0))
        #expect(abs(fileBounds(model, 0).max.y - 1) < 5e-3) // the curve peaks at 1, not at the control point's 2
        for p in ends(model, part: 1) { #expect(abs(simd_length(p) - 5) < 5e-3) }
        expectNear(ends(model, part: 1).last!, SIMD3(0, 5, 0))
        let cubic = ends(model, part: 2)
        expectNear(cubic.first!, .zero); expectNear(cubic.last!, SIMD3(4, 0, 0))
        #expect(model.parts[3].lineCount == 2) // degree 1: one segment per span
        let fit = ends(model, part: 4)
        for target in [SIMD3<Double>(0, 0, 0), SIMD3(1, 1, 0), SIMD3(2, 0, 0), SIMD3(3, 1, 0)] {
            #expect(fit.contains { simd_distance($0, target) < 5e-3 })
        }
        #expect(model.details?.skipped.isEmpty == true)
    }

    @Test func splineWithoutPointsIsSkipped() throws {
        let d = Self.file { d in
            d.entity("LINE", layer: "A", [(10, 0), (20, 0), (30, 0), (11, 1), (21, 0), (31, 0)])
            d.entity("SPLINE", layer: "A", [(70, 8), (71, 3)])
            d.entity("SPLINE", layer: "A", [(70, 8), (71, 9), (10, 0), (20, 0), (30, 0), (10, 1), (20, 0), (30, 0)]) // degree 9
        }
        let model = try DXFReader.read(MappedFile(url: try Fixtures.write("nospline.dxf", d.text())), cornerOrigin: false)
        #expect(model.details?.skipped == [.init(type: "SPLINE", count: 2)])
    }

    /// Lines alone make a model too (no triangles).
    /// Coordinates count from the drawing's bottom left corner, whatever the file's origin.
    @Test func originIsTheBottomLeftCorner() throws {
        let d = Self.file { d in
            d.entity("LINE", layer: "A", [(10, 100), (20, 50), (30, 0), (11, 103), (21, 54), (31, 0)])
        }
        let model = try DXFReader.read(MappedFile(url: try Fixtures.write("corner.dxf", d.text())))
        #expect(model.fileBounds == BoundingBox(min: .zero, max: SIMD3(3, 4, 0)))
    }

    @Test func linesOnly() throws {
        let d = Self.file { d in
            d.entity("LINE", layer: "A", [(10, 0), (20, 0), (30, 0), (11, 3), (21, 4), (31, 0)])
            d.entity("LINE", layer: "Defpoints", [(10, 0), (20, 0), (30, 0), (11, 30), (21, 40), (31, 0)]) // never drawn
        }
        let model = try DXFReader.read(MappedFile(url: try Fixtures.write("lines.dxf", d.text())), cornerOrigin: false)
        #expect(model.triangleCount == 0)
        #expect(model.lineCount == 1)
        #expect(model.parts.count == 1)
        #expect(model.fileBounds == BoundingBox(min: .zero, max: SIMD3(3, 4, 0)))
    }

    // MARK: - Bad files

    @Test func binaryDXF() throws {
        let url = try Fixtures.write("binary.dxf", Data("AutoCAD Binary DXF\r\n\u{1a}\0".utf8) + Data(repeating: 0, count: 64))
        #expect(throws: MeshReadError.binaryDXF) { try MeshFileReader.read(url) }
    }

    @Test func dwgFile() throws {
        let url = try Fixtures.write("drawing.dxf", Data("AC1032".utf8) + Data(repeating: 0, count: 64))
        #expect(throws: MeshReadError.dwgFile) { try MeshFileReader.read(url) }
    }

    @Test func notDXF() throws {
        let url = try Fixtures.write("text.dxf", "Hello\nWorld\n")
        #expect { try MeshFileReader.read(url) } throws: { error in
            guard case MeshReadError.invalidDXF = error else { return false }
            return true
        }
    }

    @Test func badGroupCode() throws {
        let d = Self.file { d in d.entity("LINE", layer: "A", [(10, 0), (20, 0), (30, 0), (11, 1), (21, 0), (31, 0)]) }
        let url = try Fixtures.write("badcode.dxf", d.text().replacingOccurrences(of: " 11\n", with: "eleven\n"))
        #expect { try MeshFileReader.read(url) } throws: { error in
            guard case MeshReadError.invalidDXF(let detail) = error else { return false }
            return detail.contains("line ")
        }
    }

    @Test func badNumber() throws {
        let d = Self.file { d in d.entity("LINE", layer: "A", [(10, "x"), (20, 0), (30, 0), (11, 1), (21, 0), (31, 0)]) }
        #expect { try DXFReader.read(MappedFile(url: try Fixtures.write("badnumber.dxf", d.text()))) } throws: { error in
            guard case MeshReadError.invalidDXF(let detail) = error else { return false }
            return detail.contains("line ")
        }
    }

    @Test func polyfaceIndexOutOfRange() throws {
        let d = Self.file { d in
            d.entity("POLYLINE", layer: "P", [(66, 1), (70, 64), (71, 3), (72, 1)])
            for p in [SIMD3<Double>(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)] {
                d.entity("VERTEX", layer: "P", [(10, p.x), (20, p.y), (30, p.z), (70, 192)])
            }
            d.entity("VERTEX", layer: "P", [(10, 0), (20, 0), (30, 0), (70, 128), (71, 1), (72, 2), (73, 7)])
            d.entity("SEQEND", layer: "P", [])
        }
        #expect { try DXFReader.read(MappedFile(url: try Fixtures.write("polyface.dxf", d.text()))) } throws: { error in
            guard case MeshReadError.invalidDXF = error else { return false }
            return true
        }
    }

    @Test func nothingToDraw() throws {
        let d = Self.file { d in
            d.entity("SPLINE", layer: "A", [(70, 8)])
            d.entity("3DSOLID", layer: "A", [(1, "ACIS data")])
        }
        #expect(throws: MeshReadError.emptyDrawing(skipped: "3DSOLID 1, SPLINE 1")) {
            try DXFReader.read(MappedFile(url: try Fixtures.write("empty.dxf", d.text())), cornerOrigin: false)
        }
    }

    @Test func truncated() throws {
        let text = Self.tiny.text()
        let cut = text.prefix(text.count * 2 / 3)
        // Cut anywhere: an error or a partial drawing, never a crash.
        _ = try? DXFReader.read(MappedFile(url: try Fixtures.write("cut.dxf", String(cut))))
    }

    @Test func colorIndex() {
        #expect(DXFColors.aci(10) == SIMD3(1, 0, 0))
        #expect(DXFColors.aci(11) == SIMD3(1, 0.5, 0.5))
        #expect(DXFColors.aci(50) == SIMD3(1, 1, 0))
        #expect(DXFColors.aci(7) == nil)
        #expect(DXFColors.aci(256) == nil)
    }
}
