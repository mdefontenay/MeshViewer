import Foundation
@testable import MeshCore

/// Small test files written on the fly, so the repository holds no binary fixtures.
enum Fixtures {
    static let directory: URL = {
        let url = FileManager.default.temporaryDirectory.appending(path: "MeshCoreTests-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static func write(_ name: String, _ data: Data) throws -> URL {
        let url = directory.appending(path: name)
        try data.write(to: url)
        return url
    }

    static func write(_ name: String, _ text: String) throws -> URL {
        try write(name, Data(text.utf8))
    }

    // MARK: Cube (unit cube from `offset` to `offset + 1`)

    static let cubeCorners: [SIMD3<Double>] = [
        [0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0],
        [0, 0, 1], [1, 0, 1], [1, 1, 1], [0, 1, 1],
    ]
    /// Quads, counter-clockwise seen from outside.
    static let cubeQuads: [[Int]] = [
        [0, 3, 2, 1], [4, 5, 6, 7], // bottom, top
        [0, 1, 5, 4], [2, 3, 7, 6], // front, back
        [1, 2, 6, 5], [3, 0, 4, 7], // right, left
    ]
    static var cubeTriangles: [[Int]] {
        cubeQuads.flatMap { q in [[q[0], q[1], q[2]], [q[0], q[2], q[3]]] }
    }

    static func binarySTL(triangles: [[SIMD3<Float>]], header: String = "binary") -> Data {
        var data = Data(header.utf8.prefix(80))
        data.append(Data(count: 80 - data.count))
        data.appendLE(UInt32(triangles.count))
        for t in triangles {
            for _ in 0..<3 { data.appendLE(Float(0).bitPattern) } // normal: ignored
            for p in t { for c in 0..<3 { data.appendLE(p[c].bitPattern) } }
            data.appendLE(UInt16(0))
        }
        return data
    }

    static func cubeSTL(offset: SIMD3<Double> = .zero) -> Data {
        binarySTL(triangles: cubeTriangles.map { $0.map { SIMD3<Float>(cubeCorners[$0] + offset) } })
    }

    static func asciiSTL(solids: [(name: String, triangles: [[SIMD3<Double>]])]) -> String {
        var text = ""
        for solid in solids {
            text += "solid \(solid.name)\n"
            for t in solid.triangles {
                text += "  facet normal 0 0 0\n    outer loop\n"
                for p in t { text += "      vertex \(p.x) \(p.y) \(p.z)\n" }
                text += "    endloop\n  endfacet\n"
            }
            text += "endsolid \(solid.name)\n"
        }
        return text
    }

    static func plyCube(format: String, coordinateType: String = "float") -> Data {
        var header = """
            ply
            format \(format) 1.0
            comment made by the tests
            element vertex 8
            property \(coordinateType) x
            property \(coordinateType) y
            property \(coordinateType) z
            property uchar red
            element face 6
            property list uchar int vertex_indices
            property float quality
            end_header

            """
        if format == "ascii" {
            for p in cubeCorners { header += "\(p.x) \(p.y) \(p.z) 255\n" }
            for q in cubeQuads { header += "4 \(q.map(String.init).joined(separator: " ")) 0.5\n" }
            return Data(header.utf8)
        }
        let big = format == "binary_big_endian"
        var data = Data(header.utf8)
        for p in cubeCorners {
            for c in 0..<3 {
                if coordinateType == "double" {
                    data.append(p[c].bitPattern, bigEndian: big)
                } else {
                    data.append(Float(p[c]).bitPattern, bigEndian: big)
                }
            }
            data.append(UInt8(255))
        }
        for q in cubeQuads {
            data.append(UInt8(4))
            for i in q { data.append(UInt32(i), bigEndian: big) }
            data.append(Float(0.5).bitPattern, bigEndian: big)
        }
        return data
    }
}

extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    mutating func append<T: FixedWidthInteger>(_ value: T, bigEndian: Bool) {
        Swift.withUnsafeBytes(of: bigEndian ? value.bigEndian : value.littleEndian) { append(contentsOf: $0) }
    }
}
