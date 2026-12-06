import Foundation

/// The tags of a VTK XML file (DESIGN.md §5.14), found by a small scanner, not an XML parser:
/// an array's text (ASCII, base64) is only located (its closing tag found with `memmem`), and
/// the scan stops at `<AppendedData>`, whose binary data follows.
struct VTKXML {
    struct Element {
        let name: String
        let attributes: [String: String]
        let parent: Int?
        /// The text between the tags (DataArray); nil for empty elements.
        var content: Range<Int>?
    }

    let elements: [Element]
    /// The first byte after `_` in `<AppendedData>`; nil without appended data.
    let appendedStart: Int?
    let appendedBase64: Bool

    /// Scans a mapped file's tags, up to the first `stopAt` tag if given. Throws when it isn't XML.
    init(_ file: MappedFile, stopAt: String? = nil) throws {
        let base = file.base, end = file.count
        var elements: [Element] = []
        var stack: [Int] = []
        var appendedStart: Int?
        var appendedBase64 = false
        var i = 0
        func fail(_ text: String) -> MeshReadError {
            .invalidVTK(String(localized: "“\(file.url.lastPathComponent)” \(text)"))
        }
        scan: while i < end {
            guard let open = memchr(base + i, 0x3C, end - i) else { break } // "<"
            i = UnsafePointer(open.assumingMemoryBound(to: UInt8.self)) - base
            guard i + 1 < end else { break }
            let next = base[i + 1]
            if next == UInt8(ascii: "?") || next == UInt8(ascii: "!") {
                // Declaration or comment.
                let closing: [UInt8] = next == UInt8(ascii: "!") && i + 3 < end && base[i + 2] == 0x2D ? Array("-->".utf8) : Array(">".utf8)
                guard let found = Self.find(closing, base, from: i + 2, end: end) else { throw fail(String(localized: "ends inside a comment.")) }
                i = found + closing.count
                continue
            }
            if next == UInt8(ascii: "/") {
                guard let close = memchr(base + i, 0x3E, end - i) else { throw fail(String(localized: "ends inside a tag.")) }
                i = UnsafePointer(close.assumingMemoryBound(to: UInt8.self)) - base + 1
                _ = stack.popLast()
                continue
            }
            // An opening tag: its name and attributes, to ">" or "/>".
            var k = i + 1
            while k < end, base[k] > 0x20, base[k] != UInt8(ascii: ">"), base[k] != UInt8(ascii: "/") { k += 1 }
            let name = String(decoding: UnsafeBufferPointer(start: base + i + 1, count: k - i - 1), as: UTF8.self)
            var attributes: [String: String] = [:]
            var selfClosing = false
            while true {
                while k < end, base[k] <= 0x20 { k += 1 }
                guard k < end else { throw fail(String(localized: "ends inside the tag <\(name)>.")) }
                if base[k] == UInt8(ascii: ">") { k += 1; break }
                if base[k] == UInt8(ascii: "/") {
                    selfClosing = true
                    k += 1
                    continue
                }
                let keyStart = k
                while k < end, base[k] > 0x20, base[k] != UInt8(ascii: "=") { k += 1 }
                let key = String(decoding: UnsafeBufferPointer(start: base + keyStart, count: k - keyStart), as: UTF8.self)
                while k < end, base[k] <= 0x20 { k += 1 }
                guard k < end, base[k] == UInt8(ascii: "=") else { throw fail(String(localized: "has a damaged tag <\(name)>.")) }
                k += 1
                while k < end, base[k] <= 0x20 { k += 1 }
                guard k < end, base[k] == 0x22 || base[k] == 0x27 else { throw fail(String(localized: "has a damaged tag <\(name)>.")) }
                let quote = base[k]
                k += 1
                let valueStart = k
                while k < end, base[k] != quote { k += 1 }
                guard k < end else { throw fail(String(localized: "ends inside the tag <\(name)>.")) }
                attributes[key] = Self.unescape(String(decoding: UnsafeBufferPointer(start: base + valueStart, count: k - valueStart), as: UTF8.self))
                k += 1
            }
            i = k
            if name == stopAt { break scan }
            elements.append(Element(name: name, attributes: attributes, parent: stack.last, content: nil))
            let index = elements.count - 1
            if name == "AppendedData" {
                appendedBase64 = attributes["encoding"] == "base64"
                guard let underscore = memchr(base + i, 0x5F, end - i) else { throw fail(String(localized: "has no data after <AppendedData>.")) }
                appendedStart = UnsafePointer(underscore.assumingMemoryBound(to: UInt8.self)) - base + 1
                break scan
            }
            if selfClosing { continue }
            if name == "DataArray" || name == "Array" {
                // The text up to the closing tag, located only.
                let closing = Array("</\(name)".utf8)
                guard let found = Self.find(closing, base, from: i, end: end) else { throw fail(String(localized: "ends inside an array.")) }
                elements[index].content = i..<found
                guard let close = memchr(base + found, 0x3E, end - found) else { throw fail(String(localized: "ends inside a tag.")) }
                i = UnsafePointer(close.assumingMemoryBound(to: UInt8.self)) - base + 1
                continue
            }
            stack.append(index)
        }
        guard elements.first(where: { $0.name == "VTKFile" }) != nil else {
            throw MeshReadError.invalidVTK(String(localized: "“\(file.url.lastPathComponent)” has no <VTKFile> element."))
        }
        self.elements = elements
        self.appendedStart = appendedStart
        self.appendedBase64 = appendedBase64
    }

