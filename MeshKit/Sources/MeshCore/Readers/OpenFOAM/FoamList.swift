import Foundation

/// A list in an OpenFOAM file, located but not read (DESIGN.md §5.10): `N (…)` (ASCII or binary
/// bytes), or `N{value}` (one value for all). Read in parallel straight into shared arrays; big
/// ASCII lists are written one entry per line, so part of one (the boundary faces) is found by
/// counting line ends, without parsing what comes before.
struct FoamList {
    let count: Int
    /// Values per entry: 1 (label, scalar), 3 (vector), 6 (symmTensor), 9 (tensor).
    let components: Int
    let isBinary: Bool
    /// The bytes between `(` and `)`, or between `{` and `}` for a uniform list.
    let data: Range<Int>
    let isUniform: Bool
    /// Labels (integers) rather than scalars.
    let isLabel: Bool

    /// Components of a `List<type>` word; nil if it isn't a list of numbers.
    static func kind(_ type: String?) -> (components: Int, isLabel: Bool)? {
        guard let type else { return nil }
        let inner = type.hasPrefix("List<") ? String(type.dropFirst(5).dropLast()) : type
        switch inner {
        case "scalar", "sphericalTensor": return (1, false)
        case "vector": return (3, false)
        case "symmTensor": return (6, false)
        case "tensor": return (9, false)
        case "label": return (1, true)
        default: return nil
        }
    }

    /// The list whose count was just read; the scanner is at its `(` or `{` and ends after it.
    /// `type` (`List<vector>`) gives the binary size; mesh files pass `components`/`isLabel`.
    static func read(_ s: inout FoamScanner, count: Int, type: String?, file: FoamFile,
                     components: Int? = nil, isLabel: Bool? = nil) throws -> FoamList {
        let kind = components.map { ($0, isLabel ?? false) } ?? kind(type)
        let n = kind?.0 ?? 1
        let binary = file.isBinary && kind != nil
        let bytes = n * ((kind?.1 ?? false) ? file.labelBytes : file.scalarBytes)
        guard let open = s.peek() else { throw file.error(String(localized: "ends before a list of \(count) values.")) }
        // An empty list written without parentheses ("value nonuniform List<scalar> 0;"): binary
        // fields of a processor holding none of a patch's faces.
        if count == 0, open != UInt8(ascii: "("), open != UInt8(ascii: "{") {
            return FoamList(count: 0, components: n, isBinary: binary, data: s.at..<s.at, isUniform: false, isLabel: kind?.1 ?? false)
        }
        let start = s.at + 1
        let base = s.base
        func find(_ byte: UInt8, from: Int) -> Int? {
            guard from < s.end, let p = memchr(base + from, Int32(byte), s.end - from) else { return nil }
            return UnsafePointer(p.assumingMemoryBound(to: UInt8.self)) - base
        }
        var stop: Int?
        if open == UInt8(ascii: "{") {
            stop = binary ? start + bytes : find(UInt8(ascii: "}"), from: start)
            if let e = stop, e < s.end, base[e] != UInt8(ascii: "}") { stop = nil }
        } else if open == UInt8(ascii: "(") {
            if binary {
                let e = start + count * bytes
                stop = e < s.end && base[e] == UInt8(ascii: ")") ? e : nil
            } else if count > 64 {
                // One entry per line: the list ends at the first ")" that starts a line (entries
                // with parentheses, like vectors and faces), or at the first ")" (plain numbers).
                if n == 1 && components == nil && type.map({ !$0.contains("face") }) ?? true && kind != nil {
                    stop = find(UInt8(ascii: ")"), from: start)
                } else if let p = memmem(base + start, s.end - start, "\n)", 2) {
                    stop = UnsafePointer(p.assumingMemoryBound(to: UInt8.self)) - base + 1
                }
            }
            if stop == nil, !binary { stop = matching(base, from: start, end: s.end) }
        }
        guard let e = stop else { throw file.error(String(localized: "ends before its list of \(count) values.")) }
        s.at = e + 1
        return FoamList(count: count, components: n, isBinary: binary, data: start..<e,
                        isUniform: open == UInt8(ascii: "{"), isLabel: kind?.1 ?? false)
    }

    /// The `)` closing the `(` just before `from`.
    private static func matching(_ base: UnsafePointer<UInt8>, from: Int, end: Int) -> Int? {
        var depth = 1, k = from
        while k < end {
            let b = base[k]
            if b == UInt8(ascii: "(") { depth += 1 } else if b == UInt8(ascii: ")") { depth -= 1; if depth == 0 { return k } }
            k += 1
        }
        return nil
    }

    // MARK: - Values

    /// Every value as Double (points), `count × components`.
    func doubles(_ file: FoamFile) throws -> SharedArray<Double> {
        try values(file, entries: 0..<count, ascii: { $0.double() }, binary: { p, i in
            file.scalarBytes == 8 ? p.loadUnaligned(fromByteOffset: i * 8, as: Double.self)
                : Double(p.loadUnaligned(fromByteOffset: i * 4, as: Float.self))
        })
    }

