import Foundation

/// Walks the bulk data cards of a piece of text (DESIGN.md §5.15): small field (8 columns), large
/// field (16 columns, name ending in `*`), free field (commas), tabs expanded to 8-column stops;
/// a card goes on over its continuation lines (starting with `+`, `*`, `,` or a blank first
/// field), comment lines between them skipped. Fields are numbered from the one after the name:
/// each line gives 8 (large field: 4 per line), padded, so field 8 is the first continuation field.
struct NastranCards {
    enum Item {
        case card
        /// A `$` line, without the `$`.
        case comment(UnsafeBufferPointer<UInt8>)
        /// INCLUDE and its file name (quoted names may go on over several lines).
        case include(String, offset: Int)
        /// ENDDATA: nothing after it is read.
        case end
    }

    let base: UnsafePointer<UInt8>
    private var p: UnsafePointer<UInt8>
    private let end: UnsafePointer<UInt8>
    /// The current card.
    private(set) var name = NastranName(0)
    private(set) var fields: [NastranField] = []
    private(set) var cardOffset = 0
    private(set) var isLarge = false
    private let scratch = NastranScratch()

    init(_ base: UnsafePointer<UInt8>, _ range: Range<Int>) {
        self.base = base
        p = base + range.lowerBound
        end = base + range.upperBound
        fields.reserveCapacity(64)
    }

    /// Field `i` (0: the one after the name); blank past the card's end.
    @inline(__always)
    subscript(i: Int) -> NastranField {
        i < fields.count ? fields[i] : NastranField(start: base, count: 0)
    }

    var fieldCount: Int { fields.count }

    // MARK: - Lines

    /// The line at `p` without its line end; moves past it.
    @inline(__always)
    private mutating func line() -> UnsafeBufferPointer<UInt8> {
        let start = p
        var stop: UnsafePointer<UInt8>
        if let newline = memchr(p, 0x0A, end - p) {
            stop = UnsafePointer(newline.assumingMemoryBound(to: UInt8.self))
            p = stop + 1
        } else {
            stop = end
            p = end
        }
        if stop > start, (stop - 1).pointee == 0x0D { stop -= 1 }
        return UnsafeBufferPointer(start: start, count: stop - start)
    }

    private static func isBlank(_ line: UnsafeBufferPointer<UInt8>) -> Bool {
        !line.contains { $0 > 0x20 }
    }

    /// Whether a line goes on the card before it: a continuation mark, or a blank name field with data after it.
    @inline(__always)
    private static func continues(_ line: UnsafeBufferPointer<UInt8>) -> Bool {
        guard let c = line.first else { return false }
        if c == UInt8(ascii: "+") || c == UInt8(ascii: "*") || c == UInt8(ascii: ",") { return true }
        return (c == 0x20 || c == 0x09) && !isBlank(line)
    }

    // MARK: - Cards

    /// The next card, comment, INCLUDE or ENDDATA; nil at the end.
    mutating func next() -> Item? {
        while p < end {
            let lineStart = p
            let first = line()
            guard let c = first.first else { continue }
            if c == UInt8(ascii: "$") { return .comment(UnsafeBufferPointer(rebasing: first.dropFirst())) }
            // A stray continuation (its card was skipped) or a blank line.
            if Self.continues(first) || Self.isBlank(first) { continue }
            scratch.reset()
            fields.removeAll(keepingCapacity: true)
            cardOffset = lineStart - base
            let free = Self.isFree(first)
            // The name: up to a comma (free field), else 8 columns, a tab ending it early.
            let nameField = free ? Self.freeName(first)
                : UnsafeBufferPointer(rebasing: first[0..<(first.prefix(8).firstIndex(of: 0x09) ?? min(8, first.count))])
            var nameBytes = NastranField(start: nameField.baseAddress ?? base, count: nameField.count).trimmed
            isLarge = nameBytes.last == UInt8(ascii: "*")
            if isLarge { nameBytes = UnsafeBufferPointer(rebasing: nameBytes.dropLast()) }
            name = NastranName(nameBytes)
            if name.raw == NastranCardName.enddata { p = end; return .end }
            if name.raw == NastranCardName.include { return .include(includeName(first), offset: cardOffset) }
            split(first, free: free)
            // Continuation lines; comments between them skipped, but comments before the next
            // card are left for it (they may name it).
            var skippedFrom: UnsafePointer<UInt8>?
            while p < end {
                let saved = p
                let next = line()
                if next.first == UInt8(ascii: "$") || Self.isBlank(next) {
                    if skippedFrom == nil { skippedFrom = saved }
                    continue
                }
                guard Self.continues(next) else { p = skippedFrom ?? saved; break }
                skippedFrom = nil
                split(next, free: Self.isFree(next))
            }
            if p >= end, let skippedFrom { p = skippedFrom }
            return .card
        }
        return nil
    }

