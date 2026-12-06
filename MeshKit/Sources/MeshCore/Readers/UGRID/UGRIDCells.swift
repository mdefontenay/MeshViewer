import Foundation

/// The volume cells of a UGRID file, read on first use (DESIGN.md §5.4): after the boundary
/// faces and tags come the tetrahedra (4 one-based node numbers each), pyramids (5), prisms (6)
/// and hexahedra (8), all Int32. Each type is a block written in parallel straight from the
/// mapped file. One zone: the whole file.
extension UGRIDReader {
    /// UGRID (AFLR3) pyramids list their base as 1-2-5-4 and their apex third; the CGNS order is
    /// the base, then the apex. Orientation is checked afterwards (`VolumeCellBuilder.orient`).
    static let pyramidOrder = [0, 3, 4, 1, 2]

    static func cells(_ file: MappedFile, _ layout: Layout, origin: SIMD3<Double>, zoneName: String) throws -> VolumeCells {
        guard file.isUnchanged else { throw MeshReadError.fileChanged }
        let raw = UnsafeRawPointer(file.base)
        let swap = layout.bigEndian
        file.prefetch(layout.nodesOffset..<layout.trianglesOffset)
        file.prefetch(layout.cellsOffset..<layout.endOffset)
        let signposter = Diagnostics.io

        let coordinates = raw + layout.nodesOffset
        let double = layout.doublePrecision
        let positions = signposter.withIntervalSignpost("UGRID cell nodes") {
            VolumeCellBuilder.positions(count: layout.nodes, origin: origin) { i in
                if double {
                    let p = coordinates + i * 24
                    func value(_ k: Int) -> Double {
                        let bits = p.loadUnaligned(fromByteOffset: k * 8, as: UInt64.self)
                        return Double(bitPattern: swap ? bits.byteSwapped : bits)
                    }
                    return SIMD3(value(0), value(1), value(2))
                }
                let p = coordinates + i * 12
                func value(_ k: Int) -> Double {
                    let bits = p.loadUnaligned(fromByteOffset: k * 4, as: UInt32.self)
                    return Double(Float(bitPattern: swap ? bits.byteSwapped : bits))
                }
                return SIMD3(value(0), value(1), value(2))
            }
        }
        try Task.checkCancellation()

        let blocks: [(type: CellType, count: Int)] = [
            (.tetrahedron, layout.tets), (.pyramid, layout.pyramids), (.prism, layout.prisms), (.hexahedron, layout.hexes),
        ]
        let (types, offsets, nodes, starts) = try VolumeCellBuilder.fixedLayout(blocks)
        // Each block's corners: the file's numbers minus one, pyramids reordered. Range checked by `finish`.
        var jobs: [(block: Int, range: Range<Int>)] = []
        for (b, block) in blocks.enumerated() {
            jobs += Parallel.ranges(block.count, minimum: 65_536).map { (b, $0) }
        }
        let out = SharedPointer(nodes.pointer)
        let pyramid = pyramidOrder
        signposter.withIntervalSignpost("UGRID cells") {
            Parallel.forEach(jobs.count) { j in
                let job = jobs[j]
                let n = blocks[job.block].type.cornerCount
                // The file's blocks follow each other in the same order as ours.
                let source = raw + layout.cellsOffset + starts[job.block].entry * 4
                let target = starts[job.block].entry
                let reorder = blocks[job.block].type == .pyramid
                for i in job.range {
                    let from = source + i * n * 4
                    for k in 0..<n {
                        let bits = from.loadUnaligned(fromByteOffset: (reorder ? pyramid[k] : k) * 4, as: UInt32.self)
                        // 0 (or a negative number) wraps around and fails the range check.
                        out[target + i * n + k] = (swap ? bits.byteSwapped : bits) &- 1
                    }
                }
            }
        }
        try Task.checkCancellation()
        return try VolumeCellBuilder.finish(positions: positions, types: types, offsets: offsets, nodes: nodes,
                                            zoneNames: [zoneName], runs: [CellRun(first: 0, count: types.count, zone: 0)])
    }
}
