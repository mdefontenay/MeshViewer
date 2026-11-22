import Foundation

/// PLY (Stanford), ASCII and binary (both byte orders). One part. Polygons are split into
/// triangles; other elements and properties are skipped.
enum PLYReader {
    enum Encoding { case ascii, littleEndian, bigEndian }

    enum ScalarType {
        case int8, uint8, int16, uint16, int32, uint32, float32, float64

        init?(_ name: String) {
            switch name {
            case "char", "int8": self = .int8
            case "uchar", "uint8": self = .uint8
            case "short", "int16": self = .int16
            case "ushort", "uint16": self = .uint16
            case "int", "int32": self = .int32
            case "uint", "uint32": self = .uint32
            case "float", "float32": self = .float32
            case "double", "float64": self = .float64
            default: return nil
            }
        }

        var size: Int {
            switch self {
            case .int8, .uint8: 1
            case .int16, .uint16: 2
            case .int32, .uint32, .float32: 4
            case .float64: 8
            }
        }

        @inline(__always)
        func load(_ p: UnsafeRawPointer, swap: Bool) -> Double {
            switch self {
            case .int8: Double(p.load(as: Int8.self))
            case .uint8: Double(p.load(as: UInt8.self))
            case .int16: Double(Int16(bitPattern: fix(p.loadUnaligned(as: UInt16.self), swap)))
            case .uint16: Double(fix(p.loadUnaligned(as: UInt16.self), swap))
            case .int32: Double(Int32(bitPattern: fix(p.loadUnaligned(as: UInt32.self), swap)))
            case .uint32: Double(fix(p.loadUnaligned(as: UInt32.self), swap))
            case .float32: Double(Float(bitPattern: fix(p.loadUnaligned(as: UInt32.self), swap)))
            case .float64: Double(bitPattern: fix(p.loadUnaligned(as: UInt64.self), swap))
            }
        }

        @inline(__always)
        private func fix<T: FixedWidthInteger>(_ value: T, _ swap: Bool) -> T { swap ? value.byteSwapped : value }
    }

    struct Property {
        var name: String
        var type: ScalarType
        var countType: ScalarType? // set for list properties
    }

    struct Element {
        var name: String
        var count: Int
        var properties: [Property] = []
        /// Bytes per item in binary files, if no property is a list.
        var fixedSize: Int? {
            properties.contains { $0.countType != nil } ? nil : properties.reduce(0) { $0 + $1.type.size }
        }
    }

    struct Header {
        var encoding: Encoding
        var elements: [Element]
        var dataStart: Int
    }

    /// What to extract while walking the elements.
    private struct Layout {
        var vertexElement: Int
        var xyz: [Int]           // property indices of x, y, z in the vertex element
        var faceElement: Int
        var indexProperty: Int   // the face element's list of vertex indices
        var vertexCount: Int
    }

    static func read(_ file: MappedFile, defaultName: String) throws -> MeshModel {
        guard file.count > 0 else { throw MeshReadError.noTriangles }
        let header = try parseHeader(file)
        guard let vertexElement = header.elements.firstIndex(where: { $0.name == "vertex" }) else {
            throw MeshReadError.badHeader(String(localized: "it has no vertex element."))
        }
        let vertexProperties = header.elements[vertexElement].properties
        let xyz = ["x", "y", "z"].compactMap { axis in
            vertexProperties.firstIndex { $0.name == axis && $0.countType == nil }
        }
        guard xyz.count == 3 else { throw MeshReadError.badHeader(String(localized: "vertices have no x, y and z.")) }
        guard let faceElement = header.elements.firstIndex(where: { $0.name == "face" }),
              let indexProperty = header.elements[faceElement].properties.firstIndex(where: {
                  ($0.name == "vertex_indices" || $0.name == "vertex_index") && $0.countType != nil
              })
        else { throw MeshReadError.noTriangles }

        let layout = Layout(vertexElement: vertexElement, xyz: xyz, faceElement: faceElement,
                            indexProperty: indexProperty, vertexCount: header.elements[vertexElement].count)
        let vertices = SharedArray<Double>(count: layout.vertexCount * 3)
        var corners = TriangleList()
        corners.corners.reserveCapacity(header.elements[faceElement].count * 3)
        switch header.encoding {
        case .ascii:
            try readASCII(file, header, layout, vertices, &corners)
        case .littleEndian, .bigEndian:
            try readBinary(file, header, layout, vertices, &corners)
        }
        guard corners.count > 0 else { throw MeshReadError.noTriangles }
        try Task.checkCancellation()
        return try SurfaceBuilder.build(IndexedCorners(vertices: vertices, corners: SharedArray(corners.corners)),
                                        partNames: [defaultName], runs: [PartRun(firstTriangle: 0, part: 0)],
                                        triangleFlags: TriangleList.joinedFlags([corners]))
    }

