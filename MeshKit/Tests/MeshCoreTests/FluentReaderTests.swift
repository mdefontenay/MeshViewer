import Foundation
import simd
import Testing
@testable import MeshCore

/// Fluent `.msh` files written by the tests: a 2 × 1 × 1 box of two hexahedra (12 nodes, so node
/// numbers a, b, c are hexadecimal), with an interior face, 8 wall quads, an inlet of 2 triangles
/// and an outlet written as a polygon.
struct FluentReaderTests {
    static func node(_ i: Int, _ j: Int, _ k: Int) -> Int { 1 + i + 3 * (j + 2 * k) }

    static var nodes: [SIMD3<Double>] {
        var out: [SIMD3<Double>] = []
        for k in 0..<2 { for j in 0..<2 { for i in 0..<3 { out.append(SIMD3(Double(i), Double(j), Double(k))) } } }
        return out
    }

    /// Faces of cell `cx` (0 or 1), counter-clockwise from outside, from the cube fixture.
    static func quad(_ cx: Int, _ q: Int) -> [Int] {
        Fixtures.cubeQuads[q].map { m in
            let c = Fixtures.cubeCorners[m]
            return node(cx + Int(c.x), Int(c.y), Int(c.z))
        }
    }

    /// (zone, bc type, face type, faces as (nodes, c0, c1)). Fluent writes a face's nodes so that
    /// their normal points to c0: boundary faces are written reversed (inward).
    static func zones(wallType: Int) -> [(zone: Int, bc: Int, type: Int, faces: [([Int], Int, Int)])] {
        let walls = (0..<2).flatMap { cx in (0..<4).map { q in (Array(quad(cx, q).reversed()), cx + 1, 0) } }
        let left = quad(0, 5).reversed() as [Int], right = Array(quad(1, 4).reversed())
        return [
            (2, 0x2, 4, [(quad(0, 4), 1, 2)]),
            (3, 0x3, wallType, walls),
            (4, 0x4, 3, [([left[0], left[1], left[2]], 1, 0), ([left[0], left[2], left[3]], 1, 0)]),
            (5, 0x5, 5, [(right, 2, 0)]),
        ]
    }

    static let names = "(45 (1 fluid fluid)())\n(45 (2 interior default-interior)())\n(45 (3 wall walls)())\n(45 (4 velocity-inlet inlet)())\n(45 (5 pressure-outlet outlet)())\n"

    static func ascii(wallType: Int = 4) -> String {
        var s = "(0 \"A comment (with parentheses) and a ) quote\")\n(1 \"header\")\n(2 3)\n"
        s += "(10 (0 1 c 0 3))\n(10 (1 1 c 1 3)(\n"
        for p in nodes { s += "\(p.x) \(p.y) \(p.z)\n" }
        s += "))\n(12 (0 1 2 0))\n(12 (1 1 2 1 4))\n(13 (0 1 c 0))\n"
        var first = 1
        for z in zones(wallType: wallType) {
            s += "(13 (\(hex(z.zone)) \(hex(first)) \(hex(first + z.faces.count - 1)) \(hex(z.bc)) \(z.type))(\n"
            for f in z.faces {
                let count = z.type == 0 || z.type == 5 ? "\(hex(f.0.count)) " : ""
                s += count + (f.0 + [f.1, f.2]).map(hex).joined(separator: " ") + "\n"
            }
            s += "))\n"
            first += z.faces.count
        }
        return s + names
    }

    static func binary(double: Bool = true, wallType: Int = 4) -> Data {
        var d = Data("(0 \"binary\")\n(2 3)\n(10 (0 1 c 0 3))\n".utf8)
        let tag = double ? "30" : "20"
        d.append(Data("(\(tag)10 (1 1 c 1 3)(".utf8))
        for p in nodes {
            for c in 0..<3 {
                if double { d.append(p[c].bitPattern, bigEndian: false) } else { d.append(Float(p[c]).bitPattern, bigEndian: false) }
            }
        }
        d.append(Data(")End of Binary Section \(tag)10)\n(12 (1 1 2 1 4))\n".utf8))
        var first = 1
        for z in zones(wallType: wallType) {
            d.append(Data("(\(tag)13 (\(hex(z.zone)) \(hex(first)) \(hex(first + z.faces.count - 1)) \(hex(z.bc)) \(z.type))(".utf8))
            for f in z.faces {
                if z.type == 0 || z.type == 5 { d.append(Int32(f.0.count), bigEndian: false) }
                for v in f.0 + [f.1, f.2] { d.append(Int32(v), bigEndian: false) }
            }
            d.append(Data(")End of Binary Section \(tag)13)\n".utf8))
            first += z.faces.count
        }
        d.append(Data(names.utf8))
        return d
    }

    static func hex(_ v: Int) -> String { String(v, radix: 16) }

