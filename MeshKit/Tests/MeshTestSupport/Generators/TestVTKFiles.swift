import Compression
import Foundation
import zlib

/// VTK files written by the tests (DESIGN.md §5.14), every variant from one description: a box of
/// `n × n × n` hexahedra (unit cells, points numbered x fastest), its six sides as quads, fields
/// p = x + 2y + 3z + step per point, U = (1, 2, 3) × (step + 1) per point, T = cell + step per cell,
/// and TIME = step / 10 in the field data.
public enum TestVTKFiles {
    public enum Format: Sendable, CaseIterable {
        case ascii, base64, appendedRaw, appendedBase64
    }

    public enum Compressor: String, Sendable, CaseIterable {
        case zlib = "vtkZLibDataCompressor", lz4 = "vtkLZ4DataCompressor", lzma = "vtkLZMADataCompressor"
    }

    public struct XMLOptions: Sendable {
        public var format = Format.appendedRaw
        public var compressor: Compressor?
        public var header64 = false
        public var bigEndian = false
        /// Compression block size (small, so arrays take several blocks).
        public var blockSize = 256
        public init() {}
    }

    /// An array: VTK type name ("Float32"), components, values.
    public struct Array: Sendable {
        public var name: String
        public var type: String
        public var components: Int
        public var values: [Double]
        public init(_ name: String, _ type: String, _ components: Int = 1, _ values: [Double]) {
            self.name = name
            self.type = type
            self.components = components
            self.values = values
        }
    }

    /// A dataset: points, cells (VTK type and points each), point, cell and field data.
    public struct Dataset: Sendable {
        public var points: [Double]
        public var cells: [(type: UInt8, points: [Int])]
        public var pointData: [Array] = []
        public var cellData: [Array] = []
        public var fieldData: [Array] = []
        public var polyhedronFaces: [Int: [[Int]]] = [:] // cell → faces (type 42)
        public init(points: [Double], cells: [(type: UInt8, points: [Int])]) {
            self.points = points
            self.cells = cells
        }
        public var pointCount: Int { points.count / 3 }
    }

    // MARK: - The box

    public static func boxPoint(_ i: Int, _ j: Int, _ k: Int, n: Int) -> Int { i + (n + 1) * (j + (n + 1) * k) }

    /// `n³` hexahedra with the fields of `step`.
    public static func box(n: Int = 2, step: Int = 0, offset: Double = 0) -> Dataset {
        var points: [Double] = []
        for k in 0...n { for j in 0...n { for i in 0...n { points += [Double(i) + offset, Double(j), Double(k)] } } }
        var cells: [(UInt8, [Int])] = []
        for k in 0..<n { for j in 0..<n { for i in 0..<n {
            let p = { (a: Int, b: Int, c: Int) in boxPoint(i + a, j + b, k + c, n: n) }
            cells.append((12, [p(0, 0, 0), p(1, 0, 0), p(1, 1, 0), p(0, 1, 0), p(0, 0, 1), p(1, 0, 1), p(1, 1, 1), p(0, 1, 1)]))
        } } }
        var d = Dataset(points: points, cells: cells)
        addFields(&d, step: step)
        return d
    }

    /// The box's six sides as quads (one polydata patch each, or all together), wound outward.
    public static func boxSides(n: Int = 2, step: Int = 0, sides: [Int] = Swift.Array(0..<6)) -> Dataset {
        var points: [Double] = []
        for k in 0...n { for j in 0...n { for i in 0...n { points += [Double(i), Double(j), Double(k)] } } }
        var cells: [(UInt8, [Int])] = []
        let p = { (i: Int, j: Int, k: Int) in boxPoint(i, j, k, n: n) }
        for side in sides {
            for a in 0..<n { for b in 0..<n {
                let quad: [Int]
                switch side {
                case 0: quad = [p(0, a, b), p(0, a, b + 1), p(0, a + 1, b + 1), p(0, a + 1, b)] // x min
                case 1: quad = [p(n, a, b), p(n, a + 1, b), p(n, a + 1, b + 1), p(n, a, b + 1)] // x max
                case 2: quad = [p(a, 0, b), p(a + 1, 0, b), p(a + 1, 0, b + 1), p(a, 0, b + 1)] // y min
                case 3: quad = [p(a, n, b), p(a, n, b + 1), p(a + 1, n, b + 1), p(a + 1, n, b)] // y max
                case 4: quad = [p(a, b, 0), p(a, b + 1, 0), p(a + 1, b + 1, 0), p(a + 1, b, 0)] // z min
                default: quad = [p(a, b, n), p(a + 1, b, n), p(a + 1, b + 1, n), p(a, b + 1, n)] // z max
                }
                cells.append((9, quad))
            } }
        }
        var d = Dataset(points: points, cells: cells)
        addFields(&d, step: step)
        return d
    }