    /// Every value as Float (fields), `count × components`.
    func floats(_ file: FoamFile) throws -> SharedArray<Float> {
        try values(file, entries: 0..<count, ascii: { $0.double().map(Float.init) }, binary: { p, i in
            file.scalarBytes == 8 ? Float(p.loadUnaligned(fromByteOffset: i * 8, as: Double.self))
                : p.loadUnaligned(fromByteOffset: i * 4, as: Float.self)
        })
    }

    /// Labels `entries` (all by default) as UInt32; negative or too large ones are an error.
    func labels(_ file: FoamFile, entries: Range<Int>? = nil) throws -> SharedArray<UInt32> {
        let out = try values(file, entries: entries ?? 0..<count, ascii: { c -> UInt32? in
            guard let v = c.integer(), v >= 0, v < Int(UInt32.max) else { return nil }
            return UInt32(v)
        }, binary: { p, i -> UInt32 in
            let v = file.labelBytes == 8 ? Int(p.loadUnaligned(fromByteOffset: i * 8, as: Int64.self))
                : Int(p.loadUnaligned(fromByteOffset: i * 4, as: Int32.self))
            return v >= 0 && v < Int(UInt32.max) ? UInt32(v) : UInt32.max
        })
        if isBinary, out.count > 0 {
            let ranges = Parallel.ranges(out.count)
            let bad = Parallel.map(ranges.count) { r in ranges[r].contains { out[$0] == UInt32.max } }
            if bad.contains(true) { throw file.error(String(localized: "has a negative number where a number of a point, face or cell was expected.")) }
        }
        return out
    }

    /// Entries `entries` as `T`, `components` values each: binary converted in parallel, ASCII parsed
    /// in parallel pieces cut at line ends (big lists: only the lines of those entries).
    private func values<T: BitwiseCopyable>(_ file: FoamFile, entries: Range<Int>,
                                            ascii: (inout TextCursor) -> T?,
                                            binary: (UnsafeRawPointer, Int) -> T) throws -> SharedArray<T> {
        let total = entries.count * components
        if isUniform {
            let one: [T]
            if isBinary {
                one = (0..<components).map { binary(UnsafeRawPointer(file.base + data.lowerBound), $0) }
            } else {
                one = try Self.parse(file, data, expected: components, ascii).array
            }
            let out = SharedArray<T>(count: total)
            for i in 0..<entries.count { for c in 0..<components { out[i * components + c] = one[c] } }
            return out
        }
        if isBinary {
            let out = SharedArray<T>(count: total)
            let o = SharedPointer(out.pointer)
            let p = UnsafeRawPointer(file.base + data.lowerBound)
            let first = entries.lowerBound * components
            let ranges = Parallel.ranges(total, minimum: 65_536)
            Parallel.forEach(ranges.count) { r in
                for i in ranges[r] { o[i] = binary(p, first + i) }
            }
            return out
        }
        let range = entries == 0..<count ? data : (lineRange(file, entries) ?? data)
        if range == data, entries != 0..<count {
            // Not one entry per line: parse all, keep the part asked for.
            let all = try Self.parse(file, data, expected: count * components, ascii)
            let out = SharedArray<T>(count: total)
            out.pointer.update(from: all.pointer + entries.lowerBound * components, count: total)
            return out
        }
        return try Self.parse(file, range, expected: total, ascii)
    }

    /// Numbers in `range`, parentheses and line ends between them ignored.
    static func parse<T: BitwiseCopyable>(_ file: FoamFile, _ range: Range<Int>, expected: Int,
                                          _ value: (inout TextCursor) -> T?) throws -> SharedArray<T> {
        let base = file.base
        let pieces = TextChunks.split(base, range)
        let results = Parallel.map(pieces.count) { i -> (values: [T], bad: Int?) in
            var c = TextCursor(base, pieces[i])
            var out: [T] = []
            out.reserveCapacity(pieces[i].count / 6)
            while true {
                while c.p < c.end, c.p.pointee <= 0x20 || c.p.pointee == UInt8(ascii: "(") || c.p.pointee == UInt8(ascii: ")") {
                    c.p += 1
                }
                if c.p >= c.end { break }
                guard let v = value(&c) else { return (out, c.p - base) }
                out.append(v)
            }
            return (out, nil)
        }
        if let bad = results.lazy.compactMap(\.bad).first {
            throw file.error(String(localized: "has something that isn’t a number on line \(TextChunks.lineNumber(base, offset: bad))."))
        }
        let found = results.reduce(0) { $0 + $1.values.count }
        guard found == expected else {
            throw file.error(String(localized: "has \(found) values where \(expected) were expected."))
        }
        let out = SharedArray<T>(count: found)
        MSHReader.concatenate(results.map(\.values), into: out)
        return out
    }

