import Foundation
import simd

/// What the Info popover measures when it opens (DESIGN.md §8.16), off the main thread: a file's
/// or a case folder's size on disk, and the drawn surface's area.
public enum FileMeasures {
    /// Bytes on disk: the file's, or everything in a folder (links followed at the top only).
    /// Checks for cancellation every 1 000 files: a big case folder takes a moment.
    public static func size(of url: URL) throws -> Int64 {
        let url = url.resolvingSymlinksInPath()
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isDirectoryKey]
        let values = try url.resourceValues(forKeys: keys)
        guard values.isDirectory == true else {
            return Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else { return 0 }
        var total: Int64 = 0, seen = 0
        for case let file as URL in files {
            seen += 1
            if seen % 1_000 == 0 { try Task.checkCancellation() }
            let v = try? file.resourceValues(forKeys: keys)
            total += Int64(v?.totalFileAllocatedSize ?? v?.fileAllocatedSize ?? 0)
        }
        return total
    }

    /// The drawn triangles' total area, file units², in parallel; hidden parts left out; CAD
    /// parts where they're placed.
    public static func surfaceArea(_ model: MeshModel, hidden: Set<Int> = []) -> Double {
        let positions = model.positions.pointer, indices = model.indices.pointer, parts = model.triangleParts.pointer
        let vertexNodes = model.vertexNodes.pointer, placed = model.cad != nil
        let ranges = Parallel.ranges(model.triangleCount, minimum: 65_536)
        let sums = Parallel.map(ranges.count) { r -> Double in
            var sum = 0.0
            for t in ranges[r] where hidden.isEmpty || !hidden.contains(Int(parts[t])) {
                func p(_ k: Int) -> SIMD3<Double> {
                    let node = Int(vertexNodes[Int(indices[t * 3 + k])])
                    if placed { return model.filePosition(ofNode: node, inPart: Int(parts[t])) }
                    let i = node * 3
                    return SIMD3(Double(positions[i]), Double(positions[i + 1]), Double(positions[i + 2]))
                }
                let a = p(0), b = p(1), c = p(2)
                let n = simd_cross(b - a, c - a)
                sum += (n * n).sum().squareRoot() / 2
            }
            return sum
        }
        return sums.reduce(0, +)
    }
}
