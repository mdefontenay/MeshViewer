import Foundation

/// A VTK scalar type, by its XML name ("Float32") or its legacy one ("float").
enum VTKScalarType: Sendable, Equatable {
    case int8, uint8, int16, uint16, int32, uint32, int64, uint64, float32, float64

    var size: Int {
        switch self {
        case .int8, .uint8: 1
        case .int16, .uint16: 2
        case .int32, .uint32, .float32: 4
        case .int64, .uint64, .float64: 8
        }
    }

    var isFloat: Bool { self == .float32 || self == .float64 }

    init?(xml name: String) {
        switch name {
        case "Int8", "Char": self = .int8
        case "UInt8", "UChar": self = .uint8
        case "Int16": self = .int16
        case "UInt16": self = .uint16
        case "Int32": self = .int32
        case "UInt32": self = .uint32
        case "Int64", "IdType": self = .int64
        case "UInt64": self = .uint64
        case "Float32": self = .float32
        case "Float64": self = .float64
        default: return nil
        }
    }

    /// Legacy names; `vtkIdType` is written as 4 bytes in legacy binary files.
    init?(legacy name: String) {
        switch name.lowercased() {
        case "char", "signed_char": self = .int8
        case "unsigned_char": self = .uint8
        case "short": self = .int16
        case "unsigned_short": self = .uint16
        case "int", "vtkidtype", "vtktypeint32": self = .int32
        case "unsigned_int", "vtktypeuint32": self = .uint32
        case "long", "vtktypeint64": self = .int64
        case "unsigned_long", "vtktypeuint64": self = .uint64
        case "float": self = .float32
        case "double": self = .float64
        default: return nil
        }
    }
}

/// How the compressed arrays of an XML file are packed (`compressor="…"`).
enum VTKCompressor: Sendable, Equatable {
    case zlib, lz4, lzma
}

/// Where an array's values are in its file, and how they're written (DESIGN.md §5.14). Nothing is
/// read until asked: `bytes` decodes (base64, decompression) only the array asked for.
enum VTKEncoding: Sendable, Equatable {
    /// Numbers as text, separated by spaces or line ends (legacy ASCII, XML `format="ascii"`).
    case ascii(Range<Int>)
    /// The values themselves at this offset, no size header (legacy binary).
    case raw(offset: Int)
    /// XML `format="binary"`: base64 text holding the size header and the data.
    case inlineBase64(Range<Int>)
    /// XML `format="appended"`, raw: the size header (or compression header) at this file offset, then the data.
    case appendedRaw(offset: Int)
    /// XML `format="appended"`, base64: the encoded header and data from this file offset.
    case appendedBase64(offset: Int)
}

/// One data array of a VTK file, located (DESIGN.md §5.14): points, connectivity, a field.
struct VTKArray: Sendable {
    let name: String
    let type: VTKScalarType
    let components: Int
    /// Values (tuples × components) when the file says; nil: from the data (its size header, or counted).
    let valueCount: Int?
    let encoding: VTKEncoding
    let file: MappedFile
    let bigEndian: Bool
    /// The XML size headers are UInt64 (`header_type="UInt64"`), else UInt32.
    let header64: Bool
    let compressor: VTKCompressor?

    /// `name` (`file`), for messages.
    var shownName: String { "“\(file.url.lastPathComponent)”" }

    func error(_ text: String) -> MeshReadError {
        .invalidVTK(String(localized: "\(shownName): the array “\(name)” \(text)"))
    }
}

// MARK: - Bytes

/// An array's bytes in the file's byte order: in the mapped file itself (legacy binary, appended
/// raw), or decoded into memory of their own (base64, compressed).
struct VTKBytes {
    let pointer: UnsafeRawPointer
    let count: Int
    /// Keeps the memory alive (a `SharedArray`, or the mapped file).
    let owner: AnyObject
}

