import Foundation

/// Legacy `.vtk` files (DESIGN.md §5.14): ASCII or binary (big-endian), unstructured grids and
/// polydata, the cell layout before 5.1 (`CELLS n size`: each cell's size then its points) and
/// 5.1's (`OFFSETS`, `CONNECTIVITY`). One walk over the keywords locates every array: binary ones
/// are jumped over by their size, text ones by counting their numbers (never parsed here).
enum VTKLegacyReader {
    static func piece(_ file: MappedFile) throws -> VTKPiece {
        let name = file.url.lastPathComponent
        func invalid(_ text: String) -> MeshReadError { .invalidVTK(String(localized: "“\(name)” \(text)")) }
        var s = Scanner(base: file.base, end: file.count)
        let version = s.line()
        guard version.lowercased().hasPrefix("# vtk datafile") else { throw invalid(String(localized: "doesn’t start with “# vtk DataFile”.")) }
        _ = s.line() // title
        let format = s.line().trimmingCharacters(in: .whitespaces).uppercased()
        guard format == "ASCII" || format == "BINARY" else { throw invalid(String(localized: "is neither ASCII nor BINARY.")) }
        let binary = format == "BINARY"
        guard s.word()?.uppercased() == "DATASET", let datasetType = s.word()?.uppercased() else {
            throw invalid(String(localized: "has no DATASET line."))
        }
        let kind: VTKPiece.Kind
        switch datasetType {
        case "UNSTRUCTURED_GRID": kind = .unstructuredGrid
        case "POLYDATA": kind = .polyData
        default:
            throw MeshReadError.unsupportedVTK(String(localized: "“\(name)” holds a \(datasetType.lowercased()) (only unstructured grids and polydata are read)."))
        }
        s.skipLine()

        /// An array whose header line was just read: its data located, the scanner moved past it.
        func array(_ arrayName: String, type: VTKScalarType, values: Int, components: Int = 1) throws -> VTKArray {
            let encoding: VTKEncoding
            if binary {
                let start = s.at
                guard start + values * type.size <= file.count else { throw invalid(String(localized: "ends inside “\(arrayName)”.")) }
                s.at = start + values * type.size
                encoding = .raw(offset: start)
            } else {
                guard let range = s.skipWords(values) else { throw invalid(String(localized: "ends inside “\(arrayName)”.")) }
                encoding = .ascii(range)
            }
            return VTKArray(name: arrayName, type: type, components: components, valueCount: values, encoding: encoding,
                            file: file, bigEndian: true, header64: false, compressor: nil)
        }
        func scalar(_ word: String?) throws -> VTKScalarType {
            guard let word, let type = VTKScalarType(legacy: word) else {
                throw MeshReadError.unsupportedVTK(String(localized: "“\(name)” has data of the type “\(word ?? "")”."))
            }
            return type
        }
        func count(_ word: String?) throws -> Int {
            guard let word, let n = Int(word), n >= 0 else { throw invalid(String(localized: "has a count that isn’t a number: “\(word ?? "")”.")) }
            return n
        }
        /// After a `CELLS`-like line: `n size` then either the old layout or 5.1's OFFSETS and CONNECTIVITY.
        func cellLists(_ keyword: String) throws -> (count: Int, old: VTKArray?, offsets: VTKArray?, connectivity: VTKArray?) {
            let first = try count(s.word()), second = try count(s.word())
            s.skipLine()
            let mark = s.at
            if s.word()?.uppercased() == "OFFSETS" {
                let offsetType = try scalar(s.word())
                s.skipLine()
                let offsets = try array("offsets", type: offsetType, values: first)
                guard s.word()?.uppercased() == "CONNECTIVITY" else { throw invalid(String(localized: "has OFFSETS without CONNECTIVITY.")) }
                let connectivityType = try scalar(s.word())
                s.skipLine()
                let connectivity = try array("connectivity", type: connectivityType, values: second)
                return (max(first - 1, 0), nil, offsets, connectivity)
            }
            s.at = mark
            return (first, try array(keyword.lowercased(), type: .int32, values: second), nil, nil)
        }

        var points: VTKArray?
        var pointCount = 0
        var grid: VTKPiece.GridCells?
        var cellCount = 0
        var cellTypes: VTKArray?
        var gridCells: (count: Int, old: VTKArray?, offsets: VTKArray?, connectivity: VTKArray?)?
        var poly: [String: (Int, VTKPiece.PolyCells?)] = [:]
        var pointData: [VTKArray] = [], cellData: [VTKArray] = [], fieldData: [VTKArray] = []
        var section = 0 // 0: dataset (field data), 1: point data, 2: cell data
        var sectionCount = 0

        /// A FIELD block's arrays.
        func field() throws -> [VTKArray] {
            _ = s.word() // its name
            let n = try count(s.word())
            s.skipLine()
            var out: [VTKArray] = []
            for _ in 0..<n {
                guard let arrayName = s.word() else { break }
                if arrayName == "NULL_ARRAY" { s.skipLine(); continue }
                let components = try count(s.word()), tuples = try count(s.word())
                let type = try scalar(s.word())
                s.skipLine()
                out.append(try array(Self.unescape(arrayName), type: type, values: components * tuples, components: components))
            }
            return out
        }

        while let keyword = s.word()?.uppercased() {
            switch keyword {
            case "FIELD":
                let arrays = try field()
                switch section {
                case 1: pointData += arrays
                case 2: cellData += arrays
                default: fieldData += arrays
                }
            case "POINTS":
                pointCount = try count(s.word())
                let type = try scalar(s.word())
                s.skipLine()
                points = try array("Points", type: type, values: pointCount * 3, components: 3)
            case "METADATA":
                // Information lines up to an empty line.
                s.skipLine()
                while !s.isAtEnd, !s.line().trimmingCharacters(in: .whitespaces).isEmpty {}
            case "CELLS":
                gridCells = try cellLists("cells")
            case "CELL_TYPES":
                let n = try count(s.word())
                s.skipLine()
                cellTypes = try array("types", type: .int32, values: n)
            case "VERTICES", "LINES", "POLYGONS", "TRIANGLE_STRIPS":
                let lists = try cellLists(keyword)
                let cells: VTKPiece.PolyCells? = lists.old.map { .legacy($0) }
                    ?? lists.offsets.flatMap { o in lists.connectivity.map { .legacyOffsets(offsets: o, connectivity: $0) } }
                poly[keyword] = (lists.count, cells)
            case "POINT_DATA", "CELL_DATA":
                section = keyword == "POINT_DATA" ? 1 : 2
                sectionCount = try count(s.word())
                s.skipLine()
            case "SCALARS":
                let arrayName = Self.unescape(s.word() ?? "")
                let type = try scalar(s.word())
                let rest = s.line().split(separator: " ")
                let components = rest.first.flatMap { Int($0) } ?? 1
                let mark = s.at
                if s.word()?.uppercased() == "LOOKUP_TABLE" { s.skipLine() } else { s.at = mark }
                let a = try array(arrayName, type: type, values: sectionCount * components, components: components)
                if section == 1 { pointData.append(a) } else if section == 2 { cellData.append(a) }
            case "VECTORS", "NORMALS", "TENSORS", "TENSORS6":
                let arrayName = Self.unescape(s.word() ?? "")
                let type = try scalar(s.word())
                s.skipLine()
                let components = keyword == "TENSORS" ? 9 : keyword == "TENSORS6" ? 6 : 3
                let a = try array(arrayName, type: type, values: sectionCount * components, components: components)
                if section == 1 { pointData.append(a) } else if section == 2 { cellData.append(a) }
            case "TEXTURE_COORDINATES":
                _ = s.word()
                let dimension = try count(s.word())
                let type = try scalar(s.word())
                s.skipLine()
                _ = try array("texture", type: type, values: sectionCount * dimension) // skipped
            case "COLOR_SCALARS":
                _ = s.word()
                let n = try count(s.word())
                s.skipLine()
                _ = try array("colors", type: binary ? .uint8 : .float32, values: sectionCount * n) // skipped
            case "LOOKUP_TABLE":
                _ = s.word()
                let n = try count(s.word())
                s.skipLine()
                _ = try array("table", type: binary ? .uint8 : .float32, values: n * 4) // skipped
            default:
                throw invalid(String(localized: "has an unknown keyword “\(keyword)”."))
            }
        }

        switch kind {
        case .unstructuredGrid:
            if let gridCells {
                cellCount = gridCells.count
                guard let cellTypes else { throw invalid(String(localized: "has CELLS without CELL_TYPES.")) }
                if let old = gridCells.old {
                    grid = .legacy(cells: old, types: cellTypes)
                } else if let offsets = gridCells.offsets, let connectivity = gridCells.connectivity {
                    grid = .legacyOffsets(offsets: offsets, connectivity: connectivity, types: cellTypes)
                }
            }
            return VTKPiece(kind: kind, file: file, pointCount: pointCount, cellCount: cellCount, points: points, grid: grid,
                            pointData: pointData, cellData: cellData, fieldData: fieldData)
        case .polyData:
            let verts = poly["VERTICES"] ?? (0, nil), lines = poly["LINES"] ?? (0, nil)
            let polys = poly["POLYGONS"] ?? (0, nil), strips = poly["TRIANGLE_STRIPS"] ?? (0, nil)
            return VTKPiece(kind: kind, file: file, pointCount: pointCount, cellCount: verts.0 + lines.0 + polys.0 + strips.0,
                            points: points, verts: verts, lines: lines, polys: polys, strips: strips,
                            pointData: pointData, cellData: cellData, fieldData: fieldData)
        }
    }