    func children(of parent: Int?, named name: String? = nil) -> [Int] {
        elements.indices.filter { elements[$0].parent == parent && (name == nil || elements[$0].name == name) }
    }

    var root: Element? { elements.first { $0.name == "VTKFile" } }

    private static func find(_ needle: [UInt8], _ base: UnsafePointer<UInt8>, from: Int, end: Int) -> Int? {
        guard from < end else { return nil }
        return needle.withUnsafeBytes { n in
            memmem(base + from, end - from, n.baseAddress!, n.count).map { UnsafePointer($0.assumingMemoryBound(to: UInt8.self)) - base }
        }
    }

    private static func unescape(_ s: String) -> String {
        guard s.contains("&") else { return s }
        return s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}

/// VTK XML files: `.vtu` and `.vtp` pieces (DESIGN.md §5.14).
enum VTKXMLReader {
    /// What every array of a file shares: its byte order, size headers and compressor.
    private struct Context {
        let file: MappedFile
        let xml: VTKXML
        let bigEndian: Bool
        let header64: Bool
        let compressor: VTKCompressor?

        init(_ file: MappedFile, _ xml: VTKXML) throws {
            self.file = file
            self.xml = xml
            let root = xml.root?.attributes ?? [:]
            bigEndian = root["byte_order"] == "BigEndian"
            header64 = root["header_type"] == "UInt64"
            switch root["compressor"] {
            case nil, "": compressor = nil
            case "vtkZLibDataCompressor": compressor = .zlib
            case "vtkLZ4DataCompressor": compressor = .lz4
            case "vtkLZMADataCompressor": compressor = .lzma
            case let other?:
                throw MeshReadError.unsupportedVTK(String(localized: "“\(file.url.lastPathComponent)” is compressed with \(other), which isn’t one of zlib, LZ4 and LZMA."))
            }
        }

        /// A `DataArray` element, located; nil for types Mesh Viewer leaves out (bits).
        func array(_ e: Int, count: Int?) throws -> VTKArray? {
            let element = xml.elements[e]
            let a = element.attributes
            let isString = a["type"] == "String"
            guard let scalar = isString ? .uint8 : a["type"].flatMap(VTKScalarType.init(xml:)) else { return nil }
            let components = max(Int(a["NumberOfComponents"] ?? "1") ?? 1, 1)
            let valueCount = isString ? nil : a["NumberOfTuples"].flatMap(Int.init).map { $0 * components } ?? count.map { $0 * components }
            let encoding: VTKEncoding
            switch a["format"] ?? "ascii" {
            case "ascii":
                encoding = .ascii(element.content ?? 0..<0)
            case "binary":
                encoding = .inlineBase64(element.content ?? 0..<0)
            case "appended":
                guard let start = xml.appendedStart, let offset = a["offset"].flatMap(Int.init) else {
                    throw MeshReadError.invalidVTK(String(localized: "“\(file.url.lastPathComponent)”: the array “\(a["Name"] ?? "")” has no appended data."))
                }
                encoding = xml.appendedBase64 ? .appendedBase64(offset: start + offset) : .appendedRaw(offset: start + offset)
            case let other:
                throw MeshReadError.unsupportedVTK(String(localized: "“\(file.url.lastPathComponent)” has data in the format “\(other)”."))
            }
            return VTKArray(name: a["Name"] ?? "", type: scalar, components: components, valueCount: valueCount,
                            encoding: encoding, file: file, bigEndian: bigEndian, header64: header64,
                            compressor: isString ? nil : compressor)
        }