extension VTKArray {
    /// The decoded bytes of a binary array; for ASCII use `values`. Blocking, may use every core.
    func bytes() throws -> VTKBytes {
        let base = file.base, end = file.count
        func headerValue(_ p: UnsafeRawPointer, _ k: Int) -> Int {
            if header64 {
                let v = p.loadUnaligned(fromByteOffset: k * 8, as: UInt64.self)
                return Int(truncatingIfNeeded: bigEndian ? v.byteSwapped : v)
            }
            let v = p.loadUnaligned(fromByteOffset: k * 4, as: UInt32.self)
            return Int(bigEndian ? v.byteSwapped : v)
        }
        let h = header64 ? 8 : 4
        switch encoding {
        case .ascii:
            throw error(String(localized: "is text, not binary."))
        case .raw(let offset):
            guard let count = valueCount else { throw error(String(localized: "has no size.")) }
            let bytes = count * type.size
            guard offset >= 0, offset + bytes <= end else { throw error(String(localized: "ends after the end of the file.")) }
            file.readIntoCache(offset..<(offset + bytes))
            return VTKBytes(pointer: UnsafeRawPointer(base + offset), count: bytes, owner: file)
        case .appendedRaw(let offset):
            guard offset >= 0, offset + h <= end else { throw error(String(localized: "starts after the end of the file.")) }
            let p = UnsafeRawPointer(base + offset)
            guard let compressor else {
                let bytes = headerValue(p, 0)
                guard bytes >= 0, offset + h + bytes <= end else { throw error(String(localized: "ends after the end of the file.")) }
                file.readIntoCache((offset + h)..<(offset + h + bytes))
                return VTKBytes(pointer: p + h, count: bytes, owner: file)
            }
            let blocks = headerValue(p, 0)
            let headerBytes = (3 + blocks) * h
            guard blocks >= 0, offset + headerBytes <= end else { throw error(String(localized: "has a damaged compression header.")) }
            let sizes = (0..<blocks).map { headerValue(p, 3 + $0) }
            let total = sizes.reduce(0, +)
            guard sizes.allSatisfy({ $0 >= 0 }), offset + headerBytes + total <= end else {
                throw error(String(localized: "ends after the end of the file."))
            }
            file.readIntoCache((offset + headerBytes)..<(offset + headerBytes + total))
            return try decompress(p + headerBytes, blockSize: headerValue(p, 1), lastSize: headerValue(p, 2), sizes: sizes,
                                  compressor: compressor, owner: file)
        case .inlineBase64(let range):
            var stream = Base64Stream(base, range)
            return try decodeBase64(&stream, headerValue: headerValue)
        case .appendedBase64(let offset):
            guard offset >= 0, offset < end else { throw error(String(localized: "starts after the end of the file.")) }
            var stream = Base64Stream(base, offset..<end)
            return try decodeBase64(&stream, headerValue: headerValue)
        }
    }

    /// Base64 text: the size header, then the data (or the compression header, then the blocks).
    private func decodeBase64(_ stream: inout Base64Stream, headerValue: (UnsafeRawPointer, Int) -> Int) throws -> VTKBytes {
        let h = header64 ? 8 : 4
        var first = [UInt8](repeating: 0, count: 8)
        guard first.withUnsafeMutableBytes({ stream.read(into: $0.baseAddress!, count: h) }) == h else {
            throw error(String(localized: "has a damaged size header."))
        }
        guard let compressor else {
            let bytes = first.withUnsafeBytes { headerValue($0.baseAddress!, 0) }
            guard bytes >= 0, bytes <= stream.remainingBound else { throw error(String(localized: "ends before its data does.")) }
            let out = SharedArray<UInt8>(count: bytes)
            guard stream.read(into: out.rawPointer, count: bytes) == bytes else { throw error(String(localized: "ends before its data does.")) }
            return VTKBytes(pointer: UnsafeRawPointer(out.rawPointer), count: bytes, owner: out)
        }
        let blocks = first.withUnsafeBytes { headerValue($0.baseAddress!, 0) }
        guard blocks >= 0, blocks * h <= stream.remainingBound else { throw error(String(localized: "has a damaged compression header.")) }
        var header = [UInt8](repeating: 0, count: (3 + blocks) * h)
        header.replaceSubrange(0..<h, with: first[0..<h])
        let rest = (2 + blocks) * h
        guard header.withUnsafeMutableBytes({ stream.read(into: $0.baseAddress! + h, count: rest) }) == rest else {
            throw error(String(localized: "has a damaged compression header."))
        }
        let (blockSize, lastSize, sizes) = header.withUnsafeBytes { raw in
            (headerValue(raw.baseAddress!, 1), headerValue(raw.baseAddress!, 2), (0..<blocks).map { headerValue(raw.baseAddress!, 3 + $0) })
        }
        let total = sizes.reduce(0, +)
        guard sizes.allSatisfy({ $0 >= 0 }), total <= stream.remainingBound else { throw error(String(localized: "ends before its data does.")) }
        let packed = SharedArray<UInt8>(count: total)
        guard stream.read(into: packed.rawPointer, count: total) == total else { throw error(String(localized: "ends before its data does.")) }
        return try decompress(UnsafeRawPointer(packed.rawPointer), blockSize: blockSize, lastSize: lastSize, sizes: sizes,
                              compressor: compressor, owner: packed)
    }