    // MARK: - Header

    static func parseHeader(_ file: MappedFile) throws -> Header {
        var cursor = TextCursor(file.base, 0..<file.count)
        guard cursor.word().equals("ply") else { throw MeshReadError.badHeader(String(localized: "it doesn’t start with “ply”.")) }
        cursor.skipLine()
        var encoding: Encoding?
        var elements: [Element] = []
        while !cursor.isAtEnd {
            let keyword = cursor.word()
            if keyword.equals("format") {
                let format = cursor.word()
                if format.equals("ascii") { encoding = .ascii }
                else if format.equals("binary_little_endian") { encoding = .littleEndian }
                else if format.equals("binary_big_endian") { encoding = .bigEndian }
                else { throw MeshReadError.badHeader(String(localized: "unknown format “\(format.text)”.")) }
            } else if keyword.equals("element") {
                let name = cursor.word().text
                guard let count = cursor.integer(), count >= 0 else {
                    throw MeshReadError.badHeader(String(localized: "element “\(name)” has no count."))
                }
                elements.append(Element(name: name, count: count))
            } else if keyword.equals("property") {
                guard !elements.isEmpty else { throw MeshReadError.badHeader(String(localized: "a property comes before any element.")) }
                let typeName = cursor.word().text
                let property: Property?
                if typeName == "list" {
                    let countType = ScalarType(cursor.word().text)
                    let itemType = ScalarType(cursor.word().text)
                    property = countType.flatMap { c in itemType.map { Property(name: cursor.word().text, type: $0, countType: c) } }
                } else {
                    property = ScalarType(typeName).map { Property(name: cursor.word().text, type: $0) }
                }
                guard let property else { throw MeshReadError.badHeader(String(localized: "unknown property type.")) }
                elements[elements.count - 1].properties.append(property)
            } else if keyword.equals("end_header") {
                cursor.skipLine()
                guard let encoding else { throw MeshReadError.badHeader(String(localized: "it has no format line.")) }
                return Header(encoding: encoding, elements: elements, dataStart: cursor.p - file.base)
            }
            cursor.skipLine() // comment, obj_info…
        }
        throw MeshReadError.badHeader(String(localized: "it has no “end_header” line."))
    }

    // MARK: - ASCII

    private static func readASCII(_ file: MappedFile, _ header: Header, _ layout: Layout,
                                  _ vertices: SharedArray<Double>, _ corners: inout TriangleList) throws {
        var cursor = TextCursor(file.base, header.dataStart..<file.count)
        var polygon: [UInt32] = []
        for (e, element) in header.elements.enumerated() {
            let isVertex = e == layout.vertexElement, isFace = e == layout.faceElement
            for item in 0..<element.count {
                let lineStart = cursor.p - file.base
                let fail = {
                    MeshReadError.syntax(line: TextChunks.lineNumber(file.base, offset: lineStart),
                                         message: String(localized: "Expected a “\(element.name)” with \(element.properties.count) values."))
                }
                if cursor.isAtEnd { throw MeshReadError.unexpectedEnd }
                if !isVertex && !isFace {
                    cursor.skipLine()
                    continue
                }
                for (i, property) in element.properties.enumerated() {
                    if property.countType != nil {
                        guard let n = cursor.integer(), n >= 0 else { throw fail() }
                        if isFace && i == layout.indexProperty {
                            polygon.removeAll(keepingCapacity: true)
                            for _ in 0..<n {
                                guard let index = cursor.integer() else { throw fail() }
                                guard index >= 0, index < layout.vertexCount else {
                                    throw MeshReadError.vertexIndexOutOfRange(index: index, vertexCount: layout.vertexCount)
                                }
                                polygon.append(UInt32(index))
                            }
                            appendFan(polygon, to: &corners)
                        } else {
                            for _ in 0..<n { guard cursor.double() != nil else { throw fail() } }
                        }
                    } else {
                        guard let value = cursor.double() else { throw fail() }
                        if isVertex, let axis = layout.xyz.firstIndex(of: i) {
                            vertices[item * 3 + axis] = value
                        }
                    }
                }
                cursor.skipLine()
            }
        }
    }

