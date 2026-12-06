import Foundation
import simd

/// One part of a model with lines: its triangles in the surface model (if any), its segments,
/// and what the file says about its look.
package struct LinePartSpec: Sendable {
    package var name: String
    /// Its id in the surface model; nil if it has no triangles.
    package var surfacePart: Int?
    /// Its segments (6 Doubles each in `LineBuilder.build`'s `segments`).
    package var lines: Range<Int>
    package var fileColor: SIMD3<Float>?
    package var startsHidden: Bool

    package init(name: String, surfacePart: Int?, lines: Range<Int>, fileColor: SIMD3<Float>? = nil,
                 startsHidden: Bool = false) {
        self.name = name
        self.surfacePart = surfacePart
        self.lines = lines
        self.fileColor = fileColor
        self.startsHidden = startsHidden
    }
}

/// Adds line segments to a surface model, or makes a model of lines alone (DESIGN.md §5.7).
/// Each segment gets two nodes of its own, after the surface's nodes: lines aren't welded
/// (they're drawn, never shaded or measured as a surface). The surface's arrays are kept as they
/// are except the positions, copied once into the longer array.
package enum LineBuilder {
    /// - Parameters:
    ///   - surface: the triangles, built with the parts that have some; nil if none do.
    ///   - segments: 6 Doubles per segment (both ends, file coordinates), sorted by part.
    ///   - parts: the model's parts in order; every surface part must appear once.
    package static func build(surface: MeshModel?, segments: SharedArray<Double>, parts specs: [LinePartSpec],
                              volumeInfo: VolumeMeshInfo? = nil, details: FileDetails? = nil,
                              isDrawing: Bool = false, thin: Range<Int> = 0..<0, points: Range<Int> = 0..<0) throws -> MeshModel {
        let segmentCount = segments.count / 6
        guard segmentCount > 0 || surface != nil else { throw MeshReadError.noTriangles }
        let nodeBase = surface?.nodeCount ?? 0
        guard nodeBase + segmentCount * 2 < Int(UInt32.max) - 1 else { throw MeshReadError.tooLarge }
        let signposter = Diagnostics.io

        // Bounds of each part's lines, in file coordinates (checking every coordinate).
        let lineBoxes = try signposter.withIntervalSignpost("Line bounds") { () throws -> [BoundingBox] in
            let xyz = segments.pointer
            let boxes = Parallel.map(specs.count) { i -> BoundingBox? in
                var box = BoundingBox.empty
                for s in specs[i].lines {
                    for end in 0..<2 {
                        let p = SIMD3(xyz[s * 6 + end * 3], xyz[s * 6 + end * 3 + 1], xyz[s * 6 + end * 3 + 2])
                        guard p.x.isFinite, p.y.isFinite, p.z.isFinite else { return nil }
                        box.formUnion(p)
                    }
                }
                return box
            }
            return try boxes.map { box in
                guard let box else { throw MeshReadError.invalidCoordinates }
                return box
            }
        }
        var allLines = BoundingBox.empty
        for box in lineBoxes where !box.isEmpty { allLines.formUnion(box) }
        let origin = surface?.origin ?? allLines.center

        // Positions: the surface's, then two nodes per segment relative to the origin.
        let positions: SharedArray<Float>
        if let surface, segmentCount == 0 {
            positions = surface.positions
        } else {
            positions = SharedArray<Float>(count: (nodeBase + segmentCount * 2) * 3)
            if let surface {
                positions.pointer.update(from: surface.positions.pointer, count: surface.positions.count)
            }
            let ranges = Parallel.ranges(segmentCount)
            Parallel.forEach(ranges.count) { r in
                let source = segments.pointer, out = positions.pointer + nodeBase * 3
                for k in (ranges[r].lowerBound * 6)..<(ranges[r].upperBound * 6) {
                    out[k] = Float(source[k] - origin[k % 3])
                }
            }
        }
        let nodes = SharedArray<UInt32>(count: segmentCount * 2)
        let segmentParts = SharedArray<UInt32>(count: segmentCount)
        for k in 0..<(segmentCount * 2) { nodes.pointer[k] = UInt32(nodeBase + k) }
        for (id, spec) in specs.enumerated() where id != 0 && !spec.lines.isEmpty {
            (segmentParts.pointer + spec.lines.lowerBound).update(repeating: UInt32(id), count: spec.lines.count)
        }

        // Parts: the surface part's triangles and bounds, joined with its lines.
        var surfaceToModel = [Int](repeating: 0, count: surface?.parts.count ?? 0)
        var parts: [MeshPart] = []
        var bounds = surface?.bounds ?? .empty
        for (id, spec) in specs.enumerated() {
            var box = BoundingBox.empty
            var triangles = 0, faces = 0
            if let s = spec.surfacePart, let surface {
                surfaceToModel[s] = id
                box = surface.parts[s].bounds
                triangles = surface.parts[s].triangleCount
                faces = surface.parts[s].faceCount
            }
            let lines = lineBoxes[id]
            if !lines.isEmpty { box.formUnion(BoundingBox(min: lines.min - origin, max: lines.max - origin)) }
            if !box.isEmpty { bounds.formUnion(box) }
            parts.append(MeshPart(id: id, name: spec.name, triangleCount: triangles, faceCount: faces, colorIndex: id, bounds: box,
                                  lineCount: spec.lines.count, fileColor: spec.fileColor, startsHidden: spec.startsHidden))
        }

        // The surface's triangles keep their place; only their part numbers change.
        let empty = SharedArray<UInt32>(count: 0)
        var runs = surface?.triangleRuns ?? []
        if let surface, surfaceToModel != Array(surfaceToModel.indices) {
            let triangleParts = surface.triangleParts.pointer
            for i in runs.indices {
                runs[i].part = surfaceToModel[runs[i].part]
                // Keep each triangle's flags (`TriangleFlags`) above its part.
                let part = UInt32(runs[i].part)
                for t in runs[i].first..<(runs[i].first + runs[i].count) {
                    triangleParts[t] = triangleParts[t] & ~TriangleFlags.partMask | part
                }
            }
        }
        let lines = segmentCount > 0
            ? ModelLines(nodes: nodes, parts: segmentParts, partRanges: specs.map(\.lines), thin: thin, points: points)
            : nil
        return MeshModel(
            origin: origin, bounds: bounds, positions: positions,
            vertexNodes: surface?.vertexNodes ?? empty, normals: surface?.normals ?? SharedArray<Float>(count: 0),
            indices: surface?.indices ?? empty, triangleParts: surface?.triangleParts ?? empty,
            triangleRuns: runs, parts: parts, volumeInfo: volumeInfo ?? surface?.volumeInfo,
            lines: lines, details: details, isDrawing: isDrawing)
    }
}
