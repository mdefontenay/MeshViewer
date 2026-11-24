import Foundation
import MeshCore
import MeshHDF5

/// CGNS files (HDF5): the boundary surfaces of unstructured zones, one part per boundary
/// condition (or face section), grouped by zone when there are several (DESIGN.md §5.5).
/// Volume cells are read on first use (`CGNSCells`); their count comes from the zones' headers.
public enum CGNSReader {
    /// Runs on the calling thread and uses all cores; call it off the main actor.
    public static func read(_ url: URL) throws -> MeshModel {
        let signposter = Diagnostics.io
        let state = signposter.beginInterval("Read CGNS", id: signposter.makeSignpostID(), "\(url.lastPathComponent, privacy: .public)")
        defer { signposter.endInterval("Read CGNS", state) }
        let start = ContinuousClock.now
        var phases: [(String, ContinuousClock.Instant)] = []
        func mark(_ name: String) { phases.append((name, .now)) }

        let hdf5: HDF5File
        do {
            hdf5 = try HDF5File(url: url)
        } catch HDF5Error.notHDF5 {
            throw isADF(url) ? MeshReadError.oldCGNSFormat
                : MeshReadError.invalidCGNS(String(localized: "it isn’t stored in the HDF5 format."))
        } catch HDF5Error.cannotOpen {
            throw MeshReadError.cannotOpen(errno: ENOENT)
        }
        // Mapped without read-ahead: only the arrays used are read (coordinates, face sections).
        let file = try MappedFile(url: url, readAhead: false)

        mark("open")
        let root = try CGNSNode(hdf5.root(), name: "/")
        let (zones, structured) = try signposter.withIntervalSignpost("CGNS tree") { try CGNSZone.read(root, file) }
        guard !zones.isEmpty else {
            throw structured > 0 ? MeshReadError.structuredCGNS : MeshReadError.invalidCGNS(String(localized: "it has no zones."))
        }
        if structured > 0 {
            Diagnostics.log.info("CGNS: \(structured) structured zones skipped (not supported yet)")
        }
        mark("tree")
        var nodeBases: [Int] = []
        var nodeCount = 0
        for zone in zones {
            nodeBases.append(nodeCount)
            nodeCount += zone.nodeCount
        }
        guard nodeCount < Int(UInt32.max) else { throw MeshReadError.tooLarge }
        try Task.checkCancellation()

        let faces = try signposter.withIntervalSignpost("CGNS sections") {
            try zones.enumerated().flatMap { try CGNSFaces.faces(of: $1, index: $0, file) }
        }
        mark("sections")
        let surface = try CGNSSurface(zones: zones, faces: faces)
        mark("parts")
        // Single precision coordinates round at ~1e-7 of their size (Lessons §2).
        let single = zones.contains { $0.x.kind == .float32 || $0.y.kind == .float32 || $0.z.kind == .float32 }
        let tolerance = (single ? Double(Float.ulpOfOne) : Double.ulpOfOne) * 8
        let triangles = try signposter.withIntervalSignpost("CGNS faces") {
            try surface.triangles(nodeBases: nodeBases, tolerance: tolerance)
        }
        mark("faces")
        try Task.checkCancellation()

        // Several zones: each is an assembly (under its base if there are several bases).
        var assemblies: [PartAssembly] = []
        var zoneAssembly: [Int?] = Array(repeating: nil, count: zones.count)
        if zones.count > 1 {
            let bases = zones.map(\.baseName).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            var baseAssembly: [String: Int] = [:]
            if bases.count > 1 {
                for base in bases {
                    baseAssembly[base] = assemblies.count
                    assemblies.append(PartAssembly(name: base, parent: nil))
                }
            }
            for (z, zone) in zones.enumerated() {
                zoneAssembly[z] = assemblies.count
                assemblies.append(PartAssembly(name: zone.name, parent: baseAssembly[zone.baseName]))
            }
        }

        let info = VolumeMeshInfo(formatName: "CGNS", nodeCount: nodeCount, cellCount: zones.reduce(0) { $0 + $1.cellCount },
                                  boundaryFaceCount: triangles.faceCount)
        let owners = zones.flatMap { [$0.x.owner, $0.y.owner, $0.z.owner].compactMap { $0 } }
        var model = try SurfaceBuilder.buildBlocks(
            BlockCorners(blocks: zones.map(\.geometry), nodeBases: nodeBases, corners: triangles.corners, owners: owners),
            partNames: surface.parts.map(\.name), runs: triangles.runs,
            partAssemblies: surface.parts.map { zoneAssembly[$0.zone] }, assemblies: assemblies,
            volumeInfo: info, triangleFlags: triangles.flags)
        mark("surface")
        if let unit = CGNSUnits.lengthUnit(root) { model = model.withDetails(FileDetails(unit: unit)) }
        if CGNSCells.present(in: zones, faces: faces) {
            // The cells are read on first use, from the same HDF5 file and mapping (`CGNSCells`).
            model = model.withVolumeCells { origin in try CGNSCells.read(hdf5, file, origin: origin) }
        }

        let arrays = zones.flatMap { [$0.x, $0.y, $0.z] } + faces.map(\.connectivity)
        let mapped = arrays.filter { !$0.viaHDF5 }.reduce(0) { $0 + $1.byteCount }
        let viaHDF5 = arrays.filter(\.viaHDF5).reduce(0) { $0 + $1.byteCount }
        Diagnostics.log.info("Read CGNS \(url.lastPathComponent, privacy: .public): \(zones.count) zones, \(nodeCount) nodes, \(info.cellCount) cells, \(info.boundaryFaceCount) boundary faces, \(model.parts.count) parts; \(mapped / 1_000_000) MB mapped, \(viaHDF5 / 1_000_000) MB through HDF5; \((ContinuousClock.now - start) / .milliseconds(1)) ms (\(Self.describe(phases, from: start), privacy: .public))")
        return model
    }

    private static func describe(_ phases: [(String, ContinuousClock.Instant)], from start: ContinuousClock.Instant) -> String {
        var previous = start
        return phases.map { name, time in
            defer { previous = time }
            return "\(name) \((time - previous) / .milliseconds(1)) ms"
        }.joined(separator: ", ")
    }

    /// ADF files (the format before HDF5) start with this header.
    private static func isADF(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let head = try? handle.read(upToCount: 64) else { return false }
        try? handle.close()
        return String(decoding: head, as: UTF8.self).contains("ADF Database Version")
    }
}
