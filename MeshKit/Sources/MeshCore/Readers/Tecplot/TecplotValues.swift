import Darwin

/// Finds and parses values in Tecplot ASCII data (DESIGN.md §5.9). Values are separated by
/// spaces, tabs, commas or line ends, and a block of N values can end in the middle of a line,
/// so where a block ends is only known by counting values. Two ways to find it without parsing:
///
/// - **Regular lines** (Fortran writers such as FUN3D: fixed-width numbers, the same count per
///   line): the block's lines all have the first line's length, so its end is computed, then
///   checked at 16 lines spread over the block (their pages read at once). Nothing in between is read.
/// - Otherwise the values are **counted** in parallel over pieces cut at line ends (a byte scan,
///   no number parsed), in a window that doubles until it holds the block.
enum TecplotValues {
    @inline(__always)
    static func isSeparator(_ b: UInt8) -> Bool { b <= 0x20 || b == UInt8(ascii: ",") }

    /// Values from `p` up to the line end, at most `limit`. `stop`: just past the last value
    /// counted if `limit` was reached, else the line end (its "\n", or `end`).
    @inline(__always)
    static func scanLine(_ base: UnsafePointer<UInt8>, _ p: Int, _ end: Int, limit: Int) -> (count: Int, stop: Int) {
        var i = p, count = 0
        while i < end {
            let b = base[i]
            if b == 0x0A { break }
            if isSeparator(b) { i += 1; continue }
            while i < end, !isSeparator(base[i]) { i += 1 }
            count += 1
            if count == limit { return (count, i) }
        }
        return (count, i)
    }

    /// The offset of the first value at or after `p`.
    static func firstValue(_ base: UnsafePointer<UInt8>, _ p: Int, _ end: Int) -> Int {
        var i = p
        while i < end, isSeparator(base[i]) { i += 1 }
        return i
    }

    /// The offset just past the `count`-th value from `p`. `regular`: try the regular-line jump first.
    /// `warm` reads a range into the file cache before it's counted.
    static func skip(_ base: UnsafePointer<UInt8>, from p: Int, count: Int, end: Int, regular: Bool = true,
                     warm: (Range<Int>) -> Void = { _ in }) throws -> Int {
        guard count > 0 else { return p }
        let rest = scanLine(base, p, end, limit: count)
        if rest.count == count { return rest.stop }
        let remaining = count - rest.count
        let start = min(rest.stop + 1, end)
        guard start < end else { throw MeshReadError.unexpectedEnd }
        let first = scanLine(base, start, end, limit: .max)
        if regular, let stop = regularSkip(base, from: start, count: remaining, end: end, first: first) { return stop }
        let perValue = first.count > 0 ? (first.stop - start + 1) / first.count + 1 : 16
        return try countedSkip(base, from: start, count: remaining, end: end, window: remaining * perValue + 65_536, warm: warm)
    }

    /// Regular lines from `p` (a line start): the end of `count` values if the 16 sampled line ends are where expected.
    private static func regularSkip(_ base: UnsafePointer<UInt8>, from p: Int, count: Int, end: Int,
                                    first: (count: Int, stop: Int)) -> Int? {
        let n = first.count
        guard n > 0, first.stop < end else { return nil }
        let length = first.stop + 1 - p
        let lines = count / n, rest = count % n
        guard p + lines * length <= end else { return nil }
        let samples = min(lines, 16)
        if samples > 0 {
            // Cold files: the sampled pages are read from disk at once, not one after the other.
            Parallel.forEach(samples) { s in
                let j = lines * (s + 1) / samples
                _ = UnsafeRawPointer(base + p + j * length - 1).load(as: UInt8.self)
            }
            for s in 1...samples {
                let j = lines * s / samples
                guard base[p + j * length - 1] == 0x0A else { return nil }
                if s % 4 == 0, scanLine(base, p + (j - 1) * length, end, limit: .max).count != n { return nil }
            }
        }
        let next = p + lines * length
        if rest == 0 { return next - 1 }
        let last = scanLine(base, next, end, limit: rest)
        return last.count == rest ? last.stop : nil
    }