    // MARK: - Binary

    private static func readBinary(_ file: MappedFile, _ header: Header, _ layout: Layout,
                                   _ vertices: SharedArray<Double>, _ corners: inout TriangleList) throws {
        let swap = header.encoding == .bigEndian
        let base = UnsafeRawPointer(file.base)
        let size = file.count
        var offset = header.dataStart
        var polygon: [UInt32] = []

        for (e, element) in header.elements.enumerated() {
            if e == layout.vertexElement, let stride = element.fixedSize {
                // Fixed-size vertices: convert in parallel.
                guard offset + stride * element.count <= size else { throw MeshReadError.unexpectedEnd }
                var offsets: [(Int, ScalarType)] = []
                for axis in layout.xyz {
                    let at = element.properties[..<axis].reduce(0) { $0 + $1.type.size }
                    offsets.append((at, element.properties[axis].type))
                }
                let start = base + offset
                let ranges = Parallel.ranges(element.count)
                Parallel.forEach(ranges.count) { r in
                    let out = vertices.pointer
                    for v in ranges[r] {
                        let item = start + v * stride
                        for axis in 0..<3 {
                            out[v * 3 + axis] = offsets[axis].1.load(item + offsets[axis].0, swap: swap)
                        }
                    }
                }
                offset += stride * element.count
                continue
            }
            if e != layout.vertexElement && e != layout.faceElement, let stride = element.fixedSize {
                offset += stride * element.count
                continue
            }
            // Items with lists: walk them one by one.
            for item in 0..<element.count {
                for (i, property) in element.properties.enumerated() {
                    if let countType = property.countType {
                        guard offset + countType.size <= size else { throw MeshReadError.unexpectedEnd }
                        let n = Int(countType.load(base + offset, swap: swap))
                        offset += countType.size
                        let itemSize = property.type.size
                        guard n >= 0, offset + n * itemSize <= size else { throw MeshReadError.unexpectedEnd }
                        if e == layout.faceElement && i == layout.indexProperty {
                            polygon.removeAll(keepingCapacity: true)
                            for k in 0..<n {
                                let index = Int(property.type.load(base + offset + k * itemSize, swap: swap))
                                guard index >= 0, index < layout.vertexCount else {
                                    throw MeshReadError.vertexIndexOutOfRange(index: index, vertexCount: layout.vertexCount)
                                }
                                polygon.append(UInt32(index))
                            }
                            appendFan(polygon, to: &corners)
                        }
                        offset += n * itemSize
                    } else {
                        guard offset + property.type.size <= size else { throw MeshReadError.unexpectedEnd }
                        if e == layout.vertexElement, let axis = layout.xyz.firstIndex(of: i) {
                            vertices[item * 3 + axis] = property.type.load(base + offset, swap: swap)
                        }
                        offset += property.type.size
                    }
                }
            }
        }
    }

    /// Splits a polygon into triangles around its first vertex. Faces with fewer than 3 vertices are skipped.
    @inline(__always)
    private static func appendFan(_ polygon: [UInt32], to corners: inout TriangleList) {
        guard polygon.count >= 3 else { return }
        polygon.withUnsafeBufferPointer { corners.appendFan($0.baseAddress!, $0.count, reversed: false) }
    }
}
