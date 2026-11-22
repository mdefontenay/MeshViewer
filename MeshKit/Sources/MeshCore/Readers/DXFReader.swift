import Foundation
import simd

/// ASCII DXF drawings (DESIGN.md §5.7): faces and meshes as surfaces, lines and polylines as
/// lines, one part per layer, blocks placed by INSERT (nested). Everything else is counted, not drawn.
///
/// One pass over the code/value pairs (an entity's meaning depends on the ones before it:
/// POLYLINE … VERTEX … SEQEND, blocks), into each block's geometry. Then the model space is
/// expanded twice through its INSERTs: once to count each layer's triangles and segments, once to
/// write them, transformed, straight into the shared arrays at their layer's place.
enum DXFReader {
    /// A layer from the LAYER table.
    struct Layer {
        var name: String
        var color: SIMD3<Float>?
        var hidden = false
    }

    static func read(_ file: MappedFile) throws -> MeshModel {
        let base = file.base, count = file.count
        try checkKind(base, count)
        let signposter = Diagnostics.io

        // 1. Parse.
        var reader = DXFEntityReader(DXFPairs(base, count: count))
        var model = DXFGeometry()
        var blocks: [Int: DXFGeometry] = [:]
        var table: [Int: Layer] = [:]
        var unitCode = 0
        try signposter.withIntervalSignpost("DXF parse") {
            try reader.pairs.next()
            while reader.pairs.code == 999 { try reader.pairs.next() }
            guard reader.pairs.is(0, "SECTION") else {
                throw MeshReadError.invalidDXF(String(localized: "it doesn’t start with a SECTION."))
            }
            while !reader.pairs.isAtEnd {
                guard reader.pairs.is(0, "SECTION") else {
                    if reader.pairs.is(0, "EOF") { break }
                    try reader.pairs.next()
                    continue
                }
                try reader.pairs.next()
                if reader.pairs.is(2, "HEADER") { unitCode = try header(&reader.pairs) }
                else if reader.pairs.is(2, "TABLES") { try layers(&reader, into: &table) }
                else if reader.pairs.is(2, "BLOCKS") { try readBlocks(&reader, into: &blocks) }
                else if reader.pairs.is(2, "ENTITIES") {
                    try reader.pairs.next()
                    try reader.readEntities(into: &model)
                }
                // The rest of the section (all of it for OBJECTS, CLASSES…).
                while !reader.pairs.isAtEnd, !reader.pairs.is(0, "ENDSEC") { try reader.pairs.next() }
                try reader.pairs.next()
                try Task.checkCancellation()
            }
        }

        // 2. Count each layer's triangles and segments, then where each layer's go.
        let layerCount = reader.layers.count
        var triangleCounts = [Int](repeating: 0, count: layerCount)
        var segmentCounts = [Int](repeating: 0, count: layerCount)
        var skipped: [Int: Int] = [:]
        // Defpoints holds construction points of dimensions; CAD apps never plot it.
        let defpoints = Int32(reader.layers.names.firstIndex { $0.uppercased() == "DEFPOINTS" } ?? -1)
        // Curves are cut into segments with a tolerance of 1/10 000 of the drawing's diagonal
        // (a fraction of a pixel when it's fitted to the window), found from a first pass.
        var tolerance = 1.0
        if !model.curves.isEmpty || blocks.values.contains(where: { !$0.curves.isEmpty }) {
            var box = BoundingBox.empty
            expand(model, blocks: blocks, inherited: nil, layer0: reader.layer0, depth: 0) { g, layerOf, _, transforms in
                for m in transforms {
                    for p in stride(from: 0, to: g.triangles.count, by: 3) {
                        box.formUnion(apply(m, SIMD3(g.triangles[p], g.triangles[p + 1], g.triangles[p + 2])))
                    }
                    for p in stride(from: 0, to: g.segments.count, by: 3) {
                        box.formUnion(apply(m, SIMD3(g.segments[p], g.segments[p + 1], g.segments[p + 2])))
                    }
                    for curve in g.curves { box.formUnion(curve.transformed(m).bounds()) }
                }
            } missing: {}
            if !box.isEmpty, box.radius > 0, box.radius.isFinite { tolerance = box.radius * 2e-4 }
        }
        var curveSegments = [[Double]](repeating: [], count: layerCount)
        expand(model, blocks: blocks, inherited: nil, layer0: reader.layer0, depth: 0) { g, layerOf, copies, transforms in
            for curve in g.curves where layerOf(curve.layer) != defpoints {
                let layer = Int(layerOf(curve.layer))
                curve.transformed(transforms[0]).tessellate(tolerance: tolerance) { a, b in
                    curveSegments[layer].append(contentsOf: [a.x, a.y, a.z, b.x, b.y, b.z])
                }
            }
            for layer in g.triangleLayers where layerOf(layer) != defpoints { triangleCounts[Int(layerOf(layer))] += copies }
            for layer in g.segmentLayers where layerOf(layer) != defpoints { segmentCounts[Int(layerOf(layer))] += copies }
            for (type, n) in g.skipped { skipped[type, default: 0] += n * copies }
        } missing: { skipped[reader.types.id(Self.insertName), default: 0] += 1 }
        let skippedItems = skipped.map { FileDetails.Skipped(type: reader.types.names[$0.key].uppercased(), count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.type < $1.type }
        let details = FileDetails(units: units(unitCode), skipped: skippedItems)
        for layer in 0..<layerCount { segmentCounts[layer] += curveSegments[layer].count / 6 }
        let triangleTotal = triangleCounts.reduce(0, +), segmentTotal = segmentCounts.reduce(0, +)
        guard triangleTotal + segmentTotal > 0 else {
            throw MeshReadError.emptyDrawing(skipped: skippedItems.map { "\($0.type) \($0.count)" }.joined(separator: ", "))
        }
        guard triangleTotal * 3 < Int(UInt32.max) - 1, segmentTotal * 2 < Int(UInt32.max) - 1 else { throw MeshReadError.tooLarge }
        var triangleNext = [Int](repeating: 0, count: layerCount), segmentNext = triangleNext
        var t = 0, s = 0
        for layer in 0..<layerCount {
            triangleNext[layer] = t; t += triangleCounts[layer]
            segmentNext[layer] = s; s += segmentCounts[layer]
        }
        let triangleStarts = triangleNext, segmentStarts = segmentNext

        // 3. Write them, transformed, at their layer's place.
        let corners = SharedArray<Double>(count: triangleTotal * 9)
        let flags = SharedArray<UInt8>(count: triangleTotal)
        var flagNext = triangleNext
        let segments = SharedArray<Double>(count: segmentTotal * 6)
        signposter.withIntervalSignpost("DXF place") {
            expand(model, blocks: blocks, inherited: nil, layer0: reader.layer0, depth: 0) { g, layerOf, _, transforms in
                for _ in transforms {
                    for (i, layer) in g.triangleLayers.enumerated() where layerOf(layer) != defpoints {
                        let l = Int(layerOf(layer))
                        flags.pointer[flagNext[l]] = g.triangleFlags[i]
                        flagNext[l] += 1
                    }
                }
                for m in transforms {
                    write(g.triangles, g.triangleLayers, 9, into: corners.pointer, at: &triangleNext, layerOf, m, skipping: defpoints)
                    write(g.segments, g.segmentLayers, 6, into: segments.pointer, at: &segmentNext, layerOf, m, skipping: defpoints)
                }
            } missing: {}
            for (layer, values) in curveSegments.enumerated() where !values.isEmpty {
                (segments.pointer + segmentNext[layer] * 6).update(from: values, count: values.count)
                segmentNext[layer] += values.count / 6
            }
        }
        try Task.checkCancellation()

        // 4. One part per layer that draws something: its triangles, then its lines.
        var surfaceNames: [String] = [], runs: [PartRun] = [], specs: [LinePartSpec] = []
        for layer in 0..<layerCount where triangleCounts[layer] + segmentCounts[layer] > 0 {
            let info = table[layer] ?? Layer(name: reader.layers.names[layer])
            var surfacePart: Int?
            if triangleCounts[layer] > 0 {
                surfacePart = surfaceNames.count
                runs.append(PartRun(firstTriangle: triangleStarts[layer], part: surfaceNames.count))
                surfaceNames.append(info.name)
            }
            specs.append(LinePartSpec(name: info.name, surfacePart: surfacePart,
                                      lines: segmentStarts[layer]..<(segmentStarts[layer] + segmentCounts[layer]),
                                      fileColor: info.color, startsHidden: info.hidden))
        }
        let surface = triangleTotal > 0
            ? try SurfaceBuilder.build(SoupCorners(xyz: corners), partNames: surfaceNames, runs: runs, triangleFlags: flags)
            : nil
        Diagnostics.log.info("Read DXF: \(triangleTotal) triangles, \(segmentTotal) segments, \(specs.count) layers, \(details.skippedCount) items skipped")
        return try LineBuilder.build(surface: surface, segments: segments, parts: specs, details: details, isDrawing: true)
    }

    // MARK: - Kind

    /// Binary DXF and DWG files get their own message.
    static func checkKind(_ base: UnsafePointer<UInt8>, _ count: Int) throws {
        func starts(with text: StaticString) -> Bool {
            count >= text.utf8CodeUnitCount && memcmp(base, text.utf8Start, text.utf8CodeUnitCount) == 0
        }
        if starts(with: "AutoCAD Binary DXF") { throw MeshReadError.binaryDXF }
        if count >= 6, starts(with: "AC"), (2..<6).allSatisfy({ base[$0] >= 0x30 && base[$0] <= 0x39 }) {
            throw MeshReadError.dwgFile // "AC1032": the DWG version
        }
        guard count > 0 else { throw MeshReadError.invalidDXF(String(localized: "the file is empty.")) }
    }

    // MARK: - Sections

    /// HEADER: the drawing's unit ($INSUNITS), 0 if none.
    private static func header(_ pairs: inout DXFPairs) throws -> Int {
        var unit = 0
        while try pairs.next(), !pairs.is(0, "ENDSEC") {
            if pairs.is(9, "$INSUNITS") {
                try pairs.next()
                if pairs.code == 70 { unit = try pairs.integer }
            }
        }
        return unit
    }

    /// TABLES: the LAYER entries (name 2, color 62, negative when off; flags 70, 1 = frozen; true color 420).
    private static func layers(_ reader: inout DXFEntityReader, into table: inout [Int: Layer]) throws {
        try reader.pairs.next()
        while !reader.pairs.isAtEnd, !reader.pairs.is(0, "ENDSEC") {
            guard reader.pairs.is(0, "LAYER") else { try reader.pairs.next(); continue }
            var id: Int?, name = "", aci = 0, trueColor: Int?, flags = 0
            while try reader.pairs.next(), reader.pairs.code != 0 {
                switch reader.pairs.code {
                case 2: id = reader.layers.id(reader.pairs.value); name = reader.pairs.text
                case 62: aci = try reader.pairs.integer
                case 70: flags = try reader.pairs.integer
                case 420: trueColor = try reader.pairs.integer
                default: break
                }
            }
            guard let id else { continue }
            let color = trueColor.map { c in SIMD3(Float(c >> 16 & 0xFF), Float(c >> 8 & 0xFF), Float(c & 0xFF)) / 255 }
                ?? DXFColors.aci(abs(aci))
            table[id] = Layer(name: name, color: color, hidden: aci < 0 || flags & 1 != 0)
        }
    }

    /// BLOCKS: each BLOCK's base point (10/20/30) and entities, up to ENDBLK.
    private static func readBlocks(_ reader: inout DXFEntityReader, into blocks: inout [Int: DXFGeometry]) throws {
        try reader.pairs.next()
        while !reader.pairs.isAtEnd, !reader.pairs.is(0, "ENDSEC") {
            guard reader.pairs.is(0, "BLOCK") else { try reader.pairs.next(); continue }
            var g = DXFGeometry()
            var id: Int?
            while try reader.pairs.next(), reader.pairs.code != 0 {
                switch reader.pairs.code {
                case 2: id = reader.blocks.id(reader.pairs.value)
                case 10: g.base.x = try reader.pairs.double
                case 20: g.base.y = try reader.pairs.double
                case 30: g.base.z = try reader.pairs.double
                default: break
                }
            }
            try reader.readEntities(into: &g)
            if reader.pairs.is(0, "ENDBLK") { try reader.pairs.skipToNextObject() }
            if let id { blocks[id] = g }
        }
    }

    // MARK: - Placing blocks

    static var insertName: UnsafeBufferPointer<UInt8> {
        let s: StaticString = "INSERT"
        return UnsafeBufferPointer(start: s.utf8Start, count: s.utf8CodeUnitCount)
    }

    /// Calls `body` for the geometry and every block it places (nested), with: how a layer
    /// number maps to the drawn layer (entities on layer 0 in a block take the INSERT's layer),
    /// how many copies, and their transforms (computed only when `body` asks for them).
    private static func expand(_ g: DXFGeometry, blocks: [Int: DXFGeometry], inherited: Int32?, layer0: Int32,
                               depth: Int, transform: simd_double4x4? = nil, stack: Set<Int> = [],
                               _ body: (DXFGeometry, (Int32) -> Int32, Int, [simd_double4x4]) -> Void,
                               missing: () -> Void) {
        func layerOf(_ layer: Int32) -> Int32 { layer == layer0 ? inherited ?? layer : layer }
        body(g, layerOf, 1, [transform ?? matrix_identity_double4x4])
        guard depth < 32 else { return } // deeper means a cycle or a damaged file
        for insert in g.inserts {
            guard let block = blocks[insert.block], !stack.contains(insert.block) else { missing(); continue }
            for row in 0..<insert.rows {
                for column in 0..<insert.columns {
                    let m = insert.transform(column: column, row: row, base: block.base)
                    expand(block, blocks: blocks, inherited: layerOf(insert.layer), layer0: layer0, depth: depth + 1,
                           transform: (transform ?? matrix_identity_double4x4) * m, stack: stack.union([insert.block]),
                           body, missing: missing)
                }
            }
        }
    }

    /// Copies points (`stride` Doubles per item) to each item's layer place, transformed.
    private static func write(_ values: [Double], _ layers: [Int32], _ stride: Int, into out: UnsafeMutablePointer<Double>,
                              at next: inout [Int], _ layerOf: (Int32) -> Int32, _ m: simd_double4x4, skipping: Int32) {
        let identity = m == matrix_identity_double4x4
        values.withUnsafeBufferPointer { v in
            for (i, layer) in layers.enumerated() where layerOf(layer) != skipping {
                let l = Int(layerOf(layer))
                let target = out + next[l] * stride
                next[l] += 1
                for k in Swift.stride(from: 0, to: stride, by: 3) {
                    let p = SIMD3(v[i * stride + k], v[i * stride + k + 1], v[i * stride + k + 2])
                    let q = identity ? p : apply(m, p)
                    target[k] = q.x; target[k + 1] = q.y; target[k + 2] = q.z
                }
            }
        }
    }

    // MARK: - Coordinates

    /// An entity's plane (object coordinate system) → world, from its extrusion direction (the
    /// DXF "arbitrary axis algorithm").
    static func ocs(_ extrusion: SIMD3<Double>) -> simd_double4x4 {
        let n = simd_length(extrusion) > 0 ? simd_normalize(extrusion) : SIMD3(0, 0, 1)
        if n == SIMD3(0, 0, 1) { return matrix_identity_double4x4 }
        let x = abs(n.x) < 1.0 / 64 && abs(n.y) < 1.0 / 64
            ? simd_normalize(simd_cross(SIMD3(0, 1, 0), n))
            : simd_normalize(simd_cross(SIMD3(0, 0, 1), n))
        let y = simd_normalize(simd_cross(n, x))
        return simd_double4x4(columns: (SIMD4(x, 0), SIMD4(y, 0), SIMD4(n, 0), SIMD4(0, 0, 0, 1)))
    }

    @inline(__always)
    static func apply(_ m: simd_double4x4, _ p: SIMD3<Double>) -> SIMD3<Double> {
        let q = m * SIMD4(p, 1)
        return SIMD3(q.x, q.y, q.z)
    }

    /// $INSUNITS → the unit's name; nil for 0 (unitless) and unknown codes.
    static func units(_ code: Int) -> String? {
        switch code {
        case 1: String(localized: "inches")
        case 2: String(localized: "feet")
        case 3: String(localized: "miles")
        case 4: String(localized: "millimeters")
        case 5: String(localized: "centimeters")
        case 6: String(localized: "meters")
        case 7: String(localized: "kilometers")
        case 8: String(localized: "microinches")
        case 9: String(localized: "mils")
        case 10: String(localized: "yards")
        case 11: String(localized: "angstroms")
        case 12: String(localized: "nanometers")
        case 13: String(localized: "micrometers")
        case 14: String(localized: "decimeters")
        case 15: String(localized: "decameters")
        case 16: String(localized: "hectometers")
        case 17: String(localized: "gigameters")
        case 18: String(localized: "astronomical units")
        case 19: String(localized: "light years")
        case 20: String(localized: "parsecs")
        default: nil
        }
    }
}

/// AutoCAD Color Index → sRGB 0–1. White/black (7), BYBLOCK (0) and BYLAYER (256) have no
/// color of their own: those parts take the palette's.
enum DXFColors {
    static func aci(_ index: Int) -> SIMD3<Float>? {
        switch index {
        case 1: return SIMD3(1, 0, 0)
        case 2: return SIMD3(1, 1, 0)
        case 3: return SIMD3(0, 1, 0)
        case 4: return SIMD3(0, 1, 1)
        case 5: return SIMD3(0, 0, 1)
        case 6: return SIMD3(1, 0, 1)
        case 8: return SIMD3(repeating: 128.0 / 255)
        case 9: return SIMD3(repeating: 192.0 / 255)
        case 10...249:
            // 24 hues 15° apart; per hue, 5 brightness levels, each at full and half saturation.
            let hue = Float(index / 10 - 1) * 15, k = index % 10
            let value: [Float] = [1, 1, 0.8, 0.8, 0.6, 0.6, 0.5, 0.5, 0.3, 0.3]
            return hsv(hue, k % 2 == 0 ? 1 : 0.5, value[k])
        case 250...255:
            let grays: [Float] = [51, 80, 105, 130, 190, 255]
            return SIMD3(repeating: grays[index - 250] / 255)
        default: return nil
        }
    }

    private static func hsv(_ hue: Float, _ saturation: Float, _ value: Float) -> SIMD3<Float> {
        let h = hue / 60, sector = Int(h) % 6, f = h - Float(Int(h))
        let p = value * (1 - saturation), q = value * (1 - saturation * f), t = value * (1 - saturation * (1 - f))
        switch sector {
        case 0: return SIMD3(value, t, p)
        case 1: return SIMD3(q, value, p)
        case 2: return SIMD3(p, value, t)
        case 3: return SIMD3(p, q, value)
        case 4: return SIMD3(t, p, value)
        default: return SIMD3(value, p, q)
        }
    }
}
