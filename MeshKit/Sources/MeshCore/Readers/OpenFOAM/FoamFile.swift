import Foundation
import zlib

/// One OpenFOAM file (DESIGN.md §5.10): mapped, or unzipped into memory when it's `.gz`, with its
/// `FoamFile { … }` header read. The body is left to `FoamScanner` and `FoamList`.
final class FoamFile: @unchecked Sendable {
    let url: URL
    /// The name shown in messages: "constant/polyMesh/faces", "0.6/U".
    let displayName: String
    /// Keeps the bytes alive: a `MappedFile` or a `SharedArray<UInt8>`.
    private let storage: AnyObject
    let base: UnsafePointer<UInt8>
    let count: Int
    let header: [String: String]
    /// Just after the header's closing brace.
    let bodyStart: Int
    let isBinary: Bool
    /// Bytes per label (4 or 8) and per scalar (8 or 4) in binary lists.
    let labelBytes: Int
    let scalarBytes: Int

    var className: String { header["class"] ?? "" }

    /// `url`, else `url.gz`; nil if neither exists. `headerOnly`: a `.gz` file is unzipped only
    /// far enough for its header (listing a time step's fields). `readAhead` off: only the pages
    /// touched are read from the disk (a probe's few values).
    static func open(_ url: URL, displayName: String, headerOnly: Bool = false, readAhead: Bool = true) throws -> FoamFile? {
        let manager = FileManager.default
        if manager.fileExists(atPath: url.path) {
            return try FoamFile(url: url, displayName: displayName, zipped: false, headerOnly: headerOnly, readAhead: readAhead)
        }
        let zipped = url.appendingPathExtension("gz")
        if manager.fileExists(atPath: zipped.path) {
            return try FoamFile(url: zipped, displayName: displayName, zipped: true, headerOnly: headerOnly, readAhead: readAhead)
        }
        return nil
    }

    private init(url: URL, displayName: String, zipped: Bool, headerOnly: Bool, readAhead: Bool) throws {
        self.url = url
        self.displayName = displayName
        let mapped = try MappedFile(url: url, readAhead: readAhead || zipped)
        if zipped {
            let (bytes, length) = try Self.gunzip(mapped, limit: headerOnly ? 65_536 : nil, name: displayName)
            storage = bytes
            base = UnsafePointer(bytes.pointer)
            count = length
        } else {
            storage = mapped
            base = mapped.base
            count = mapped.count
        }
        var scanner = FoamScanner(base, 0..<count)
        (header, bodyStart) = try scanner.header(displayName)
        isBinary = header["format"]?.lowercased() == "binary"
        let arch = header["arch"] ?? ""
        if arch.contains("MSB") {
            throw MeshReadError.invalidOpenFOAM(String(localized: "“\(displayName)” was written on a big-endian computer, which Mesh Viewer can’t read."))
        }
        labelBytes = arch.contains("label=64") ? 8 : 4
        scalarBytes = arch.contains("scalar=32") ? 4 : 8
    }

    /// A scanner over the body.
    func scanner() -> FoamScanner { FoamScanner(base, bodyStart..<count) }

    func error(_ detail: String) -> MeshReadError {
        .invalidOpenFOAM(String(localized: "“\(displayName)” \(detail)"))
    }