    /// The `TIME` of a FIELD block right after the DATASET line (where VTK writes it), reading only
    /// the first lines; nil if there's none.
    static func headerTime(_ file: MappedFile) throws -> Double? {
        var s = Scanner(base: file.base, end: min(file.count, 64 * 1024))
        _ = s.line()
        _ = s.line()
        let binary = s.line().trimmingCharacters(in: .whitespaces).uppercased() == "BINARY"
        guard s.word()?.uppercased() == "DATASET" else { return nil }
        s.skipLine()
        guard s.word()?.uppercased() == "FIELD" else { return nil }
        _ = s.word()
        guard let n = s.word().flatMap(Int.init) else { return nil }
        s.skipLine()
        for _ in 0..<n {
            guard let name = s.word(), let components = s.word().flatMap(Int.init), let tuples = s.word().flatMap(Int.init),
                  let type = s.word().flatMap(VTKScalarType.init(legacy:)) else { return nil }
            s.skipLine()
            let start = s.at
            if ["TIME", "TimeValue", "time"].contains(name), components * tuples >= 1 {
                let encoding: VTKEncoding = binary ? .raw(offset: start) : .ascii(start..<(s.skipWords(1)?.upperBound ?? start))
                let array = VTKArray(name: name, type: type, components: 1, valueCount: 1, encoding: encoding, file: file,
                                     bigEndian: true, header64: false, compressor: nil)
                let value = try array.doubles()[0]
                return value.isFinite ? value : nil
            }
            if binary { s.at = start + components * tuples * type.size } else { _ = s.skipWords(components * tuples) }
        }
        return nil
    }