    /// The bytes of entries `entries` of an ASCII list written one entry per line ("(\n" then a
    /// line each): found by counting line ends in parallel. Nil if the list isn't written so.
    func lineRange(_ file: FoamFile, _ entries: Range<Int>) -> Range<Int>? {
        let base = file.base
        guard !isBinary, !isUniform, count > 10, data.count > 0, base[data.lowerBound] == 0x0A else { return nil }
        let chunks = Parallel.ranges(data.count, minimum: 1 << 20).map { ($0.lowerBound + data.lowerBound)..<($0.upperBound + data.lowerBound) }
        let counts = Parallel.map(chunks.count) { k -> Int in
            var n = 0, p = base + chunks[k].lowerBound
            let end = base + chunks[k].upperBound
            while p < end, let q = memchr(p, 0x0A, end - p) {
                n += 1
                p = UnsafePointer(q.assumingMemoryBound(to: UInt8.self)) + 1
            }
            return n
        }
        guard counts.reduce(0, +) >= count else { return nil }
        /// Just after the `n`-th line end (1-based).
        func after(_ n: Int) -> Int {
            var seen = 0
            for (k, chunk) in chunks.enumerated() {
                guard seen + counts[k] >= n else { seen += counts[k]; continue }
                var p = base + chunk.lowerBound
                while let q = memchr(p, 0x0A, base + chunk.upperBound - p) {
                    seen += 1
                    p = UnsafePointer(q.assumingMemoryBound(to: UInt8.self)) + 1
                    if seen == n { return p - base }
                }
            }
            return data.upperBound
        }
        let start = after(entries.lowerBound + 1)
        let end = entries.upperBound >= count ? data.upperBound : after(entries.upperBound + 1)
        return start..<end
    }

    // MARK: - Faces

    /// Faces `entries` of a `faceList` (ASCII `4(a b c d)` a line), as CSR: `offsets` (entries + 1)
    /// into `nodes`.
    func faces(_ file: FoamFile, entries: Range<Int>) throws -> (offsets: SharedArray<UInt32>, nodes: SharedArray<UInt32>) {
        guard !isBinary else {
            throw file.error(String(localized: "is a binary face list in an old format Mesh Viewer can’t read."))
        }
        let base = file.base
        let range = lineRange(file, entries) ?? data
        let skip = range == data ? entries.lowerBound : 0
        let pieces = TextChunks.split(base, range)
        // Each piece: its numbers (n, then n nodes, for each face).
        let results = Parallel.map(pieces.count) { i -> (numbers: [UInt32], faces: Int, bad: Int?) in
            var c = TextCursor(base, pieces[i])
            var out: [UInt32] = []
            out.reserveCapacity(pieces[i].count / 5)
            var faces = 0, left = 0
            while true {
                while c.p < c.end, c.p.pointee <= 0x20 || c.p.pointee == UInt8(ascii: "(") || c.p.pointee == UInt8(ascii: ")") {
                    c.p += 1
                }
                if c.p >= c.end { break }
                guard let v = c.integer(), v >= 0, v < Int(UInt32.max) else { return (out, faces, c.p - base) }
                if left == 0 {
                    guard v >= 3 else { return (out, faces, c.p - base) }
                    left = v
                    faces += 1
                } else {
                    left -= 1
                }
                out.append(UInt32(v))
            }
            return (out, faces, left == 0 ? nil : c.p - base)
        }
        if let bad = results.lazy.compactMap(\.bad).first {
            throw file.error(String(localized: "has an invalid face on line \(TextChunks.lineNumber(base, offset: bad))."))
        }
        let found = results.reduce(0) { $0 + $1.faces }
        guard found - skip >= entries.count else {
            throw file.error(String(localized: "has \(found) faces where \(count) were expected."))
        }
        // All faces parsed (a short list on few lines): drop those before the entries.
        var faceBase: [Int] = [], nodeBase: [Int] = []
        var f = 0, m = 0
        for r in results {
            faceBase.append(f)
            nodeBase.append(m)
            f += r.faces
            m += r.numbers.count - r.faces
        }
        let allOffsets = SharedArray<UInt32>(count: found + 1)
        let allNodes = SharedArray<UInt32>(count: m)
        let o = SharedPointer(allOffsets.pointer), out = SharedPointer(allNodes.pointer)
        Parallel.forEach(results.count) { i in
            var face = faceBase[i], at = nodeBase[i], k = 0
            let numbers = results[i].numbers
            while k < numbers.count {
                let n = Int(numbers[k])
                o[face] = UInt32(at)
                for j in 0..<n { out[at + j] = numbers[k + 1 + j] }
                at += n
                k += n + 1
                face += 1
            }
        }
        allOffsets[found] = UInt32(m)
        guard skip > 0 || found != entries.count else { return (allOffsets, allNodes) }
        let first = Int(allOffsets[skip]), last = Int(allOffsets[skip + entries.count])
        let offsets = SharedArray<UInt32>(count: entries.count + 1)
        for k in 0...entries.count { offsets[k] = allOffsets[skip + k] - UInt32(first) }
        let nodes = SharedArray<UInt32>(count: last - first)
        nodes.pointer.update(from: allNodes.pointer + first, count: last - first)
        return (offsets, nodes)
    }
}
