import Darwin

/// A cursor over ASCII text in a mapped file, with a fast, locale-free number parser
/// (DESIGN.md §5: not `strtod`, not `Scanner`).
struct TextCursor {
    var p: UnsafePointer<UInt8>
    let end: UnsafePointer<UInt8>

    init(_ base: UnsafePointer<UInt8>, _ range: Range<Int>) {
        p = base + range.lowerBound
        end = base + range.upperBound
    }

    var isAtEnd: Bool { p >= end }

    /// True at the end of a line (or of the text). Doesn't move.
    var isAtLineEnd: Bool { p >= end || p.pointee == UInt8(ascii: "\n") || p.pointee == UInt8(ascii: "\r") }

    @inline(__always)
    mutating func skipSpaces() {
        while p < end, p.pointee == 0x20 || p.pointee == 0x09 { p += 1 }
    }

    /// Moves to the start of the next line.
    @inline(__always)
    mutating func skipLine() {
        if let newline = memchr(p, 0x0A, end - p) {
            p = UnsafePointer(newline.assumingMemoryBound(to: UInt8.self)) + 1
        } else {
            p = end
        }
    }

    /// The next run of non-space characters (empty at the end of a line).
    @inline(__always)
    mutating func word() -> UnsafeBufferPointer<UInt8> {
        skipSpaces()
        let start = p
        while p < end, p.pointee > 0x20 { p += 1 }
        return UnsafeBufferPointer(start: start, count: p - start)
    }

    /// The rest of the line without leading and trailing spaces; moves to the next line.
    mutating func restOfLine() -> String {
        skipSpaces()
        let start = p
        while !isAtLineEnd { p += 1 }
        var stop = p
        while stop > start, (stop - 1).pointee == 0x20 || (stop - 1).pointee == 0x09 { stop -= 1 }
        let text = String(decoding: UnsafeBufferPointer(start: start, count: stop - start), as: UTF8.self)
        skipLine()
        return text
    }

    /// Parses a decimal number like `-1.5e-3`. Returns nil (without moving) if there's none.
    @inline(__always)
    mutating func double() -> Double? {
        skipSpaces()
        var q = p
        var negative = false
        if q < end, q.pointee == UInt8(ascii: "-") || q.pointee == UInt8(ascii: "+") {
            negative = q.pointee == UInt8(ascii: "-")
            q += 1
        }
        var mantissa: UInt64 = 0
        var exponent = 0
        var digits = false
        while q < end {
            let d = q.pointee &- 0x30
            guard d < 10 else { break }
            if mantissa < 1_000_000_000_000_000_000 / 10 {
                mantissa = mantissa * 10 + UInt64(d)
            } else {
                exponent += 1
            }
            digits = true
            q += 1
        }
        if q < end, q.pointee == UInt8(ascii: ".") {
            q += 1
            while q < end {
                let d = q.pointee &- 0x30
                guard d < 10 else { break }
                if mantissa < 1_000_000_000_000_000_000 / 10 {
                    mantissa = mantissa * 10 + UInt64(d)
                    exponent -= 1
                }
                digits = true
                q += 1
            }
        }
        guard digits else { return nil }
        // "e" or Fortran's "d" (Tecplot files written with D exponents).
        if q < end, q.pointee | 0x20 == UInt8(ascii: "e") || q.pointee | 0x20 == UInt8(ascii: "d") {
            var r = q + 1
            var negativeExponent = false
            if r < end, r.pointee == UInt8(ascii: "-") || r.pointee == UInt8(ascii: "+") {
                negativeExponent = r.pointee == UInt8(ascii: "-")
                r += 1
            }
            var e = 0
            var exponentDigits = false
            while r < end {
                let d = r.pointee &- 0x30
                guard d < 10 else { break }
                if e < 100_000 { e = e * 10 + Int(d) }
                exponentDigits = true
                r += 1
            }
            if exponentDigits {
                exponent += negativeExponent ? -e : e
                q = r
            }
        }
        // Numbers end at a space, a line end, a slash (OBJ face indices), a comma (Tecplot) or a
        // closing parenthesis (OpenFOAM vectors).
        if q < end, q.pointee > 0x20, q.pointee != UInt8(ascii: "/"), q.pointee != UInt8(ascii: ","),
           q.pointee != UInt8(ascii: ")") { return nil }
        p = q
        let value = Self.scale(mantissa, exponent)
        return negative ? -value : value
    }