    /// Legacy names write special characters as `%XX`.
    static func unescape(_ s: String) -> String {
        guard s.contains("%") else { return s }
        return s.removingPercentEncoding ?? s
    }

    /// Words and lines of the header text; data is jumped over.
    struct Scanner {
        let base: UnsafePointer<UInt8>
        let end: Int
        var at = 0

        var isAtEnd: Bool { at >= end }

        /// The next word, across line ends; nil at the end.
        mutating func word() -> String? {
            while at < end, base[at] <= 0x20 { at += 1 }
            guard at < end else { return nil }
            let start = at
            while at < end, base[at] > 0x20 { at += 1 }
            return String(decoding: UnsafeBufferPointer(start: base + start, count: at - start), as: UTF8.self)
        }

        /// The rest of the current line (without its end); moves to the next line.
        mutating func line() -> String {
            let start = at
            while at < end, base[at] != 0x0A { at += 1 }
            var stop = at
            if stop > start, base[stop - 1] == 0x0D { stop -= 1 }
            if at < end { at += 1 }
            return String(decoding: UnsafeBufferPointer(start: base + start, count: stop - start), as: UTF8.self)
        }

        mutating func skipLine() {
            if let newline = memchr(base + at, 0x0A, end - at) {
                at = UnsafePointer(newline.assumingMemoryBound(to: UInt8.self)) - base + 1
            } else {
                at = end
            }
        }

        /// Jumps over `n` words (numbers): their range; nil if the text ends first.
        mutating func skipWords(_ n: Int) -> Range<Int>? {
            while at < end, base[at] <= 0x20 { at += 1 }
            let start = at
            var left = n
            while left > 0 {
                while at < end, base[at] <= 0x20 { at += 1 }
                guard at < end else { return nil }
                while at < end, base[at] > 0x20 { at += 1 }
                left -= 1
            }
            return start..<at
        }
    }
}