    /// Inflates a gzip file (zlib, one stream after another for multi-member files) into page-aligned
    /// memory sized from the size the gzip trailer gives, grown if it's short (files over 4 GB).
    private static func gunzip(_ file: MappedFile, limit: Int?, name: String) throws -> (SharedArray<UInt8>, Int) {
        let n = file.count
        guard n >= 18 else { throw MeshReadError.invalidOpenFOAM(String(localized: "“\(name)” is an incomplete .gz file.")) }
        let tail = file.base + n - 4
        var size = Int(UInt32(tail[0]) | UInt32(tail[1]) << 8 | UInt32(tail[2]) << 16 | UInt32(tail[3]) << 24)
        if size < n { size = n * 8 }
        if let limit { size = min(size, limit) }
        var out = SharedArray<UInt8>(count: max(size, 1))
        var stream = z_stream()
        guard inflateInit2_(&stream, 15 + 32, zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw MeshReadError.invalidOpenFOAM(String(localized: "“\(name)” can’t be unzipped."))
        }
        defer { inflateEnd(&stream) }
        var consumed = 0, produced = 0
        while true {
            if produced == out.count {
                if limit != nil { break }
                let bigger = SharedArray<UInt8>(count: out.count * 2)
                bigger.pointer.update(from: out.pointer, count: produced)
                out = bigger
            }
            let input = min(n - consumed, Int(UInt32.max)), room = min(out.count - produced, Int(UInt32.max))
            stream.next_in = UnsafeMutablePointer(mutating: file.base + consumed)
            stream.avail_in = UInt32(input)
            stream.next_out = out.pointer + produced
            stream.avail_out = UInt32(room)
            let status = inflate(&stream, Z_NO_FLUSH)
            consumed += input - Int(stream.avail_in)
            produced += room - Int(stream.avail_out)
            if status == Z_STREAM_END {
                // Another gzip member may follow.
                guard consumed < n, file.base[consumed] == 0x1F else { break }
                inflateReset(&stream)
                continue
            }
            guard status == Z_OK || (status == Z_BUF_ERROR && stream.avail_out == 0) else {
                if limit != nil, produced > 0 { break } // a header read stops early anyway
                throw MeshReadError.invalidOpenFOAM(String(localized: "“\(name)” can’t be unzipped: it’s damaged or incomplete."))
            }
        }
        return (out, produced)
    }
}

/// Tokens of an OpenFOAM dictionary, with `//` and `/* */` comments skipped. Words and strings are
/// only made for keys and small values; big lists are jumped over (`FoamList`).
struct FoamScanner {
    let base: UnsafePointer<UInt8>
    var at: Int
    let end: Int

    enum Token: Equatable {
        case word(String)
        case string(String)
        case symbol(UInt8)
    }

    init(_ base: UnsafePointer<UInt8>, _ range: Range<Int>) {
        self.base = base
        at = range.lowerBound
        end = range.upperBound
    }

    static func isSymbol(_ b: UInt8) -> Bool {
        b == UInt8(ascii: ";") || b == UInt8(ascii: "{") || b == UInt8(ascii: "}") || b == UInt8(ascii: "(")
            || b == UInt8(ascii: ")") || b == UInt8(ascii: "[") || b == UInt8(ascii: "]")
    }

    mutating func skipSpace() {
        while at < end {
            let b = base[at]
            if b <= 0x20 { at += 1; continue }
            if b == UInt8(ascii: "/"), at + 1 < end {
                if base[at + 1] == UInt8(ascii: "/") {
                    if let newline = memchr(base + at, 0x0A, end - at) {
                        at = UnsafePointer(newline.assumingMemoryBound(to: UInt8.self)) - base + 1
                    } else {
                        at = end
                    }
                    continue
                }
                if base[at + 1] == UInt8(ascii: "*") {
                    var k = at + 2
                    while k + 1 < end, !(base[k] == UInt8(ascii: "*") && base[k + 1] == UInt8(ascii: "/")) { k += 1 }
                    at = min(k + 2, end)
                    continue
                }
            }
            break
        }
    }

    /// The next byte after spaces and comments, without moving past it.
    mutating func peek() -> UInt8? {
        skipSpace()
        return at < end ? base[at] : nil
    }