        func arrays(in parent: Int?, count: Int?) throws -> [VTKArray] {
            guard let parent else { return [] }
            return try xml.children(of: parent).compactMap { try array($0, count: count) }
        }
    }

    /// The `TIME` the file's field data gives, reading its tags only up to the first piece.
    static func fieldTime(_ file: MappedFile) throws -> Double? {
        var xml = try VTKXML(file, stopAt: "Piece")
        if xml.elements.contains(where: { $0.attributes["format"] == "appended" }) {
            xml = try VTKXML(file) // the data's start is after every tag (no inline data to jump over then)
        }
        let context = try Context(file, xml)
        let fields = try xml.elements.indices.filter { xml.elements[$0].name == "FieldData" }
            .flatMap { try context.arrays(in: $0, count: nil) }
        let piece = VTKPiece(kind: .polyData, file: file, pointCount: 0, cellCount: 0, points: nil,
                             pointData: [], cellData: [], fieldData: fields)
        return piece.time()
    }

    /// The pieces of an unstructured grid or polydata file, located.
    static func pieces(_ file: MappedFile) throws -> [VTKPiece] {
        let xml = try VTKXML(file)
        guard let root = xml.root, let rootIndex = xml.elements.firstIndex(where: { $0.name == "VTKFile" }) else { return [] }
        let type = root.attributes["type"] ?? ""
        let kind: VTKPiece.Kind
        switch type {
        case "UnstructuredGrid": kind = .unstructuredGrid
        case "PolyData": kind = .polyData
        case "PUnstructuredGrid", "PPolyData":
            throw MeshReadError.unsupportedVTK(String(localized: "“\(file.url.lastPathComponent)” is a parallel file (\(type)); open its pieces, or a .vtm or .pvd file that lists them."))
        default:
            throw MeshReadError.unsupportedVTK(String(localized: "“\(file.url.lastPathComponent)” holds a \(type.isEmpty ? "dataset" : type) (only unstructured grids and polydata are read)."))
        }
        let context = try Context(file, xml)
        func array(_ e: Int, count: Int?) throws -> VTKArray? { try context.array(e, count: count) }
        func arrays(in parent: Int?, count: Int?) throws -> [VTKArray] { try context.arrays(in: parent, count: count) }
        func named(_ list: [VTKArray], _ name: String) -> VTKArray? { list.first { $0.name == name } }

        guard let dataset = xml.children(of: rootIndex, named: type).first else { return [] }
        let datasetFields = try arrays(in: xml.children(of: dataset, named: "FieldData").first, count: nil)
        return try xml.children(of: dataset, named: "Piece").map { p in
            let a = xml.elements[p].attributes
            func number(_ key: String) -> Int { Int(a[key] ?? "0") ?? 0 }
            let pointCount = number("NumberOfPoints")
            let pointsElement = xml.children(of: p, named: "Points").first
            let points = try pointsElement.flatMap { try xml.children(of: $0).first.flatMap { try array($0, count: pointCount) } }
            let fields = try datasetFields + arrays(in: xml.children(of: p, named: "FieldData").first, count: nil)
            switch kind {
            case .unstructuredGrid:
                let cellCount = number("NumberOfCells")
                let cellArrays = try arrays(in: xml.children(of: p, named: "Cells").first, count: nil)
                var grid: VTKPiece.GridCells?
                if let c = named(cellArrays, "connectivity"), let o = named(cellArrays, "offsets"), let t = named(cellArrays, "types") {
                    var polyhedra: VTKPiece.Polyhedra?
                    if let faces = named(cellArrays, "faces"), let faceOffsets = named(cellArrays, "faceoffsets") {
                        polyhedra = .stream(faces: faces, faceOffsets: faceOffsets)
                    } else if let fc = named(cellArrays, "FaceConnectivity"), let fo = named(cellArrays, "FaceOffsets"),
                              let pf = named(cellArrays, "PolyhedronToFaces"), let po = named(cellArrays, "PolyhedronOffsets") {
                        polyhedra = .lists(connectivity: fc, offsets: fo, cellFaces: pf, cellOffsets: po)
                    }
                    grid = .xml(connectivity: c, offsets: o, types: t, polyhedra: polyhedra)
                } else if cellCount > 0 {
                    throw MeshReadError.invalidVTK(String(localized: "“\(file.url.lastPathComponent)” has cells without connectivity, offsets or types."))
                }
                return VTKPiece(kind: kind, file: file, pointCount: pointCount, cellCount: cellCount, points: points, grid: grid,
                                pointData: try arrays(in: xml.children(of: p, named: "PointData").first, count: pointCount),
                                cellData: try arrays(in: xml.children(of: p, named: "CellData").first, count: cellCount),
                                fieldData: fields)
            case .polyData:
                func cells(_ element: String, _ key: String) throws -> (Int, VTKPiece.PolyCells?) {
                    let count = number(key)
                    let list = try arrays(in: xml.children(of: p, named: element).first, count: nil)
                    guard count > 0, let c = named(list, "connectivity"), let o = named(list, "offsets") else { return (count, nil) }
                    return (count, .xml(connectivity: c, offsets: o))
                }
                let verts = try cells("Verts", "NumberOfVerts"), lines = try cells("Lines", "NumberOfLines")
                let polys = try cells("Polys", "NumberOfPolys"), strips = try cells("Strips", "NumberOfStrips")
                let cellCount = verts.0 + lines.0 + polys.0 + strips.0
                return VTKPiece(kind: kind, file: file, pointCount: pointCount, cellCount: cellCount, points: points,
                                verts: verts, lines: lines, polys: polys, strips: strips,
                                pointData: try arrays(in: xml.children(of: p, named: "PointData").first, count: pointCount),
                                cellData: try arrays(in: xml.children(of: p, named: "CellData").first, count: cellCount),
                                fieldData: fields)
            }
        }
    }

