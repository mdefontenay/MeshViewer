import Foundation
import Testing
@testable import MeshCore

/// Gmsh files written by the tests, in formats 2.2 and 4.1, ASCII and binary.
struct GmshReaderTests {
    struct Element {
        var type: Int, dimension: Int, physical: Int, entity: Int
        var nodes: [Int]
    }

    struct Mesh {
        var nodes: [(tag: Int, p: SIMD3<Double>)] = []
        var elements: [Element] = []
        var names: [(dimension: Int, tag: Int, name: String)] = []

        func v22(binary: Bool) -> Data {
            var d = Data("$MeshFormat\n2.2 \(binary ? 1 : 0) 8\n".utf8)
            if binary { d.append(Int32(1), bigEndian: false); d.append(Data("\n".utf8)) }
            d.append(Data("$EndMeshFormat\n".utf8))
            d.append(physicalNames)
            d.append(Data("$Nodes\n\(nodes.count)\n".utf8))
            for n in nodes {
                if binary {
                    d.append(Int32(n.tag), bigEndian: false)
                    for c in 0..<3 { d.append(n.p[c].bitPattern, bigEndian: false) }
                } else {
                    d.append(Data("\(n.tag) \(n.p.x) \(n.p.y) \(n.p.z)\n".utf8))
                }
            }
            d.append(Data("\(binary ? "\n" : "")$EndNodes\n$Elements\n\(elements.count)\n".utf8))
            for (i, e) in elements.enumerated() {
                if binary {
                    for v in [e.type, 1, 2, i + 1, e.physical, e.entity] + e.nodes { d.append(Int32(v), bigEndian: false) }
                } else {
                    d.append(Data(([i + 1, e.type, 2, e.physical, e.entity] + e.nodes).map(String.init).joined(separator: " ").utf8))
                    d.append(Data("\n".utf8))
                }
            }
            d.append(Data("\(binary ? "\n" : "")$EndElements\n".utf8))
            return d
        }

        func v41(binary: Bool) -> Data {
            var d = Data("$MeshFormat\n4.1 \(binary ? 1 : 0) 8\n".utf8)
            func int(_ v: Int) { binary ? d.append(Int32(v), bigEndian: false) : d.append(Data("\(v) ".utf8)) }
            func size(_ v: Int) { binary ? d.append(UInt64(v), bigEndian: false) : d.append(Data("\(v) ".utf8)) }
            func double(_ v: Double) { binary ? d.append(v.bitPattern, bigEndian: false) : d.append(Data("\(v) ".utf8)) }
            func line() { if !binary { d.append(Data("\n".utf8)) } }
            if binary { d.append(Int32(1), bigEndian: false); d.append(Data("\n".utf8)) }
            d.append(Data("$EndMeshFormat\n".utf8))
            d.append(physicalNames)
            // Entities: the surfaces and volumes used, with their physical group.
            let entities = (2...3).map { dim in
                Array(Set(elements.filter { $0.dimension == dim }.map { [$0.entity, $0.physical] })).sorted { $0[0] < $1[0] }
            }
            d.append(Data("$Entities\n".utf8))
            size(0); size(0); size(entities[0].count); size(entities[1].count); line()
            for list in entities {
                for e in list {
                    int(e[0]); for _ in 0..<6 { double(0) }
                    if e[1] > 0 { size(1); int(e[1]) } else { size(0) }
                    size(0); line()
                }
            }
            d.append(Data("\(binary ? "\n" : "")$EndEntities\n$Nodes\n".utf8))
            size(1); size(nodes.count); size(nodes.map(\.tag).min()!); size(nodes.map(\.tag).max()!); line()
            int(3); int(1); int(0); size(nodes.count); line()
            for n in nodes { size(n.tag); line() }
            for n in nodes { double(n.p.x); double(n.p.y); double(n.p.z); line() }
            d.append(Data("\(binary ? "\n" : "")$EndNodes\n$Elements\n".utf8))
            var blocks: [[Int]: [Element]] = [:]
            for e in elements { blocks[[e.dimension, e.entity, e.type], default: []].append(e) }
            size(blocks.count); size(elements.count); size(1); size(elements.count); line()
            var tag = 1
            for key in blocks.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
                int(key[0]); int(key[1]); int(key[2]); size(blocks[key]!.count); line()
                for e in blocks[key]! {
                    size(tag); tag += 1
                    for n in e.nodes { size(n) }
                    line()
                }
            }
            d.append(Data("\(binary ? "\n" : "")$EndElements\n".utf8))
            return d
        }