    static func check(_ model: MeshModel) {
        #expect(model.parts.map(\.name) == ["walls", "inlet", "outlet"])
        #expect(model.parts.map(\.triangleCount) == [16, 2, 2])
        #expect(model.volumeInfo == VolumeMeshInfo(formatName: "Fluent", nodeCount: 12, cellCount: 2, boundaryFaceCount: 11))
        #expect(model.fileBounds == BoundingBox(min: .zero, max: SIMD3(2, 1, 1)))
        #expect(abs(MSHTestSupport.signedVolume(model) - 2) < 1e-6, "normals point out of the domain")
    }

    @Test(arguments: [4, 0, 5])
    func asciiBox(wallType: Int) throws {
        let url = try Fixtures.write("fluent-ascii-\(wallType).msh", Self.ascii(wallType: wallType))
        Self.check(try MeshFileReader.read(url))
    }

    @Test(arguments: [true, false])
    func binaryBox(double: Bool) throws {
        let url = try Fixtures.write("fluent-binary-\(double).msh", Self.binary(double: double))
        Self.check(try MeshFileReader.read(url))
    }

    @Test func binaryPolygonalWalls() throws {
        let url = try Fixtures.write("fluent-binary-poly.msh", Self.binary(wallType: 5))
        Self.check(try MeshFileReader.read(url))
    }

    @Test func caseFileWithoutMesh() throws {
        let url = try Fixtures.write("case.msh", "(0 \"case\")\n(37 (\n(time-step 1)\n(name \"a (b)\")))\n")
        #expect(throws: MeshReadError.fluentCaseFile) { try MeshFileReader.read(url) }
    }

    @Test func dataFile() throws {
        let url = try Fixtures.write("data.msh", "(0 \"data\")\n(300 (1 2 1 0 0 1 2)(\n1.0\n2.0\n))\n")
        #expect(throws: MeshReadError.fluentDataFile) { try MeshFileReader.read(url) }
    }

    /// 2D: the cells are drawn flat, fanned from their centers; the edges are the faces, and the
    /// boundary edges are drawn as lines, one part per boundary zone.
    @Test func twoDimensional() throws {
        let url = try Fixtures.write("flat.msh", "(2 2)\n(10 (1 1 3 1 2)(\n0 0\n1 0\n0 1\n))\n(12 (7 1 1 1 1))\n(13 (3 1 3 3 2)(\n1 2 1 0\n2 3 1 0\n3 1 1 0\n))\n(45 (7 fluid air)())\n")
        let model = try MeshFileReader.read(url)
        #expect(model.parts.map(\.name) == ["air", "Zone 3"])
        #expect(model.parts.map(\.triangleCount) == [3, 0])
        #expect(model.parts.map(\.lineCount) == [0, 3])
        #expect(model.lines?.partRanges == [0..<0, 0..<3])
        #expect(model.triangleCount == 3)
        #expect(model.volumeInfo == VolumeMeshInfo(formatName: "Fluent", nodeCount: 3, cellCount: 1, boundaryFaceCount: 3))
        #expect(model.fileBounds == BoundingBox(min: .zero, max: SIMD3(1, 1, 0)))
    }

    @Test func nodeOutOfRange() throws {
        let url = try Fixtures.write("fluent-bad-node.msh", "(10 (1 1 3 1 3)(\n0 0 0\n1 0 0\n0 1 0\n))\n(13 (3 1 1 3 3)(\n1 2 1f 1 0\n))\n")
        #expect(throws: MeshReadError.vertexIndexOutOfRange(index: 0x1f, vertexCount: 3)) { try MeshFileReader.read(url) }
    }

    @Test func truncatedBinary() throws {
        let data = Self.binary()
        let url = try Fixtures.write("fluent-truncated.msh", data.prefix(data.count / 2))
        #expect(throws: MeshReadError.self) { try MeshFileReader.read(url) }
    }

    @Test func notAMesh() throws {
        let url = try Fixtures.write("text.msh", "Hello\n")
        #expect(throws: MeshReadError.unknownMSH) { try MeshFileReader.read(url) }
    }
}

enum MSHTestSupport {
    /// Volume enclosed by the surface (positive when the normals point out).
    static func signedVolume(_ model: MeshModel) -> Double {
        let p = model.positions.pointer, nodes = model.vertexNodes.pointer, indices = model.indices.pointer
        func point(_ v: UInt32) -> SIMD3<Double> {
            let n = Int(nodes[Int(v)]) * 3
            return SIMD3(Double(p[n]), Double(p[n + 1]), Double(p[n + 2]))
        }
        var volume = 0.0
        for t in 0..<model.triangleCount {
            let a = point(indices[t * 3]), b = point(indices[t * 3 + 1]), c = point(indices[t * 3 + 2])
            volume += simd_dot(a, simd_cross(b, c)) / 6
        }
        return volume
    }
}