    /// Parses a whole number like `-12`. Returns nil (without moving) if there's none.
    @inline(__always)
    mutating func integer() -> Int? {
        skipSpaces()
        var q = p
        var negative = false
        if q < end, q.pointee == UInt8(ascii: "-") || q.pointee == UInt8(ascii: "+") {
            negative = q.pointee == UInt8(ascii: "-")
            q += 1
        }
        var value = 0
        var digits = false
        while q < end {
            let d = q.pointee &- 0x30
            guard d < 10 else { break }
            if value < Int.max / 10 - 10 { value = value * 10 + Int(d) }
            digits = true
            q += 1
        }
        guard digits else { return nil }
        p = q
        return negative ? -value : value
    }

    /// Parses a hexadecimal whole number like `1a2f` (Fluent). Returns nil (without moving) if there's none.
    @inline(__always)
    mutating func hexInteger() -> Int? {
        skipSpaces()
        var q = p
        var value = 0
        while q < end {
            let c = q.pointee
            let d: Int
            if c &- 0x30 < 10 { d = Int(c &- 0x30) }
            else if (c | 0x20) &- 0x61 < 6 { d = Int((c | 0x20) &- 0x61) + 10 }
            else { break }
            if value < Int.max >> 5 { value = value << 4 | d }
            q += 1
        }
        guard q > p else { return nil }
        p = q
        return value
    }

    /// Skips spaces, tabs and line ends.
    @inline(__always)
    mutating func skipWhitespace() {
        while p < end, p.pointee <= 0x20 { p += 1 }
    }

    private static let powers: [Double] = (0...22).map { pow(10, Double($0)) }

    @inline(__always)
    private static func scale(_ mantissa: UInt64, _ exponent: Int) -> Double {
        let m = Double(mantissa)
        if exponent == 0 { return m }
        // Exact when the mantissa fits in 53 bits and the power of ten is exact.
        if mantissa < (1 << 53) && exponent.magnitude <= 22 {
            return exponent > 0 ? m * powers[exponent] : m / powers[-exponent]
        }
        return m * pow(10, Double(exponent))
    }
}

extension UnsafeBufferPointer<UInt8> {
    /// Compares with an ASCII keyword.
    @inline(__always)
    func equals(_ keyword: StaticString) -> Bool {
        guard count == keyword.utf8CodeUnitCount else { return false }
        return memcmp(baseAddress!, keyword.utf8Start, count) == 0
    }

    var text: String { String(decoding: self, as: UTF8.self) }
}

enum TextChunks {
    /// Splits `range` of the text into about `Parallel.width * 4` pieces that end at line ends.
    static func split(_ base: UnsafePointer<UInt8>, _ range: Range<Int>, minimum: Int = 256 * 1024) -> [Range<Int>] {
        let count = range.count
        guard count > 0 else { return [] }
        let pieces = max(1, min(Parallel.width * 4, count / minimum))
        var result: [Range<Int>] = []
        var start = range.lowerBound
        for i in 1...pieces {
            var stop = i == pieces ? range.upperBound : range.lowerBound + count * i / pieces
            if stop < range.upperBound, stop > start {
                if let newline = memchr(base + stop, 0x0A, range.upperBound - stop) {
                    stop = UnsafePointer(newline.assumingMemoryBound(to: UInt8.self)) - base + 1
                } else {
                    stop = range.upperBound
                }
            }
            if stop > start {
                result.append(start..<stop)
                start = stop
            }
        }
        return result
    }

    /// 1-based line number of a byte offset (only used to report errors).
    static func lineNumber(_ base: UnsafePointer<UInt8>, offset: Int) -> Int {
        var line = 1
        var p = base
        let end = base + offset
        while p < end, let newline = memchr(p, 0x0A, end - p) {
            line += 1
            p = UnsafePointer(newline.assumingMemoryBound(to: UInt8.self)) + 1
        }
        return line
    }
}

/// The first problem found in a chunk of text: where, and what.
struct TextError {
    let offset: Int
    let message: String

    func error(in base: UnsafePointer<UInt8>) -> MeshReadError {
        .syntax(line: TextChunks.lineNumber(base, offset: offset), message: message)
    }
}