    /// Compressed blocks, each into its place, in parallel.
    private func decompress(_ source: UnsafeRawPointer, blockSize: Int, lastSize: Int, sizes: [Int],
                            compressor: VTKCompressor, owner: AnyObject) throws -> VTKBytes {
        let blocks = sizes.count
        guard blocks > 0 else {
            let empty = SharedArray<UInt8>(count: 0)
            return VTKBytes(pointer: UnsafeRawPointer(empty.rawPointer), count: 0, owner: empty)
        }
        guard blockSize > 0, lastSize >= 0, lastSize <= blockSize else { throw error(String(localized: "has a damaged compression header.")) }
        let last = lastSize == 0 ? blockSize : lastSize
        let total = (blocks - 1) * blockSize + last
        let out = SharedArray<UInt8>(count: total)
        var starts = [0]
        for s in sizes { starts.append(starts.last! + s) }
        let o = SharedPointer(out.pointer), src = source
        let failed = Parallel.map(blocks) { b -> Bool in
            let expected = b == blocks - 1 ? last : blockSize
            let produced = VTKDecompression.decode(src + starts[b], count: sizes[b], into: o.base + b * blockSize,
                                                   capacity: expected, compressor: compressor)
            return produced != expected
        }
        withExtendedLifetime(owner) {}
        guard !failed.contains(true) else { throw error(String(localized: "couldn’t be decompressed: the file is damaged.")) }
        return VTKBytes(pointer: UnsafeRawPointer(out.rawPointer), count: total, owner: out)
    }
}

// MARK: - Values

/// Converts one scalar type to Double, byte-swapped when the file's order isn't the Mac's.
private protocol VTKNumber: BitwiseCopyable {
    static func value(_ p: UnsafeRawPointer, _ i: Int, swap: Bool) -> Double
}

extension Int8: VTKNumber { static func value(_ p: UnsafeRawPointer, _ i: Int, swap: Bool) -> Double { Double(p.load(fromByteOffset: i, as: Int8.self)) } }
extension UInt8: VTKNumber { static func value(_ p: UnsafeRawPointer, _ i: Int, swap: Bool) -> Double { Double(p.load(fromByteOffset: i, as: UInt8.self)) } }
extension Int16: VTKNumber {
    static func value(_ p: UnsafeRawPointer, _ i: Int, swap: Bool) -> Double {
        let v = p.loadUnaligned(fromByteOffset: i * 2, as: Int16.self); return Double(swap ? v.byteSwapped : v)
    }
}
extension UInt16: VTKNumber {
    static func value(_ p: UnsafeRawPointer, _ i: Int, swap: Bool) -> Double {
        let v = p.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self); return Double(swap ? v.byteSwapped : v)
    }
}
extension Int32: VTKNumber {
    static func value(_ p: UnsafeRawPointer, _ i: Int, swap: Bool) -> Double {
        let v = p.loadUnaligned(fromByteOffset: i * 4, as: Int32.self); return Double(swap ? v.byteSwapped : v)
    }
}
extension UInt32: VTKNumber {
    static func value(_ p: UnsafeRawPointer, _ i: Int, swap: Bool) -> Double {
        let v = p.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self); return Double(swap ? v.byteSwapped : v)
    }
}
extension Int64: VTKNumber {
    static func value(_ p: UnsafeRawPointer, _ i: Int, swap: Bool) -> Double {
        let v = p.loadUnaligned(fromByteOffset: i * 8, as: Int64.self); return Double(swap ? v.byteSwapped : v)
    }
}
extension UInt64: VTKNumber {
    static func value(_ p: UnsafeRawPointer, _ i: Int, swap: Bool) -> Double {
        let v = p.loadUnaligned(fromByteOffset: i * 8, as: UInt64.self); return Double(swap ? v.byteSwapped : v)
    }
}
extension Float: VTKNumber {
    static func value(_ p: UnsafeRawPointer, _ i: Int, swap: Bool) -> Double {
        let v = p.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
        return Double(Float(bitPattern: swap ? v.byteSwapped : v))
    }
}
extension Double: VTKNumber {
    static func value(_ p: UnsafeRawPointer, _ i: Int, swap: Bool) -> Double {
        let v = p.loadUnaligned(fromByteOffset: i * 8, as: UInt64.self)
        return Double(bitPattern: swap ? v.byteSwapped : v)
    }
}

