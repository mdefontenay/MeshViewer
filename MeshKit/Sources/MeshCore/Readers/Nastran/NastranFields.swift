import Darwin

/// One field of a bulk data card: bytes in the mapped file (or in `NastranScratch` for a line
/// with tabs), spaces included; empty when blank.
struct NastranField {
    var start: UnsafePointer<UInt8>
    var count: Int

    /// Without leading and trailing spaces.
    @inline(__always)
    var trimmed: UnsafeBufferPointer<UInt8> {
        var a = start, b = start + count
        while a < b, a.pointee == 0x20 || a.pointee == 0x09 { a += 1 }
        while b > a, (b - 1).pointee == 0x20 || (b - 1).pointee == 0x09 || (b - 1).pointee == 0x0D { b -= 1 }
        return UnsafeBufferPointer(start: a, count: b - a)
    }

    var isBlank: Bool { trimmed.isEmpty }
    var text: String { String(decoding: trimmed, as: UTF8.self) }

    /// A whole number; nil when blank or not one.
    @inline(__always)
    var integer: Int? { NastranNumbers.integer(trimmed) }

    /// A real number in any of Nastran's forms ("1.5", "1.", ".5", "1.5E+3", "1.5+3", "7.-3", "1.5D3");
    /// a whole number is taken too. Nil when blank or not a number.
    @inline(__always)
    var real: Double? { NastranNumbers.real(trimmed) }

    /// Has a decimal point or an exponent: a real, not a grid number.
    var looksReal: Bool { trimmed.contains { $0 == UInt8(ascii: ".") || $0 | 0x20 == UInt8(ascii: "e") } }
}

/// Locale-free number parsing for bulk data fields (DESIGN.md §5: no `strtod`).
enum NastranNumbers {
    @inline(__always)
    static func integer(_ s: UnsafeBufferPointer<UInt8>) -> Int? {
        guard !s.isEmpty else { return nil }
        var i = 0, negative = false
        if s[0] == UInt8(ascii: "-") || s[0] == UInt8(ascii: "+") {
            negative = s[0] == UInt8(ascii: "-")
            i = 1
        }
        guard i < s.count else { return nil }
        var value = 0
        while i < s.count {
            let d = s[i] &- 0x30
            guard d < 10, value < Int.max / 20 else { return nil }
            value = value * 10 + Int(d)
            i += 1
        }
        return negative ? -value : value
    }

    @inline(__always)
    static func real(_ s: UnsafeBufferPointer<UInt8>) -> Double? {
        guard !s.isEmpty else { return nil }
        var i = 0, negative = false
        if s[0] == UInt8(ascii: "-") || s[0] == UInt8(ascii: "+") {
            negative = s[0] == UInt8(ascii: "-")
            i = 1
        }
        var mantissa: UInt64 = 0, exponent = 0, digits = false
        while i < s.count, s[i] &- 0x30 < 10 {
            if mantissa < 1_000_000_000_000_000_000 / 10 { mantissa = mantissa * 10 + UInt64(s[i] &- 0x30) } else { exponent += 1 }
            digits = true
            i += 1
        }
        if i < s.count, s[i] == UInt8(ascii: ".") {
            i += 1
            while i < s.count, s[i] &- 0x30 < 10 {
                if mantissa < 1_000_000_000_000_000_000 / 10 {
                    mantissa = mantissa * 10 + UInt64(s[i] &- 0x30)
                    exponent -= 1
                }
                digits = true
                i += 1
            }
        }
        guard digits else { return nil }
        if i < s.count {
            // "E+3", "D3", or Nastran's bare signed exponent "+3", "-3".
            if s[i] | 0x20 == UInt8(ascii: "e") || s[i] | 0x20 == UInt8(ascii: "d") { i += 1 }
            var negativeExponent = false
            if i < s.count, s[i] == UInt8(ascii: "-") || s[i] == UInt8(ascii: "+") {
                negativeExponent = s[i] == UInt8(ascii: "-")
                i += 1
            }
            guard i < s.count else { return nil }
            var e = 0
            while i < s.count {
                let d = s[i] &- 0x30
                guard d < 10 else { return nil }
                if e < 100_000 { e = e * 10 + Int(d) }
                i += 1
            }
            exponent += negativeExponent ? -e : e
        }
        var value = Double(mantissa)
        if exponent != 0 { value *= pow(10, Double(exponent)) }
        return negative ? -value : value
    }
}

/// Room for lines with tabs, expanded to 8-column stops (as pyNastran and Nastran read them).
/// Blocks are kept until the scanner ends, so fields stay valid for the whole card.
final class NastranScratch {
    private var blocks: [UnsafeMutablePointer<UInt8>] = []
    private var block = 0, used = 0
    private static let size = 65_536

    deinit { for b in blocks { b.deallocate() } }

    func reset() { block = 0; used = 0 }

    func reserve(_ count: Int) -> UnsafeMutablePointer<UInt8> {
        let need = min(count, Self.size)
        if blocks.isEmpty || used + need > Self.size {
            if !blocks.isEmpty { block += 1 }
            if block == blocks.count { blocks.append(.allocate(capacity: Self.size)) }
            used = 0
        }
        defer { used += need }
        return blocks[block] + used
    }
}

/// A card's name as 8 upper-case bytes in a `UInt64` (blank-padded with zeros), so names compare
/// as integers, without a String per card.
struct NastranName: Hashable {
    let raw: UInt64

    init(_ bytes: UnsafeBufferPointer<UInt8>) {
        var r: UInt64 = 0
        for (k, c) in bytes.prefix(8).enumerated() {
            let upper = c >= 0x61 && c <= 0x7A ? c - 0x20 : c
            r |= UInt64(upper) << UInt64(8 * k)
        }
        raw = r
    }

    init(_ text: StaticString) {
        self.init(UnsafeBufferPointer(start: text.utf8Start, count: text.utf8CodeUnitCount))
    }

    var text: String {
        var bytes: [UInt8] = []
        for k in 0..<8 {
            let c = UInt8(truncatingIfNeeded: raw >> UInt64(8 * k))
            if c == 0 { break }
            bytes.append(c)
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    var first: UInt8 { UInt8(truncatingIfNeeded: raw) }
}