    private static func countedSkip(_ base: UnsafePointer<UInt8>, from p: Int, count: Int, end: Int, window: Int,
                                    warm: (Range<Int>) -> Void) throws -> Int {
        var from = p, remaining = count, window = window
        while from < end {
            var to = min(end, from + window)
            if to < end, let newline = memchr(base + to, 0x0A, end - to) {
                to = UnsafePointer(newline.assumingMemoryBound(to: UInt8.self)) - base + 1
            } else {
                to = end
            }
            warm(from..<to)
            let pieces = TextChunks.split(base, from..<to, minimum: 1 << 20)
            let counts = Parallel.map(pieces.count) { countValues(base, pieces[$0]) }
            var running = 0
            for (i, n) in counts.enumerated() {
                if running + n >= remaining {
                    return scanValues(base, pieces[i], count: remaining - running)
                }
                running += n
            }
            remaining -= running
            from = to
            window *= 2
        }
        throw MeshReadError.unexpectedEnd
    }

    /// Values in a range that starts at a value or a separator.
    static func countValues(_ base: UnsafePointer<UInt8>, _ range: Range<Int>) -> Int {
        var count = 0
        var before: UInt8 = 1 // 1 after a separator
        for i in range {
            let separator: UInt8 = isSeparator(base[i]) ? 1 : 0
            count &+= Int(before & (separator ^ 1))
            before = separator
        }
        return count
    }

    /// The offset just past the `count`-th value of `range`.
    private static func scanValues(_ base: UnsafePointer<UInt8>, _ range: Range<Int>, count: Int) -> Int {
        var i = range.lowerBound, seen = 0
        while i < range.upperBound {
            if isSeparator(base[i]) { i += 1; continue }
            while i < range.upperBound, !isSeparator(base[i]) { i += 1 }
            seen += 1
            if seen == count { return i }
        }
        return i
    }

    // MARK: - Parsing

    /// `range` cut at line ends, with the number of values before each piece; nil if the range
    /// doesn't hold exactly `expected` values.
    private static func pieces(_ base: UnsafePointer<UInt8>, _ range: Range<Int>, expected: Int) -> (pieces: [Range<Int>], firsts: [Int])? {
        let pieces = TextChunks.split(base, range)
        let counts = Parallel.map(pieces.count) { countValues(base, pieces[$0]) }
        var firsts: [Int] = [], running = 0
        for n in counts { firsts.append(running); running += n }
        return running == expected ? (pieces, firsts) : nil
    }

    @inline(__always)
    private static func skipSeparators(_ c: inout TextCursor) {
        while c.p < c.end, isSeparator(c.p.pointee) { c.p += 1 }
    }

    @inline(__always)
    private static func skipValue(_ c: inout TextCursor) {
        while c.p < c.end, !isSeparator(c.p.pointee) { c.p += 1 }
    }

    /// Parses `range`'s values in parallel; `body(cursor, index of its first value)` reads one piece.
    private static func parse(_ base: UnsafePointer<UInt8>, _ range: Range<Int>, expected: Int, what: String,
                              _ body: (inout TextCursor, Int) -> TextError?) throws {
        guard let (pieces, firsts) = pieces(base, range, expected: expected) else {
            throw MeshReadError.invalidTecplot(String(localized: "its \(what) don’t have the number of values the zone header announces."))
        }
        let errors = Parallel.map(pieces.count) { i -> TextError? in
            var cursor = TextCursor(base, pieces[i])
            return body(&cursor, firsts[i])
        }
        if let error = errors.lazy.compactMap({ $0 }).first { throw error.error(in: base) }
    }

    /// A block of `count` values (BLOCK packing) into `out[(first + v) * 3 + axis]`.
    static func coordinates(_ base: UnsafePointer<UInt8>, _ range: Range<Int>, count: Int,
                            into out: SharedPointer<Double>, first: Int, axis: Int) throws {
        try parse(base, range, expected: count, what: String(localized: "coordinates")) { c, start in
            var v = first + start
            while true {
                skipSeparators(&c)
                if c.isAtEnd { return nil }
                guard let x = c.double() else { return TextError(offset: c.p - base, message: String(localized: "A coordinate isn’t a number.")) }
                out[v * 3 + axis] = x
                v += 1
            }
        }
    }

