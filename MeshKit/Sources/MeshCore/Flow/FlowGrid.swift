import Foundation
import simd

/// A uniform grid over a flow's domain (DESIGN.md §8.15): each bin lists the elements (cells or
/// triangles) whose box overlaps it, so finding the element holding a point looks at a few. About
/// two elements per bin; a flat domain (2D) gets one bin across its thickness.
struct FlowGrid: Sendable {
    let origin: SIMD3<Float>
    let inverseBin: SIMD3<Float>
    let dims: SIMD3<Int32>
    /// `binCount + 1` entries: bin `b`'s elements are `items[starts[b]..<starts[b + 1]]`.
    let starts: SharedArray<UInt32>
    let items: SharedArray<UInt32>

    /// From each element's box (`boxes`: min x, y, z, max x, y, z per element).
    init(boxes: SharedArray<Float>, count: Int, bounds: (SIMD3<Float>, SIMD3<Float>)) {
        let extent = simd_max(bounds.1 - bounds.0, SIMD3(repeating: 0))
        let largest = max(extent.max(), 1e-12)
        // Axes thinner than a millionth of the largest are flat (2D): one bin across.
        let flat = extent .< SIMD3(repeating: largest * 1e-6)
        let target = Double(max(count / 2, 1))
        var product = 1.0, axes = 0
        for k in 0..<3 where !flat[k] { product *= Double(extent[k]); axes += 1 }
        let edge = axes > 0 ? Float(pow(product / target, 1 / Double(axes))) : 1
        var dims = SIMD3<Int32>(repeating: 1)
        for k in 0..<3 where !flat[k] { dims[k] = Int32(min(max((extent[k] / edge).rounded(.up), 1), 1024)) }
        let pad = extent * 1e-4 + SIMD3(repeating: largest * 1e-6)
        let origin = bounds.0 - pad
        let size = extent + 2 * pad
        self.origin = origin
        self.dims = dims
        inverseBin = SIMD3<Float>(dims) / simd_max(size, SIMD3(repeating: 1e-30))

        // Each element's bins, counted then filled (a counting sort by bin).
        let binCount = Int(dims.x) * Int(dims.y) * Int(dims.z)
        let b = boxes.pointer
        let inverse = inverseBin
        func range(_ e: Int) -> (SIMD3<Int32>, SIMD3<Int32>) {
            let low = SIMD3(b[e * 6], b[e * 6 + 1], b[e * 6 + 2]), high = SIMD3(b[e * 6 + 3], b[e * 6 + 4], b[e * 6 + 5])
            // Truncation is the floor here: below 0 is clamped to 0 anyway.
            var lo = SIMD3<Int32>((low - origin) * inverse), hi = SIMD3<Int32>((high - origin) * inverse)
            lo = simd_clamp(lo, SIMD3(repeating: 0), dims &- 1)
            hi = simd_clamp(hi, SIMD3(repeating: 0), dims &- 1)
            return (lo, hi)
        }
        let counts = SharedArray<UInt32>(count: binCount + 1)
        let c = counts.pointer
        c.update(repeating: 0, count: binCount + 1)
        for e in 0..<count where b[e * 6] <= b[e * 6 + 3] {
            let (lo, hi) = range(e)
            for z in lo.z...hi.z { for y in lo.y...hi.y { for x in lo.x...hi.x {
                c[Int(x) + Int(dims.x) * (Int(y) + Int(dims.y) * Int(z))] += 1
            } } }
        }
        var total: UInt32 = 0
        for i in 0..<binCount {
            let n = c[i]
            c[i] = total
            total += n
        }
        c[binCount] = total
        let items = SharedArray<UInt32>(count: max(Int(total), 1))
        let cursor = SharedArray<UInt32>(count: binCount)
        cursor.pointer.update(from: c, count: binCount)
        let it = items.pointer, cur = cursor.pointer
        for e in 0..<count where b[e * 6] <= b[e * 6 + 3] {
            let (lo, hi) = range(e)
            for z in lo.z...hi.z { for y in lo.y...hi.y { for x in lo.x...hi.x {
                let bin = Int(x) + Int(dims.x) * (Int(y) + Int(dims.y) * Int(z))
                it[Int(cur[bin])] = UInt32(e)
                cur[bin] += 1
            } } }
        }
        starts = counts
        self.items = items
    }

    /// The elements of the bin holding `p`; empty outside the grid.
    @inline(__always)
    func elements(near p: SIMD3<Float>) -> UnsafeBufferPointer<UInt32> {
        let cell: SIMD3<Float> = ((p - origin) * inverseBin).rounded(.down)
        let limit = SIMD3<Float>(dims)
        guard cell.min() >= 0, all(cell .< limit) else { return UnsafeBufferPointer(start: nil, count: 0) }
        let x = Int(cell.x), y = Int(cell.y), z = Int(cell.z)
        let bin = x + Int(dims.x) * (y + Int(dims.y) * z)
        let start = Int(starts[bin])
        return UnsafeBufferPointer(start: items.pointer + start, count: Int(starts[bin + 1]) - start)
    }

    var byteCount: Int { starts.byteCount + items.byteCount }
}