    /// The datasets a `.vtm` file lists, depth first, each with its block's name (or its file's).
    static func multiBlock(_ file: MappedFile) throws -> [(name: String, url: URL)] {
        let xml = try VTKXML(file)
        let folder = file.url.deletingLastPathComponent()
        var out: [(String, URL)] = []
        func walk(_ parent: Int?, path: [String]) {
            for e in xml.children(of: parent) {
                let element = xml.elements[e]
                let name = element.attributes["name"] ?? ""
                if element.name == "DataSet" {
                    guard let path = element.attributes["file"], !path.isEmpty else { continue } // an empty block
                    let url = folder.appending(path: path)
                    out.append((name.isEmpty ? url.deletingPathExtension().lastPathComponent : name, url))
                } else {
                    walk(e, path: path + [name])
                }
            }
        }
        guard let rootIndex = xml.elements.firstIndex(where: { $0.name == "VTKFile" }) else { return [] }
        let type = xml.elements[rootIndex].attributes["type"] ?? ""
        guard type == "vtkMultiBlockDataSet" || type == "vtkPartitionedDataSetCollection" || type == "vtkPartitionedDataSet" else {
            throw MeshReadError.unsupportedVTK(String(localized: "“\(file.url.lastPathComponent)” holds a \(type) (a multiblock file was expected)."))
        }
        walk(rootIndex, path: [])
        return out
    }

    /// A `.pvd` collection: each dataset's time, part and file, in the file's order.
    static func collection(_ file: MappedFile) throws -> [(time: Double?, part: Int, name: String, url: URL)] {
        let xml = try VTKXML(file)
        guard xml.root?.attributes["type"] == "Collection" else {
            throw MeshReadError.invalidVTK(String(localized: "“\(file.url.lastPathComponent)” isn’t a collection (.pvd) file."))
        }
        let folder = file.url.deletingLastPathComponent()
        return xml.elements.compactMap { element in
            guard element.name == "DataSet", let path = element.attributes["file"], !path.isEmpty else { return nil }
            let url = folder.appending(path: path)
            return (element.attributes["timestep"].flatMap { Double($0.trimmingCharacters(in: .whitespaces)) },
                    Int(element.attributes["part"] ?? "0") ?? 0,
                    element.attributes["name"] ?? url.deletingPathExtension().lastPathComponent, url)
        }
    }
}