    mutating func next() -> Token? {
        skipSpace()
        guard at < end else { return nil }
        let b = base[at]
        if Self.isSymbol(b) {
            at += 1
            return .symbol(b)
        }
        if b == UInt8(ascii: "\"") {
            let start = at + 1
            var k = start
            while k < end, base[k] != UInt8(ascii: "\"") { k += base[k] == UInt8(ascii: "\\") ? 2 : 1 }
            at = min(k + 1, end)
            return .string(String(decoding: UnsafeBufferPointer(start: base + start, count: min(k, end) - start), as: UTF8.self))
        }
        let start = at
        while at < end {
            let c = base[at]
            if c <= 0x20 || Self.isSymbol(c) || c == UInt8(ascii: "\"") { break }
            at += 1
        }
        return .word(String(decoding: UnsafeBufferPointer(start: base + start, count: at - start), as: UTF8.self))
    }

    /// The `FoamFile { key value; … }` header, and where the body starts.
    mutating func header(_ name: String) throws -> ([String: String], Int) {
        while let token = next() {
            if token == .word("FoamFile") { break }
            if case .word(let w) = token, w.hasPrefix("#") { skipLine(); continue }
            throw MeshReadError.invalidOpenFOAM(String(localized: "“\(name)” isn’t an OpenFOAM file: it doesn’t start with a FoamFile header."))
        }
        guard next() == .symbol(UInt8(ascii: "{")) else {
            throw MeshReadError.invalidOpenFOAM(String(localized: "“\(name)” isn’t an OpenFOAM file: it doesn’t start with a FoamFile header."))
        }
        var header: [String: String] = [:]
        while let token = next() {
            if token == .symbol(UInt8(ascii: "}")) { return (header, at) }
            guard case .word(let key) = token else { continue }
            var parts: [String] = []
            while let value = next(), value != .symbol(UInt8(ascii: ";")) {
                switch value {
                case .word(let w), .string(let w): parts.append(w)
                case .symbol: break
                }
            }
            header[key] = parts.joined(separator: " ")
        }
        throw MeshReadError.invalidOpenFOAM(String(localized: "“\(name)” ends inside its header."))
    }

    mutating func skipLine() {
        if let newline = memchr(base + at, 0x0A, max(end - at, 0)) {
            at = UnsafePointer(newline.assumingMemoryBound(to: UInt8.self)) - base + 1
        } else {
            at = end
        }
    }

    /// Skips to the matching close of `(`, `{` or `[` already read.
    mutating func skipGroup(closing: UInt8) {
        var depth = 1
        while depth > 0, let token = next() {
            guard case .symbol(let s) = token else { continue }
            if s == UInt8(ascii: "(") || s == UInt8(ascii: "{") || s == UInt8(ascii: "[") { depth += 1 }
            if s == UInt8(ascii: ")") || s == UInt8(ascii: "}") || s == UInt8(ascii: "]") { depth -= 1 }
        }
        _ = closing
    }

    /// Skips an entry's value up to its `;` (or a dictionary's `}`), jumping over lists by their
    /// counts. `file` gives the binary sizes.
    mutating func skipValue(_ file: FoamFile) throws {
        var listType: String?
        while let token = next() {
            switch token {
            case .symbol(let s) where s == UInt8(ascii: ";"):
                return
            case .symbol(let s) where s == UInt8(ascii: "{"):
                skipGroup(closing: UInt8(ascii: "}"))
                return // a sub-dictionary ends the entry
            case .symbol(let s) where s == UInt8(ascii: "(") || s == UInt8(ascii: "["):
                skipGroup(closing: s == UInt8(ascii: "(") ? UInt8(ascii: ")") : UInt8(ascii: "]"))
            case .word(let w) where w.hasPrefix("List<"):
                listType = w
            case .word(let w) where Int(w) != nil && (peek() == UInt8(ascii: "(") || peek() == UInt8(ascii: "{")):
                _ = try FoamList.read(&self, count: Int(w)!, type: listType, file: file)
                listType = nil
            case .word(let w) where w.hasPrefix("#"):
                skipLine()
                return
            default:
                break
            }
        }
    }
}
