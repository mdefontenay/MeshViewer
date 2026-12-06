import Foundation

/// Tecplot ASCII files (`.dat`, `.tec`; DESIGN.md §5.9): every zone of the first time step is a
/// part. Surface zones (triangles, quadrilaterals, polygons, IJ-ordered) are drawn; when there
/// are none, the outside of the volume zones is, and their cells are read on first use. Only the
/// coordinates and the connectivity are parsed: the other variables are located (`SolutionFields`).
enum TecplotReader {
    static func read(url: URL, defaultName: String) throws -> MeshModel {
        let start = ContinuousClock.now
        var phases: [(String, ContinuousClock.Instant)] = []
        let signposter = Diagnostics.io
        // No read-ahead: the solution variables are skipped, mostly without reading them.
        let file = try MappedFile(url: url, readAhead: false)
        file.prefetch(first: 1 << 16)
        let layout = try signposter.withIntervalSignpost("Tecplot layout") { try TecplotLayout.read(file) }
        phases.append(("layout", .now))
        let coordinates = coordinateVariables(layout.header.variables)
        guard !layout.header.solutionOnly, coordinates[0] != nil, coordinates[1] != nil else {
            throw MeshReadError.tecplotSolutionOnly
        }
        let mesh = TecplotMesh(file: file, layout: layout, coordinates: coordinates)
        let (steps, stepCount) = timeSteps(layout.zones)

        let shown = layout.zones.indices.filter { steps[$0] == 0 }
        let surfaces = shown.filter { isSurface(layout.zones[$0]) }
        let volumes = shown.filter { isVolume(layout.zones[$0]) }
        let drawn = surfaces.isEmpty ? volumes : surfaces
        guard !drawn.isEmpty else {
            throw MeshReadError.invalidTecplot(String(localized: "its zones have no faces or cells to show."))
        }

        let (nodes, first) = try signposter.withIntervalSignpost("Tecplot nodes") { try mesh.nodes(of: drawn) }
        phases.append(("nodes", .now))
        var parts: [MSHPart] = [], faceCount = 0
        var cells: [[UInt32]?] = []
        try signposter.withIntervalSignpost("Tecplot faces") {
            for z in drawn {
                try Task.checkCancellation()
                let faces = try Self.faces(of: z, mesh: mesh, nodeBase: first[z] ?? 0, nodes: nodes,
                                           wantsCells: hasCellValues(layout.zones[z], coordinates: coordinates))
                parts.append(MSHPart(name: partName(layout.zones[z], index: z), pieces: faces.faces.pieces))
                cells.append(faces.cells)
                faceCount += faces.faces.faceCount
            }
        }
        phases.append(("faces", .now))

        var nodeCount = 0
        var owners: Set<Int> = []
        for z in drawn where owners.insert(mesh.owner(z)).inserted { nodeCount += layout.zones[mesh.owner(z)].nodeCount }
        let cellCount = volumes.reduce(0) { $0 + layout.zones[$1].cellCount }
        var model = try MSHSurface.build(
            nodes: nodes, parts: parts,
            volumeInfo: VolumeMeshInfo(formatName: "Tecplot", nodeCount: nodeCount, cellCount: cellCount,
                                       boundaryFaceCount: faceCount, timeStepCount: stepCount))
        if !volumes.isEmpty {
            model = model.withVolumeCells { origin in try TecplotCells.read(mesh, zones: volumes, origin: origin) }
        }
        // Parts without triangles were dropped by the builder: number the others.
        var partOfZone: [Int: Int] = [:]
        for (z, part) in zip(drawn, parts) where part.triangleCount > 0 { partOfZone[z] = partOfZone.count }
        phases.append(("surface", .now))
        let source = signposter.withIntervalSignpost("Tecplot field map") {
            fieldSource(mesh, model: model, drawn: drawn, parts: parts, first: first, steps: steps, cells: cells)
        }
        model = model.withFields(fields(mesh, steps: steps, stepCount: stepCount, parts: partOfZone, source: source))
        phases.append(("field map", .now))

        var last = start
        let times = phases.map { name, time in
            defer { last = time }
            return "\(name) \((time - last) / .milliseconds(1))"
        }.joined(separator: ", ")
        Diagnostics.log.info("Read Tecplot \(url.lastPathComponent, privacy: .public): \(layout.zones.count) zones, \(stepCount) time steps, \(layout.header.variables.count) variables; \(drawn.count) zones drawn, \(nodeCount) nodes, \(cellCount) cells, \(faceCount) faces; \((ContinuousClock.now - start) / .milliseconds(1)) ms (\(times, privacy: .public))")
        return model
    }

    static func partName(_ zone: TecplotZone, index: Int) -> String {
        let title = zone.title.trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? String(localized: "Zone \(index + 1)") : title
    }

    static func isSurface(_ zone: TecplotZone) -> Bool {
        switch zone.kind {
        case .triangle?, .quadrilateral?, .polygon?: true
        case .ordered?: zone.orderedDimensions.count == 2
        default: false
        }
    }

    static func isVolume(_ zone: TecplotZone) -> Bool {
        zone.kind?.isVolume == true || (zone.kind == .ordered && zone.orderedDimensions.count == 3)
    }

