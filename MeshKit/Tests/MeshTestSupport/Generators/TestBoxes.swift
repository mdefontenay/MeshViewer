import Foundation
import MeshCore

/// Boxes as small text files (STL or OBJ), read through MeshCore: the models most tests need.
public enum TestBoxes {
    public typealias Box = (min: SIMD3<Double>, max: SIMD3<Double>)

    /// The unit cube, (0, 0, 0) to (1, 1, 1).
    public static let unit: Box = (.zero, SIMD3(repeating: 1))

    /// Unit cubes side by side along X, 1 apart: from (0, 0, 0), (2, 0, 0), (4, 0, 0)…
    public static func row(_ count: Int) -> [Box] {
        (0..<count).map { i in (SIMD3(Double(i) * 2, 0, 0), SIMD3(Double(i) * 2 + 1, 1, 1)) }
    }

    /// The six sides as quads of `corners`, counterclockwise from outside.
    public static let sides = [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [2, 3, 7, 6], [1, 2, 6, 5], [3, 0, 4, 7]]

    /// The 8 corners: the bottom (z min) counterclockwise from `min`, then the top.
    public static func corners(_ box: Box) -> [SIMD3<Double>] {
        [box.min.z, box.max.z].flatMap { z in
            [(box.min.x, box.min.y), (box.max.x, box.min.y), (box.max.x, box.max.y), (box.min.x, box.max.y)].map { SIMD3($0.0, $0.1, z) }
        }
    }

    /// One ASCII STL solid, each side as 2 triangles.
    public static func stl(_ boxes: [Box]) throws -> URL {
        var text = "solid boxes\n"
        for box in boxes {
            let c = corners(box)
            for q in sides {
                for t in [[q[0], q[1], q[2]], [q[0], q[2], q[3]]] {
                    text += "facet normal 0 0 0\nouter loop\n"
                    for i in t { text += "vertex \(c[i].x) \(c[i].y) \(c[i].z)\n" }
                    text += "endloop\nendfacet\n"
                }
            }
        }
        return try write(text + "endsolid boxes\n", ext: "stl")
    }

    /// An OBJ with one group per box ("Cube 1", "Cube 2"… unless named), sides as quads or
    /// as 2 triangles each.
    public static func obj(_ boxes: [Box], names: [String]? = nil, triangles: Bool = false) throws -> URL {
        var text = ""
        for (n, box) in boxes.enumerated() {
            text += "g \(names?[n] ?? "Cube \(n + 1)")\n"
            for p in corners(box) { text += "v \(p.x) \(p.y) \(p.z)\n" }
            for q in sides {
                for f in triangles ? [[q[0], q[1], q[2]], [q[0], q[2], q[3]]] : [q] {
                    text += "f " + f.map { String(n * 8 + $0 + 1) }.joined(separator: " ") + "\n"
                }
            }
        }
        return try write(text, ext: "obj")
    }

    /// Read at once, the file removed.
    public static func read(_ url: URL) throws -> MeshModel {
        defer { try? FileManager.default.removeItem(at: url) }
        return try MeshFileReader.read(url)
    }

    private static func write(_ text: String, ext: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "boxes-\(UUID()).\(ext)")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
