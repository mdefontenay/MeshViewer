/// Corners whose positions are in several blocks of nodes (CGNS zones), each stored as three
/// coordinate arrays in the file's own format (mapped or read by HDF5). Lives in MeshCore, with a
/// non-generic `SurfaceBuilder.buildBlocks` for it, so the builder is specialized for it: called from
/// another module, the generic builder runs unspecialized, 3–4× slower (Lessons §2).
package struct BlockCorners: CornerPositions, @unchecked Sendable {
    private let geometry: UnsafeMutablePointer<BlockGeometry>
    private let bases: UnsafeMutablePointer<Int>
    private let blockCount: Int
    private let corners: UnsafeMutablePointer<UInt32>
    package let cornerCount: Int
    private let owners: [AnyObject]

    /// - Parameters:
    ///   - nodeBases: each block's first node number (global).
    ///   - corners: global node numbers, 3 per triangle.
    ///   - owners: whatever keeps the blocks' memory alive.
    package init(blocks: [BlockGeometry], nodeBases: [Int], corners: SharedArray<UInt32>, owners: [AnyObject]) {
        let geometry = SharedArray<BlockGeometry>(blocks)
        let bases = SharedArray<Int>(nodeBases)
        self.geometry = geometry.pointer
        self.bases = bases.pointer
        blockCount = blocks.count
        self.corners = corners.pointer
        cornerCount = corners.count
        self.owners = [geometry, bases, corners] + owners
    }

    @inlinable @inline(__always)
    package func position(_ corner: Int) -> SIMD3<Double> {
        let node = Int(corners[corner])
        guard blockCount > 1 else { return geometry[0].position(node) }
        var low = 0, high = blockCount - 1 // last block whose first node ≤ node
        while low < high {
            let mid = (low + high + 1) / 2
            if bases[mid] <= node { low = mid } else { high = mid - 1 }
        }
        return geometry[low].position(node - bases[low])
    }
}

/// One block's coordinates without references, for the hot loops. A missing z (2D) reads as 0.
package struct BlockGeometry: BitwiseCopyable, @unchecked Sendable {
    package let x: RawNumbers, y: RawNumbers, z: RawNumbers

    package init(x: RawNumbers, y: RawNumbers, z: RawNumbers) {
        self.x = x
        self.y = y
        self.z = z
    }

    @inlinable @inline(__always)
    package func position(_ i: Int) -> SIMD3<Double> {
        SIMD3(x.double(i), y.double(i), z.count > 0 ? z.double(i) : 0)
    }
}

extension SurfaceBuilder {
    /// `build` for `BlockCorners`, compiled here so the generic builder is specialized for it.
    package static func buildBlocks(
        _ source: BlockCorners, partNames: [String], runs: [PartRun],
        partAssemblies: [Int?], assemblies: [PartAssembly], volumeInfo: VolumeMeshInfo?,
        triangleFlags: SharedArray<UInt8>? = nil
    ) throws -> MeshModel {
        try build(source, partNames: partNames, runs: runs, partAssemblies: partAssemblies,
                  assemblies: assemblies, volumeInfo: volumeInfo, triangleFlags: triangleFlags)
    }
}

/// Numbers in memory as the file stores them: no reference, so hot loops can copy it freely
/// (a struct holding an object would be retained and released at every access).
package struct RawNumbers: BitwiseCopyable, @unchecked Sendable {
    package enum Kind: BitwiseCopyable { case int32, int64, float32, float64 }

    package let base: UnsafeRawPointer
    package let count: Int
    package let kind: Kind
    package let swap: Bool

    package init(base: UnsafeRawPointer, count: Int, kind: Kind, swap: Bool) {
        self.base = base
        self.count = count
        self.kind = kind
        self.swap = swap
    }

    @inlinable @inline(__always)
    package func int(_ i: Int) -> Int {
        switch kind {
        case .int32:
            let v = base.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
            return Int(Int32(bitPattern: swap ? v.byteSwapped : v))
        case .int64:
            let v = base.loadUnaligned(fromByteOffset: i * 8, as: UInt64.self)
            return Int(Int64(bitPattern: swap ? v.byteSwapped : v))
        case .float32, .float64:
            return Int(double(i))
        }
    }

    @inlinable @inline(__always)
    package func double(_ i: Int) -> Double {
        switch kind {
        case .float64:
            let v = base.loadUnaligned(fromByteOffset: i * 8, as: UInt64.self)
            return Double(bitPattern: swap ? v.byteSwapped : v)
        case .float32:
            let v = base.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
            return Double(Float(bitPattern: swap ? v.byteSwapped : v))
        case .int32, .int64:
            return Double(int(i))
        }
    }
}