    /// A zone with a cell-centered variable other than the coordinates: its triangles' cells are kept.
    private static func hasCellValues(_ zone: TecplotZone, coordinates: [Int?]) -> Bool {
        !zone.cellCentered.subtracting(coordinates.compactMap { $0 }).isEmpty
    }

    /// A zone's triangles, and with `wantsCells` the element each one shows (nil where unknown).
    private static func faces(of z: Int, mesh: TecplotMesh, nodeBase: Int, nodes: SharedArray<Double>,
                              wantsCells: Bool) throws -> (faces: TecplotFaces.Faces, cells: [UInt32]?) {
        let zone = mesh.zones[z]
        switch zone.kind {
        case .triangle?, .quadrilateral?:
            let connectivity = try mesh.connectivity(of: z, nodeBase: nodeBase), k = zone.kind!.nodesPerElement
            return (TecplotFaces.surface(connectivity, nodesPerElement: k),
                    wantsCells ? TecplotFaces.surfaceCells(connectivity, nodesPerElement: k) : nil)
        case .polygon?:
            return (TecplotFaces.polygons(try mesh.polytope(of: z, nodeBase: nodeBase), elements: zone.elements), nil)
        case .ordered? where zone.orderedDimensions.count == 2:
            return (TecplotFaces.orderedSurface(zone, nodeBase: nodeBase), wantsCells ? TecplotFaces.orderedCells(zone) : nil)
        case .ordered?:
            return (TecplotFaces.orientOutward(TecplotFaces.orderedVolume(zone, nodeBase: nodeBase), nodes: nodes),
                    wantsCells ? TecplotFaces.orderedCells(zone) : nil)
        case .tetrahedron?, .brick?:
            let faces = try TecplotFaces.volume(try mesh.connectivity(of: z, nodeBase: nodeBase), kind: zone.kind!)
            return (TecplotFaces.orientOutward(faces, nodes: nodes), nil)
        case .polyhedron?:
            let polytope = try mesh.polytope(of: z, nodeBase: nodeBase)
            return (TecplotFaces.orientOutward(TecplotFaces.polyhedronBoundary(polytope), nodes: nodes),
                    wantsCells ? TecplotFaces.polyhedronCells(polytope) : nil)
        default:
            return (([], 0), nil)
        }
    }

    /// x, y and z by name ("X", "x [m]", "CoordinateX", "Points:0"…); else the first two or three variables.
    static func coordinateVariables(_ names: [String]) -> [Int?] {
        func key(_ name: String) -> String {
            var text = name.lowercased().trimmingCharacters(in: .whitespaces)
            if let cut = text.firstIndex(where: { $0 == " " || $0 == "[" || $0 == "(" }) {
                text = String(text[..<cut])
            }
            switch text {
            case "coordinatex", "points:0", "coordinates:0": return "x"
            case "coordinatey", "points:1", "coordinates:1": return "y"
            case "coordinatez", "points:2", "coordinates:2": return "z"
            default: return text
            }
        }
        let keys = names.map(key)
        let found = ["x", "y", "z"].map { keys.firstIndex(of: $0) }
        if found[0] != nil, found[1] != nil { return found }
        guard names.count >= 2 else { return [nil, nil, nil] }
        return [0, 1, names.count >= 3 ? 2 : nil]
    }

    /// Each zone's time step and the number of steps. Zones with a SOLUTIONTIME are grouped by
    /// it, in order of appearance (STRANDID 0: static, in every step); in files without times, a
    /// zone title seen again starts a new step.
    static func timeSteps(_ zones: [TecplotZone]) -> (steps: [Int], count: Int) {
        var steps: [Int] = []
        if zones.contains(where: { $0.solutionTime != nil }) {
            var times: [Double] = []
            for zone in zones {
                guard let time = zone.solutionTime, zone.strand != 0 else { steps.append(0); continue }
                if let i = times.firstIndex(of: time) { steps.append(i) } else { steps.append(times.count); times.append(time) }
            }
            return (steps, max(times.count, 1))
        }
        var seen: [String: Int] = [:]
        for zone in zones {
            let n = seen[zone.title, default: 0]
            steps.append(n)
            seen[zone.title] = n + 1
        }
        return (steps, max(steps.max().map { $0 + 1 } ?? 1, 1))
    }

    private static func fields(_ mesh: TecplotMesh, steps: [Int], stepCount: Int, parts: [Int: Int],
                               source: TecplotFieldSource) -> SolutionFields {
        let zones = mesh.zones.enumerated().map { z, zone in
            SolutionFields.Zone(
                title: partName(zone, index: z), step: steps[z], solutionTime: zone.solutionTime, part: parts[z],
                nodeCount: zone.nodeCount, cellCount: zone.cellCount,
                variables: zone.variables.enumerated().map { v, storage in
                    SolutionFields.Variable(location: zone.cellCentered.contains(v) ? .cells : .nodes, storage: storage)
                })
        }
        return SolutionFields(file: mesh.file, variableNames: mesh.layout.header.variables, coordinates: mesh.coordinates,
                              zones: zones, stepCount: stepCount, source: source)
    }
}
