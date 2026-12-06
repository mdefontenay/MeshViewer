import Foundation

/// Rules on part names for the parts list (DESIGN.md §8.2): the base name that folds copies into
/// one group, McMaster-Carr numbers, and the folded form used to search and sort by name.
public enum PartNames {
    /// The name without its copy number: "Screw" for "Screw_12", "Screw-3", "Screw 4", "Screw.5",
    /// "Screw:6", "Screw<7>", "Screw (8)" or "Screw[9]". A name without a number is its own base.
    public static func baseName(_ name: String) -> String {
        var bytes = Array(name.utf8)
        while let last = bytes.last, last == 0x20 { bytes.removeLast() }
        var end = bytes.count
        // "<7>", "(8)", "[9]"
        if let close = bytes.last, close == UInt8(ascii: ">") || close == UInt8(ascii: ")") || close == UInt8(ascii: "]") {
            let open: UInt8 = close == UInt8(ascii: ">") ? UInt8(ascii: "<") : close == UInt8(ascii: ")") ? UInt8(ascii: "(") : UInt8(ascii: "[")
            var i = end - 1
            while i > 0, isDigit(bytes[i - 1]) { i -= 1 }
            if i < end - 1, i > 0, bytes[i - 1] == open {
                end = i - 1
            } else {
                return name
            }
        } else {
            var i = end
            while i > 0, isDigit(bytes[i - 1]) { i -= 1 }
            guard i < end, i > 0, separators.contains(bytes[i - 1]) else { return name }
            end = i - 1
        }
        while end > 0, bytes[end - 1] == 0x20 { end -= 1 }
        guard end > 0 else { return name }
        return String(decoding: bytes[..<end], as: UTF8.self)
    }

    private static let separators: Set<UInt8> = Set(" _-.:#".utf8)

    // MARK: - McMaster-Carr

    /// Whether the name holds a McMaster-Carr part number, anywhere in it: 3 to 5 digits, one
    /// capital letter, 1 to 4 digits, not inside a longer word or number ("91251A540",
    /// "Screw_5236K11_2"). Not sizes ("100x200", "100X200": no X) and not aluminum alloys with
    /// their temper ("6061T6", "7075T651", "5052H32").
    public static func hasMcMasterNumber(_ name: String) -> Bool {
        var name = name
        return name.withUTF8 { mcMasterRange($0) != nil }
    }

    /// The McMaster-Carr part number in the name ("91251A540" in "Screw_91251A540_2"), if any.
    public static func mcMasterNumber(in name: String) -> String? {
        var name = name
        return name.withUTF8 { bytes in
            mcMasterRange(bytes).map { String(decoding: bytes[$0], as: UTF8.self) }
        }
    }

    /// Where the first part number lies in the name's bytes.
    private static func mcMasterRange(_ b: UnsafeBufferPointer<UInt8>) -> Range<Int>? {
        var i = 0
        while i < b.count {
            guard isDigit(b[i]), i == 0 || !isAlphanumeric(b[i - 1]) else { i += 1; continue }
            var j = i
            while j < b.count, isDigit(b[j]) { j += 1 }
            let prefix = j - i
            if (3...5).contains(prefix), j < b.count, isUpper(b[j]), b[j] != UInt8(ascii: "X") {
                let letter = b[j]
                var k = j + 1
                while k < b.count, isDigit(b[k]) { k += 1 }
                let suffix = k - j - 1
                if (1...4).contains(suffix), k == b.count || !isAlphanumeric(b[k]),
                   !isAlloy(b, digits: i..<j, temper: letter) {
                    return i..<k
                }
            }
            i = j
        }
        return nil
    }

    /// Wrought aluminum alloys, which are written with their temper ("6061T6", "5052H32").
    private static let alloys: Set<Int> = [
        1050, 1060, 1100, 1350, 2011, 2014, 2017, 2024, 2219, 2618, 3003, 3004, 3105, 5005, 5052,
        5083, 5086, 5154, 5251, 5454, 5456, 5754, 6005, 6013, 6060, 6061, 6063, 6066, 6070, 6082,
        6101, 6262, 6351, 6463, 7005, 7039, 7049, 7050, 7068, 7075, 7175, 7178, 7475,
    ]

    private static func isAlloy(_ b: UnsafeBufferPointer<UInt8>, digits: Range<Int>, temper: UInt8) -> Bool {
        guard digits.count == 4, temper == UInt8(ascii: "T") || temper == UInt8(ascii: "H") else { return false }
        let number = digits.reduce(0) { $0 * 10 + Int(b[$1] - 0x30) }
        return alloys.contains(number)
    }

    @inline(__always) static func isDigit(_ c: UInt8) -> Bool { c &- 0x30 < 10 }
    @inline(__always) private static func isUpper(_ c: UInt8) -> Bool { c &- 0x41 < 26 }
    @inline(__always) private static func isAlphanumeric(_ c: UInt8) -> Bool {
        isDigit(c) || (c | 0x20) &- 0x61 < 26 || c >= 0x80
    }

    // MARK: - Searching and sorting

    /// The name as searched and sorted: case and accents ignored, UTF-8.
    public static func folded(_ name: String) -> [UInt8] {
        if name.utf8.allSatisfy({ $0 < 0x80 }) { // ASCII: lowercase only, much faster
            return name.utf8.map { $0 &- 0x41 < 26 ? $0 | 0x20 : $0 }
        }
        return Array(name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).utf8)
    }

    /// Whether `name` contains `query` (both folded).
    public static func contains(_ name: [UInt8], _ query: [UInt8]) -> Bool {
        guard !query.isEmpty else { return true }
        guard name.count >= query.count else { return false }
        return name.withUnsafeBytes { n in
            query.withUnsafeBytes { q in memmem(n.baseAddress, n.count, q.baseAddress, q.count) != nil }
        }
    }

    /// Finder's order for folded names: numbers inside names by value ("Rib 2" before "Rib 10").
    public static func compare(_ a: [UInt8], _ b: [UInt8]) -> Int {
        var i = 0, j = 0
        while i < a.count, j < b.count {
            if isDigit(a[i]) && isDigit(b[j]) {
                // Compare the two numbers: skip leading zeros, then the longer is larger.
                var i0 = i, j0 = j
                while i0 < a.count, a[i0] == 0x30 { i0 += 1 }
                while j0 < b.count, b[j0] == 0x30 { j0 += 1 }
                var i1 = i0, j1 = j0
                while i1 < a.count, isDigit(a[i1]) { i1 += 1 }
                while j1 < b.count, isDigit(b[j1]) { j1 += 1 }
                if i1 - i0 != j1 - j0 { return i1 - i0 < j1 - j0 ? -1 : 1 }
                for k in 0..<(i1 - i0) where a[i0 + k] != b[j0 + k] { return a[i0 + k] < b[j0 + k] ? -1 : 1 }
                i = i1
                j = j1
            } else {
                if a[i] != b[j] { return a[i] < b[j] ? -1 : 1 }
                i += 1
                j += 1
            }
        }
        return (a.count - i) - (b.count - j) < 0 ? -1 : (a.count - i) == (b.count - j) ? 0 : 1
    }
}