        private var physicalNames: Data {
            guard !names.isEmpty else { return Data() }
            return Data(("$PhysicalNames\n\(names.count)\n" + names.map { "\($0.dimension) \($0.tag) \"\($0.name)\"\n" }.joined()
                + "$EndPhysicalNames\n").utf8)
        }
    }

    /// The unit cube: sides as 4 quads ("Walls"), top and bottom as 4 triangles ("Ends"), one
    /// hexahedron ("Fluid"), a point and a line. Node tags 101…108, listed backwards (not dense in order).
    static func cube(physical: Bool = true) -> Mesh {
        var mesh = Mesh()
        mesh.nodes = (0..<8).reversed().map { (101 + $0, Fixtures.cubeCorners[$0]) }
        func tags(_ corners: [Int]) -> [Int] { corners.map { 101 + $0 } }
        mesh.elements.append(Element(type: 15, dimension: 0, physical: 0, entity: 1, nodes: [101]))
        mesh.elements.append(Element(type: 1, dimension: 1, physical: 0, entity: 1, nodes: [101, 102]))
        for q in Fixtures.cubeQuads[2...] {
            mesh.elements.append(Element(type: 3, dimension: 2, physical: physical ? 1 : 0, entity: 5, nodes: tags(q)))
        }
        for q in Fixtures.cubeQuads[..<2] {
            for t in [[q[0], q[1], q[2]], [q[0], q[2], q[3]]] {
                mesh.elements.append(Element(type: 2, dimension: 2, physical: physical ? 2 : 0, entity: 7, nodes: tags(t)))
            }
        }
        mesh.elements.append(Element(type: 5, dimension: 3, physical: physical ? 3 : 0, entity: 1, nodes: tags(Array(0..<8))))
        if physical { mesh.names = [(2, 1, "Walls"), (2, 2, "Ends"), (3, 3, "Fluid")] }
        return mesh
    }

    static func check(_ model: MeshModel, names: [String] = ["Walls", "Ends"]) {
        #expect(model.parts.map(\.name) == names)
        #expect(model.parts.map(\.triangleCount) == [8, 4])
        #expect(model.volumeInfo == VolumeMeshInfo(formatName: "Gmsh", nodeCount: 8, cellCount: 1, boundaryFaceCount: 8))
        #expect(model.fileBounds == BoundingBox(min: .zero, max: SIMD3(repeating: 1)))
        #expect(abs(MSHTestSupport.signedVolume(model) - 1) < 1e-6)
    }

    @Test(arguments: [false, true])
    func version22(binary: Bool) throws {
        let url = try Fixtures.write("gmsh22-\(binary).msh", Self.cube().v22(binary: binary))
        Self.check(try MeshFileReader.read(url))
    }

    @Test(arguments: [false, true])
    func version41(binary: Bool) throws {
        let url = try Fixtures.write("gmsh41-\(binary).msh", Self.cube().v41(binary: binary))
        Self.check(try MeshFileReader.read(url))
    }

    @Test(arguments: [false, true])
    func withoutPhysicalGroupsTheSurfacesAreParts(version4: Bool) throws {
        let mesh = Self.cube(physical: false)
        let url = try Fixtures.write("gmsh-entities-\(version4).msh", version4 ? mesh.v41(binary: false) : mesh.v22(binary: false))
        Self.check(try MeshFileReader.read(url), names: ["Surface 5", "Surface 7"])
    }

    @Test func higherOrderUsesCorners() throws {
        var mesh = Self.cube()
        var next = 200
        for i in mesh.elements.indices where mesh.elements[i].type == 2 {
            let corners = mesh.elements[i].nodes
            let p = corners.map { tag in mesh.nodes.first { $0.tag == tag }!.p }
            for (a, b) in [(0, 1), (1, 2), (2, 0)] {
                mesh.nodes.append((next, (p[a] + p[b]) / 2))
                mesh.elements[i].nodes.append(next)
                next += 1
            }
            mesh.elements[i].type = 9 // 6-node triangle
        }
        for binary in [false, true] {
            let url = try Fixtures.write("gmsh-order2-\(binary).msh", mesh.v41(binary: binary))
            let model = try MeshFileReader.read(url)
            #expect(model.parts.map(\.triangleCount) == [8, 4])
            #expect(model.nodeCount == 8)
        }
    }

    // MARK: Volume elements only

    /// A 2 × 1 × 1 box of two cubes, each cut into `shape` cells ("hex", "prism", "pyramid", "tet").
    static func box(_ shape: String) -> Mesh {
        var mesh = Mesh()
        func node(_ i: Int, _ j: Int, _ k: Int) -> Int { 1 + i + 3 * (j + 2 * k) }
        for k in 0..<2 { for j in 0..<2 { for i in 0..<3 { mesh.nodes.append((node(i, j, k), SIMD3(Double(i), Double(j), Double(k)))) } } }
        for cx in 0..<2 {
            let c = Fixtures.cubeCorners.map { node(cx + Int($0.x), Int($0.y), Int($0.z)) }
            let cells: [(Int, [Int])]
            switch shape {
            case "hex": cells = [(5, c)]
            case "prism": cells = [(6, [c[0], c[1], c[2], c[4], c[5], c[6]]), (6, [c[0], c[2], c[3], c[4], c[6], c[7]])]
            case "pyramid":
                let center = 100 + cx
                mesh.nodes.append((center, SIMD3(Double(cx) + 0.5, 0.5, 0.5)))
                cells = Fixtures.cubeQuads.map { q in (7, q.reversed().map { c[$0] } + [center]) }
            default:
                cells = [[0, 1, 2, 6], [0, 2, 3, 6], [0, 3, 7, 6], [0, 7, 4, 6], [0, 4, 5, 6], [0, 5, 1, 6]].map { (4, $0.map { c[$0] }) }
            }
            for (type, nodes) in cells {
                mesh.elements.append(Element(type: type, dimension: 3, physical: 4, entity: 1, nodes: nodes))
            }
        }
        mesh.names = [(3, 4, "Fluid")]
        return mesh
    }

    @Test(arguments: ["hex", "prism", "pyramid", "tet"])
    func outerFacesOfVolumeElements(_ shape: String) throws {
        let mesh = Self.box(shape)
        for (i, data) in [mesh.v22(binary: false), mesh.v22(binary: true), mesh.v41(binary: false), mesh.v41(binary: true)].enumerated() {
            let url = try Fixtures.write("gmsh-box-\(shape)-\(i).msh", data)
            let model = try MeshFileReader.read(url)
            #expect(model.parts.map(\.name) == ["Fluid"], "\(shape) \(i)")
            #expect(model.triangleCount == 20, "\(shape) \(i)")
            #expect(abs(MSHTestSupport.signedVolume(model) - 2) < 1e-6, "\(shape) \(i): normals point out")
            #expect(model.volumeInfo?.cellCount == mesh.elements.count)
        }
    }

    // MARK: Errors

    @Test func otherVersionsAreNamed() throws {
        let url = try Fixtures.write("gmsh40.msh", "$MeshFormat\n4.0 0 8\n$EndMeshFormat\n")
        #expect(throws: MeshReadError.gmshVersion("4.0")) { try MeshFileReader.read(url) }
    }

    @Test func missingNode() throws {
        var mesh = Self.cube()
        mesh.elements[2].nodes[0] = 999
        let url = try Fixtures.write("gmsh-missing-node.msh", mesh.v41(binary: false))
        #expect(throws: MeshReadError.invalidGmsh(String(localized: "an element uses node 999, which the file doesn’t define."))) {
            try MeshFileReader.read(url)
        }
    }

    @Test func unknownElementType() throws {
        var mesh = Self.cube()
        mesh.elements[2].type = 77
        let url = try Fixtures.write("gmsh-type.msh", mesh.v22(binary: false))
        #expect(throws: MeshReadError.self) { try MeshFileReader.read(url) }
    }

    @Test func truncated() throws {
        let data = Self.cube().v41(binary: true)
        let url = try Fixtures.write("gmsh-truncated.msh", data.prefix(data.count - 60))
        #expect(throws: MeshReadError.self) { try MeshFileReader.read(url) }
    }
}
