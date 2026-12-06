import Darwin

/// ASCII DXF as a sequence of group code / value pairs, each on its own line, read from the
/// mapped bytes (DESIGN.md §5.7): no String per line; values are parsed when asked for.
struct DXFPairs {
    let base: UnsafePointer<UInt8>
    private var p: UnsafePointer<UInt8>
    private let end: UnsafePointer<UInt8>
    /// The current pair. `code` is -1 once the text ends.
    private(set) var code = -1
    private(set) var value = UnsafeBufferPointer<UInt8>(start: nil, count: 0)
    /// Where the current pair's code line starts, for error messages.
    private(set) var offset = 0
    /// Units named in plain words in the file's text so far ("inches").
    private(set) var unitWords: Set<LengthUnit> = []

    init(_ base: UnsafePointer<UInt8>, count: Int) {
        self.base = base
        p = base
        end = base + count
        // A UTF-8 byte order mark.
        if count >= 3, base[0] == 0xEF, base[1] == 0xBB, base[2] == 0xBF { p += 3 }
    }

    var isAtEnd: Bool { code < 0 }

    /// Moves to the next pair; false at the end of the text.
    @discardableResult
    mutating func next() throws -> Bool {
        while p < end {
            offset = p - base
            let codeLine = line()
            if codeLine.isEmpty { continue } // blank lines after EOF
            var cursor = TextCursor(codeLine.baseAddress!, 0..<codeLine.count)
            let number = cursor.integer()
            cursor.skipSpaces()
            guard let number, cursor.isAtEnd else {
                throw error(String(localized: "a group code should be a number, but the line says “\(String(decoding: codeLine.prefix(40), as: UTF8.self))”."))
            }
            guard p < end else { throw error(String(localized: "group code \(number) has no value.")) }
            code = number
            value = line()
            if (number == 1 || number == 3), value.count >= 4 { DXFUnitWords.scan(value, into: &unitWords) }
            return true
        }
        code = -1
        value = UnsafeBufferPointer(start: nil, count: 0)
        return false
    }

    /// The line at `p` without its line end and surrounding spaces; moves past it.
    @inline(__always)
    private mutating func line() -> UnsafeBufferPointer<UInt8> {
        var stop = end
        if let newline = memchr(p, 0x0A, end - p) {
            stop = UnsafePointer(newline.assumingMemoryBound(to: UInt8.self))
        }
        var start = p
        p = stop < end ? stop + 1 : end
        while stop > start, (stop - 1).pointee == 0x0D || (stop - 1).pointee == 0x20 || (stop - 1).pointee == 0x09 { stop -= 1 }
        while start < stop, start.pointee == 0x20 || start.pointee == 0x09 { start += 1 }
        return UnsafeBufferPointer(start: start, count: stop - start)
    }

    // MARK: - Values

    var double: Double {
        get throws {
            guard value.count > 0 else { throw error(String(localized: "group code \(code) has an empty value.")) }
            var cursor = TextCursor(value.baseAddress!, 0..<value.count)
            guard let number = cursor.double() else {
                throw error(String(localized: "group code \(code) should be a number, but it’s “\(String(decoding: value.prefix(40), as: UTF8.self))”."))
            }
            return number
        }
    }

    var integer: Int {
        get throws {
            guard value.count > 0 else { throw error(String(localized: "group code \(code) has an empty value.")) }
            var cursor = TextCursor(value.baseAddress!, 0..<value.count)
            guard let number = cursor.integer() else {
                throw error(String(localized: "group code \(code) should be a whole number, but it’s “\(String(decoding: value.prefix(40), as: UTF8.self))”."))
            }
            return number
        }
    }

    /// True if the current pair is (code, keyword); keywords are compared without case.
    @inline(__always)
    func `is`(_ code: Int, _ keyword: StaticString) -> Bool {
        guard self.code == code, value.count == keyword.utf8CodeUnitCount else { return false }
        let k = keyword.utf8Start
        for i in 0..<value.count where value[i] | 0x20 != k[i] | 0x20 { return false }
        return true
    }

    var text: String { String(decoding: value, as: UTF8.self) }

    /// Skips pairs up to the next code 0 (the next entity, table entry or section end).
    mutating func skipToNextObject() throws {
        while try next(), code != 0 {}
    }

    func error(_ detail: String) -> MeshReadError {
        .invalidDXF(String(localized: "\(detail) (line \(TextChunks.lineNumber(base, offset: offset))).",
                           comment: "A DXF file problem, then its line number"))
    }
}

/// Names (layers, blocks, entity types) numbered in order of first appearance, looked up from
/// the file's bytes without making a String; DXF names don't depend on case.
struct DXFNames {
    private(set) var names: [String] = []
    private var keys: [[UInt8]] = []
    private var byHash: [UInt64: [Int]] = [:]
    private var last = -1

    var count: Int { names.count }

    mutating func id(_ bytes: UnsafeBufferPointer<UInt8>) -> Int {
        if last >= 0, Self.same(keys[last], bytes) { return last } // entities often share a layer
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in bytes { h = (h ^ UInt64(Self.fold(byte))) &* 0x100_0000_01B3 }
        if let candidates = byHash[h], let found = candidates.first(where: { Self.same(keys[$0], bytes) }) {
            last = found
            return found
        }
        let id = names.count
        names.append(String(decoding: bytes, as: UTF8.self))
        keys.append(bytes.map(Self.fold))
        byHash[h, default: []].append(id)
        last = id
        return id
    }

    @inline(__always)
    private static func fold(_ byte: UInt8) -> UInt8 {
        byte >= 0x61 && byte <= 0x7A ? byte - 0x20 : byte
    }

    @inline(__always)
    private static func same(_ key: [UInt8], _ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        guard key.count == bytes.count else { return false }
        for i in 0..<key.count where key[i] != fold(bytes[i]) { return false }
        return true
    }
}