    private static func isFree(_ line: UnsafeBufferPointer<UInt8>) -> Bool {
        for c in line {
            if c == UInt8(ascii: ",") { return true }
            if c == UInt8(ascii: "$") { return false }
        }
        return false
    }

    private static func freeName(_ line: UnsafeBufferPointer<UInt8>) -> UnsafeBufferPointer<UInt8> {
        let comma = line.firstIndex(of: UInt8(ascii: ",")) ?? line.count
        return UnsafeBufferPointer(rebasing: line[0..<comma])
    }

    /// Appends a line's data fields (after its name or continuation field), padded to the line's width.
    private mutating func split(_ line: UnsafeBufferPointer<UInt8>, free: Bool) {
        let perLine = isLarge ? 4 : 8
        var data = line
        if let dollar = line.firstIndex(of: UInt8(ascii: "$")) { data = UnsafeBufferPointer(rebasing: line[0..<dollar]) }
        guard let start = data.baseAddress else {
            for _ in 0..<perLine { fields.append(NastranField(start: base, count: 0)) }
            return
        }
        if free {
            // A line with more fields than one line holds and its continuation field (pyNastran's
            // `CORD2C,1,0, 0.,0.,0., 0.,0.,1., 0.,1.,0.`) goes on as the next lines' fields.
            let commas = data.reduce(0) { $0 + ($1 == UInt8(ascii: ",") ? 1 : 0) }
            let limit = commas > perLine + 1 ? commas : perLine
            var k = 0, fieldStart = 0, added = 0
            for i in 0...data.count where i == data.count || data[i] == UInt8(ascii: ",") {
                if k > 0, added < limit {
                    fields.append(NastranField(start: start + fieldStart, count: i - fieldStart))
                    added += 1
                }
                k += 1
                fieldStart = i + 1
            }
            let padded = (added + perLine - 1) / perLine * perLine
            for _ in added..<max(padded, perLine) { fields.append(NastranField(start: base, count: 0)) }
            return
        }
        var text = UnsafePointer(start), count = data.count
        if data.contains(0x09) {
            // Expand tabs to 8-column stops.
            let out = scratch.reserve(data.count * 8)
            var n = 0
            for c in data {
                if c == 0x09 {
                    repeat { out[n] = 0x20; n += 1 } while n % 8 != 0
                } else {
                    out[n] = c
                    n += 1
                }
            }
            text = UnsafePointer(out)
            count = n
        }
        let width = isLarge ? 16 : 8
        for k in 0..<perLine {
            let a = 8 + k * width
            let b = min(a + width, count)
            fields.append(NastranField(start: a < count ? text + a : base, count: a < count ? b - a : 0))
        }
    }

    /// INCLUDE's file name: quoted (on one or more lines) or the rest of the line.
    private mutating func includeName(_ first: UnsafeBufferPointer<UInt8>) -> String {
        var rest = String(decoding: first.dropFirst(7), as: UTF8.self)
        rest = rest.trimmingCharacters(in: .whitespaces)
        guard let quote = rest.first, quote == "'" || quote == "\"" else { return rest }
        var name = String(rest.dropFirst())
        while !name.contains(quote), p < end {
            let saved = p
            let next = line()
            guard !next.isEmpty, next.first != UInt8(ascii: "$") else { p = saved; break }
            name += String(decoding: next, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        }
        if let close = name.firstIndex(of: quote) { name = String(name[..<close]) }
        return name.trimmingCharacters(in: .whitespaces)
    }
}

extension NastranName {
    init(_ raw: UInt64) { self.init(raw: raw) }
    init(raw: UInt64) { self.raw = raw }
}