extension VTKArray {
    /// Every value as `D`, through `convert` (a Double: exact for Float32, Float64 and integers
    /// below 2⁵³), straight into page-aligned memory, in parallel. `expected`: the values the
    /// array must have (nil: what it has).
    func values<D: BitwiseCopyable>(expected: Int? = nil, _ convert: @escaping @Sendable (Double) -> D) throws -> SharedArray<D> {
        if case .ascii(let range) = encoding { return try asciiValues(range, expected: expected ?? valueCount, convert) }
        let bytes = try self.bytes()
        guard bytes.count % type.size == 0 else { throw error(String(localized: "has a size that isn’t a whole number of values.")) }
        let count = bytes.count / type.size
        if let expected = expected ?? valueCount, count != expected {
            throw error(String(localized: "has \(count) values where \(expected) were expected."))
        }
        let out = SharedArray<D>(count: count)
        let o = SharedPointer(out.pointer), p = bytes.pointer, swap = bigEndian != (UInt16(1).bigEndian == 1)
        func run<S: VTKNumber>(_: S.Type) {
            let ranges = Parallel.ranges(count, minimum: 65_536)
            Parallel.forEach(ranges.count) { r in
                for i in ranges[r] { o[i] = convert(S.value(p, i, swap: swap)) }
            }
        }
        switch type {
        case .int8: run(Int8.self)
        case .uint8: run(UInt8.self)
        case .int16: run(Int16.self)
        case .uint16: run(UInt16.self)
        case .int32: run(Int32.self)
        case .uint32: run(UInt32.self)
        case .int64: run(Int64.self)
        case .uint64: run(UInt64.self)
        case .float32: run(Float.self)
        case .float64: run(Double.self)
        }
        withExtendedLifetime(bytes.owner) {}
        return out
    }

    /// Values as Float (fields).
    func floats(expected: Int? = nil) throws -> SharedArray<Float> { try values(expected: expected) { Float($0) } }
    /// Values as Double (points).
    func doubles(expected: Int? = nil) throws -> SharedArray<Double> { try values(expected: expected) { $0 } }

    /// Node numbers, offsets, counts: whole numbers from 0 to `UInt32.max − 1`; others are an error.
    func indices(expected: Int? = nil) throws -> SharedArray<UInt32> {
        let out = try values(expected: expected) { v -> UInt32 in
            v >= 0 && v < Double(UInt32.max) && v == v.rounded() ? UInt32(v) : UInt32.max
        }
        let p = SharedPointer(out.pointer)
        let ranges = Parallel.ranges(out.count, minimum: 65_536)
        let bad = Parallel.map(ranges.count) { r in ranges[r].contains { p[$0] == UInt32.max } }
        guard !bad.contains(true) else { throw error(String(localized: "has a negative or too large number.")) }
        return out
    }

    /// Whole numbers that may be −1 (`faceoffsets`).
    func signedIndices(expected: Int? = nil) throws -> SharedArray<Int64> {
        try values(expected: expected) { Int64(exactly: $0.rounded()) ?? -1 }
    }

    /// Text values: counted per piece (cut at line ends), then parsed into their place, in parallel.
    private func asciiValues<D: BitwiseCopyable>(_ range: Range<Int>, expected: Int?,
                                                 _ convert: @escaping @Sendable (Double) -> D) throws -> SharedArray<D> {
        let base = file.base
        let pieces = TextChunks.split(base, range, minimum: 64 * 1024)
        let counts = Parallel.map(pieces.count) { VTKText.count(base, pieces[$0]) }
        let total = counts.reduce(0, +)
        if let expected, total < expected {
            throw error(String(localized: "has \(total) values where \(expected) were expected."))
        }
        let count = expected ?? total
        let out = SharedArray<D>(count: count)
        var starts = [0]
        for c in counts { starts.append(starts.last! + c) }
        let o = SharedPointer(out.pointer)
        let problems = Parallel.map(pieces.count) { k -> Int? in
            var cursor = TextCursor(base, pieces[k])
            var i = starts[k]
            while i < min(starts[k + 1], count) {
                cursor.skipWhitespace()
                guard let v = VTKText.number(&cursor) else { return cursor.p - base }
                o[i] = convert(v)
                i += 1
            }
            return nil
        }
        if let offset = problems.compactMap({ $0 }).first {
            throw MeshReadError.syntax(line: TextChunks.lineNumber(base, offset: offset),
                                       message: String(localized: "The array “\(name)” has something that isn’t a number."))
        }
        return out
    }
}

/// Numbers in VTK text: counted without parsing, and parsed with the shared parser (plus nan, inf).
enum VTKText {
    /// Words (runs of non-space characters) in a range.
    static func count(_ base: UnsafePointer<UInt8>, _ range: Range<Int>) -> Int {
        var n = 0, inWord = false
        var p = base + range.lowerBound
        let end = base + range.upperBound
        while p < end {
            let space = p.pointee <= 0x20
            if !space && !inWord { n += 1 }
            inWord = !space
            p += 1
        }
        return n
    }

    @inline(__always)
    static func number(_ cursor: inout TextCursor) -> Double? {
        if let v = cursor.double() { return v }
        let word = cursor.word()
        switch word.text.lowercased() {
        case "nan", "-nan", "+nan": return .nan
        case "inf", "+inf", "infinity": return .infinity
        case "-inf", "-infinity": return -.infinity
        default: return nil
        }
    }
}