    /// Nodes in POINT packing: `stride` values per node, of which the `columns` (x, y, z; nil
    /// for none) go into `out[(first + n) * 3 + axis]`; the others are skipped unparsed.
    static func pointCoordinates(_ base: UnsafePointer<UInt8>, _ range: Range<Int>, nodes: Int, stride: Int,
                                 columns: [Int?], into out: SharedPointer<Double>, first: Int) throws {
        var axisOfColumn = [Int](repeating: -1, count: stride)
        for (axis, column) in columns.enumerated() { if let column { axisOfColumn[column] = axis } }
        let table = axisOfColumn
        try parse(base, range, expected: nodes * stride, what: String(localized: "nodes")) { c, start in
            var node = start / stride, column = start % stride
            while true {
                skipSeparators(&c)
                if c.isAtEnd { return nil }
                let axis = table[column]
                if axis >= 0 {
                    guard let x = c.double() else { return TextError(offset: c.p - base, message: String(localized: "A coordinate isn’t a number.")) }
                    out[(first + node) * 3 + axis] = x
                } else {
                    skipValue(&c)
                }
                column += 1
                if column == stride { column = 0; node += 1 }
            }
        }
    }

    /// A block of `count` values (BLOCK packing) into `out[v]` as Float (solution variables).
    static func floats(_ base: UnsafePointer<UInt8>, _ range: Range<Int>, count: Int, into out: SharedPointer<Float>) throws {
        try parse(base, range, expected: count, what: String(localized: "values")) { c, start in
            var v = start
            while true {
                skipSeparators(&c)
                if c.isAtEnd { return nil }
                guard let x = c.double() else { return TextError(offset: c.p - base, message: String(localized: "A value isn’t a number.")) }
                out[v] = Float(x)
                v += 1
            }
        }
    }

    /// One column of nodes in POINT packing (`stride` values per node) into `out[n]` as Float;
    /// the other columns are skipped unparsed.
    static func pointFloats(_ base: UnsafePointer<UInt8>, _ range: Range<Int>, nodes: Int, stride: Int, column: Int,
                            into out: SharedPointer<Float>) throws {
        try parse(base, range, expected: nodes * stride, what: String(localized: "nodes")) { c, start in
            var node = start / stride, at = start % stride
            while true {
                skipSeparators(&c)
                if c.isAtEnd { return nil }
                if at == column {
                    guard let x = c.double() else { return TextError(offset: c.p - base, message: String(localized: "A value isn’t a number.")) }
                    out[node] = Float(x)
                } else {
                    skipValue(&c)
                }
                at += 1
                if at == stride { at = 0; node += 1 }
            }
        }
    }

    /// Whole numbers 1…`limit` (0…`limit` with `allowZero`) into `out[at + v]`, minus 1 plus `add`.
    static func integers(_ base: UnsafePointer<UInt8>, _ range: Range<Int>, count: Int, into out: SharedPointer<UInt32>,
                         at: Int = 0, add: Int, limit: Int, allowZero: Bool = false, what: String) throws {
        let low = allowZero ? 0 : 1
        try parse(base, range, expected: count, what: what) { c, start in
            var v = at + start
            while true {
                skipSeparators(&c)
                if c.isAtEnd { return nil }
                guard let n = c.integer(), n >= low, n <= limit else {
                    return TextError(offset: c.p - base, message: String(localized: "A node or element number is out of range."))
                }
                out[v] = UInt32(truncatingIfNeeded: n - 1 + add)
                v += 1
            }
        }
    }

    /// Whole numbers as they are (polytope left and right elements: 0 or negative for none).
    static func signedIntegers(_ base: UnsafePointer<UInt8>, _ range: Range<Int>, count: Int, into out: SharedPointer<Int32>, what: String) throws {
        try parse(base, range, expected: count, what: what) { c, start in
            var v = start
            while true {
                skipSeparators(&c)
                if c.isAtEnd { return nil }
                guard let n = c.integer(), n > Int(Int32.min), n < Int(Int32.max) else {
                    return TextError(offset: c.p - base, message: String(localized: "An element number isn’t a whole number."))
                }
                out[v] = Int32(n)
                v += 1
            }
        }
    }
}