    public static func p(_ x: Double, _ y: Double, _ z: Double, step: Int) -> Double { x + 2 * y + 3 * z + Double(step) }

    private static func addFields(_ d: inout Dataset, step: Int) {
        let n = d.pointCount
        d.pointData = [
            Array("p", "Float32", 1, (0..<n).map { p(d.points[$0 * 3], d.points[$0 * 3 + 1], d.points[$0 * 3 + 2], step: step) }),
            Array("U", "Float64", 3, (0..<n).flatMap { _ in [1, 2, 3].map { Double($0 * (step + 1)) } }),
            Array("id", "Int32", 1, (0..<n).map(Double.init)), // an integer array: never a field
        ]
        d.cellData = [Array("T", "Float32", 1, d.cells.indices.map { Double($0 + step) })]
        d.fieldData = [Array("TIME", "Float64", 1, [Double(step) / 10])]
    }

    // MARK: - XML

    /// A `.vtu` (cells as given) or `.vtp` (cells as polygons) file.
    public static func xml(_ d: Dataset, polyData: Bool = false, _ o: XMLOptions = XMLOptions()) -> Data {
        var appended = Data()
        func dataArray(_ a: Array, nameAttribute: Bool = true) -> String {
            let header = "<DataArray type=\"\(a.type)\"\(nameAttribute ? " Name=\"\(a.name)\"" : "") NumberOfComponents=\"\(a.components)\""
            if o.format == .ascii {
                let text = a.values.map { $0 == $0.rounded() && abs($0) < 1e15 ? String(Int64($0)) : String($0) }.joined(separator: " ")
                return header + " format=\"ascii\">\n" + text + "\n</DataArray>\n"
            }
            let bytes = encode(a, o)
            switch o.format {
            case .base64:
                return header + " format=\"binary\">\n" + bytes + "\n</DataArray>\n"
            default:
                let offset = appended.count
                appended.append(contentsOf: o.format == .appendedBase64 ? Data(bytes.utf8) : raw(a, o))
                return header + " format=\"appended\" offset=\"\(offset)\"/>\n"
            }
        }
        var connectivity: [Double] = [], offsets: [Double] = [], types: [Double] = []
        var faces: [Double] = [], faceOffsets: [Double] = []
        for (c, cell) in d.cells.enumerated() {
            connectivity += cell.points.map(Double.init)
            offsets.append(Double(connectivity.count))
            types.append(Double(cell.type))
            if let f = d.polyhedronFaces[c] {
                faces.append(Double(f.count))
                for face in f { faces.append(Double(face.count)); faces += face.map(Double.init) }
                faceOffsets.append(Double(faces.count))
            } else {
                faceOffsets.append(-1)
            }
        }
        let kind = polyData ? "PolyData" : "UnstructuredGrid"
        var s = "<?xml version=\"1.0\"?>\n<!-- written by the tests -->\n"
        s += "<VTKFile type=\"\(kind)\" version=\"1.0\" byte_order=\"\(o.bigEndian ? "BigEndian" : "LittleEndian")\" header_type=\"\(o.header64 ? "UInt64" : "UInt32")\""
        if let c = o.compressor { s += " compressor=\"\(c.rawValue)\"" }
        s += ">\n<\(kind)>\n"
        if !d.fieldData.isEmpty { s += "<FieldData>\n" + d.fieldData.map { dataArray($0) }.joined() + "</FieldData>\n" }
        s += polyData ? "<Piece NumberOfPoints=\"\(d.pointCount)\" NumberOfPolys=\"\(d.cells.count)\">\n"
            : "<Piece NumberOfPoints=\"\(d.pointCount)\" NumberOfCells=\"\(d.cells.count)\">\n"
        s += "<PointData>\n" + d.pointData.map { dataArray($0) }.joined() + "</PointData>\n"
        s += "<CellData>\n" + d.cellData.map { dataArray($0) }.joined() + "</CellData>\n"
        s += "<Points>\n" + dataArray(Array("Points", "Float64", 3, d.points), nameAttribute: false) + "</Points>\n"
        if polyData {
            s += "<Polys>\n" + dataArray(Array("connectivity", "Int64", 1, connectivity)) + dataArray(Array("offsets", "Int64", 1, offsets)) + "</Polys>\n"
        } else {
            s += "<Cells>\n" + dataArray(Array("connectivity", "Int32", 1, connectivity)) + dataArray(Array("offsets", "Int32", 1, offsets))
                + dataArray(Array("types", "UInt8", 1, types))
            if !d.polyhedronFaces.isEmpty {
                s += dataArray(Array("faces", "Int64", 1, faces)) + dataArray(Array("faceoffsets", "Int64", 1, faceOffsets))
            }
            s += "</Cells>\n"
        }
        s += "</Piece>\n</\(kind)>\n"
        var out = Data(s.utf8)
        if o.format == .appendedRaw || o.format == .appendedBase64 {
            out += Data("<AppendedData encoding=\"\(o.format == .appendedRaw ? "raw" : "base64")\">\n   _".utf8)
            out += appended
            out += Data("\n</AppendedData>\n".utf8)
        }
        out += Data("</VTKFile>\n".utf8)
        return out
    }

    /// The array's values in the file's byte order.
    static func values(_ a: Array, bigEndian: Bool) -> Data {
        var d = Data()
        func put<T: FixedWidthInteger>(_ v: T) { var x = bigEndian ? v.bigEndian : v.littleEndian; d.append(Data(bytes: &x, count: MemoryLayout<T>.size)) }
        for v in a.values {
            switch a.type {
            case "Float32": put(Float(v).bitPattern)
            case "Float64": put(v.bitPattern)
            case "Int32": put(Int32(v))
            case "Int64": put(Int64(v))
            case "UInt8": put(UInt8(v))
            default: fatalError("type \(a.type)")
            }
        }
        return d
    }

    private static func header(_ values: [Int], _ o: XMLOptions) -> Data {
        var d = Data()
        for v in values {
            if o.header64 { var x = o.bigEndian ? UInt64(v).bigEndian : UInt64(v).littleEndian; d.append(Data(bytes: &x, count: 8)) }
            else { var x = o.bigEndian ? UInt32(v).bigEndian : UInt32(v).littleEndian; d.append(Data(bytes: &x, count: 4)) }
        }
        return d
    }

    /// Raw appended bytes: size header and data, or compression header and blocks.
    private static func raw(_ a: Array, _ o: XMLOptions) -> Data {
        let data = values(a, bigEndian: o.bigEndian)
        guard let c = o.compressor else { return header([data.count], o) + data }
        let (head, blocks) = compressed(data, c, o)
        return head + blocks
    }

    /// Base64: uncompressed as one stream (header and data); compressed with the header encoded on its own, as VTK does.
    private static func encode(_ a: Array, _ o: XMLOptions) -> String {
        let data = values(a, bigEndian: o.bigEndian)
        guard let c = o.compressor else { return (header([data.count], o) + data).base64EncodedString() }
        let (head, blocks) = compressed(data, c, o)
        return head.base64EncodedString() + blocks.base64EncodedString()
    }

    private static func compressed(_ data: Data, _ c: Compressor, _ o: XMLOptions) -> (Data, Data) {
        let size = o.blockSize
        let count = (data.count + size - 1) / size
        var blocks = Data(), sizes: [Int] = []
        for b in 0..<count {
            let piece = data.subdata(in: (b * size)..<min(data.count, (b + 1) * size))
            let packed = compress(piece, c)
            sizes.append(packed.count)
            blocks += packed
        }
        let last = data.count % size
        return (header([count, size, count == 0 ? 0 : last] + sizes, o), blocks)
    }

    public static func compress(_ data: Data, _ c: Compressor) -> Data {
        let capacity = data.count * 2 + 1024
        var out = [UInt8](repeating: 0, count: capacity)
        let written: Int = data.withUnsafeBytes { source in
            let src = source.bindMemory(to: UInt8.self).baseAddress!
            switch c {
            case .zlib:
                var length = uLongf(capacity)
                return compress2(&out, &length, src, uLong(data.count), 6) == Z_OK ? Int(length) : 0
            case .lz4:
                return compression_encode_buffer(&out, capacity, src, data.count, nil, COMPRESSION_LZ4_RAW)
            case .lzma:
                return compression_encode_buffer(&out, capacity, src, data.count, nil, COMPRESSION_LZMA)
            }
        }
        return Data(out.prefix(written))
    }

    // MARK: - Legacy

    /// A legacy `.vtk` file: unstructured grid (or polydata with POLYGONS), ASCII or binary, the
    /// cell layout before 5.1 or 5.1's OFFSETS and CONNECTIVITY.
    public static func legacy(_ d: Dataset, binary: Bool, polyData: Bool = false, version51: Bool = false) -> Data {
        var out = Data()
        func text(_ s: String) { out += Data(s.utf8) }
        func numbers(_ list: [Double], type: String) {
            if binary {
                let vtkType = ["float": "Float32", "double": "Float64", "int": "Int32", "vtktypeint64": "Int64"][type]!
                out += values(Array("", vtkType, 1, list), bigEndian: true)
                text("\n")
            } else {
                text(list.map { $0 == $0.rounded() ? String(Int64($0)) : String($0) }.joined(separator: " ") + "\n")
            }
        }
        text("# vtk DataFile Version \(version51 ? "5.1" : "3.0")\nwritten by the tests\n\(binary ? "BINARY" : "ASCII")\n")
        text("DATASET \(polyData ? "POLYDATA" : "UNSTRUCTURED_GRID")\n")
        if let time = d.fieldData.first { text("FIELD FieldData 1\n\(time.name) 1 1 double\n"); numbers(time.values, type: "double") }
        text("POINTS \(d.pointCount) double\n")
        numbers(d.points, type: "double")
        let keyword = polyData ? "POLYGONS" : "CELLS"
        if version51 {
            var offsets: [Double] = [0], connectivity: [Double] = []
            for cell in d.cells { connectivity += cell.points.map(Double.init); offsets.append(Double(connectivity.count)) }
            text("\(keyword) \(offsets.count) \(connectivity.count)\nOFFSETS vtktypeint64\n")
            numbers(offsets, type: "vtktypeint64")
            text("CONNECTIVITY vtktypeint64\n")
            numbers(connectivity, type: "vtktypeint64")
        } else {
            let packed = d.cells.flatMap { [Double($0.points.count)] + $0.points.map(Double.init) }
            text("\(keyword) \(d.cells.count) \(packed.count)\n")
            numbers(packed, type: "int")
        }
        if !polyData {
            text("CELL_TYPES \(d.cells.count)\n")
            numbers(d.cells.map { Double($0.type) }, type: "int")
        }
        text("POINT_DATA \(d.pointCount)\n")
        for a in d.pointData where a.type.hasPrefix("Float") {
            if a.components == 3 {
                text("VECTORS \(a.name) double\n")
                numbers(a.values, type: "double")
            } else {
                text("SCALARS \(a.name) float 1\nLOOKUP_TABLE default\n")
                numbers(a.values, type: "float")
            }
        }
        text("CELL_DATA \(d.cells.count)\n")
        let arrays = d.cellData
        text("FIELD FieldData \(arrays.count)\n")
        for a in arrays {
            text("\(a.name) \(a.components) \(a.values.count / a.components) float\n")
            numbers(a.values, type: "float")
        }
        return out
    }

    // MARK: - Folders

    public static func folder(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "vtk-\(name)-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A `.vtm` file listing blocks (name, relative path).
    public static func multiBlock(_ blocks: [(name: String, file: String)]) -> Data {
        var s = "<?xml version=\"1.0\"?>\n<VTKFile type=\"vtkMultiBlockDataSet\" version=\"1.0\">\n<vtkMultiBlockDataSet>\n"
        for (k, b) in blocks.enumerated() { s += "<DataSet index=\"\(k)\" name=\"\(b.name)\" file=\"\(b.file)\"/>\n" }
        return Data((s + "</vtkMultiBlockDataSet>\n</VTKFile>\n").utf8)
    }

    /// A `.pvd` collection (time, file).
    public static func collection(_ entries: [(time: Double, file: String)]) -> Data {
        var s = "<?xml version=\"1.0\"?>\n<VTKFile type=\"Collection\" version=\"0.1\">\n<Collection>\n"
        for e in entries { s += "<DataSet timestep=\"\(e.time)\" group=\"\" part=\"0\" file=\"\(e.file)\"/>\n" }
        return Data((s + "</Collection>\n</VTKFile>\n").utf8)
    }

    /// A `.series` file (file, time).
    public static func series(_ entries: [(file: String, time: Double)]) -> Data {
        let files = entries.map { "{ \"name\": \"\($0.file)\", \"time\": \($0.time) }" }.joined(separator: ",\n")
        return Data("{\n\"file-series-version\": \"1.0\",\n\"files\": [\n\(files)\n]\n}\n".utf8)
    }

    /// foamToVTK's newer layout: `<case>_<N>/internal.vtu` and `boundary/<patch>.vtp` per step,
    /// and `<case>_<N>.vtm` listing them when `withVTM`. Patches: xmin (side 0), xmax (1), walls (2–5).
    public static func writeFoamToVTK(in folder: URL, steps: [Int], n: Int = 2, withVTM: Bool) throws {
        let vtk = folder.appending(path: "VTK")
        for step in steps {
            let dir = vtk.appending(path: "case_\(step)/boundary")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try xml(box(n: n, step: step)).write(to: vtk.appending(path: "case_\(step)/internal.vtu"))
            var blocks = [("internal", "case_\(step)/internal.vtu")]
            for (name, sides) in [("xmin", [0]), ("xmax", [1]), ("walls", [2, 3, 4, 5])] {
                try xml(boxSides(n: n, step: step, sides: sides), polyData: true).write(to: dir.appending(path: "\(name).vtp"))
                blocks.append((name, "case_\(step)/boundary/\(name).vtp"))
            }
            if withVTM { try multiBlock(blocks).write(to: vtk.appending(path: "case_\(step).vtm")) }
        }
    }
}
