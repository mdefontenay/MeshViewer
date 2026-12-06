import Foundation

/// A few entries of a list, without reading the rest (DESIGN.md §8.13, a time probe's points): a
/// binary entry is at a fixed offset; an ASCII list written one entry per line is walked by
/// counting line ends 64 bytes at a time (no number is parsed before the entries asked for).
extension FoamList {
    /// Entries `indices` (ascending), `components` values each, as Float; NaN for an index past the end.
    func entries(_ indices: [Int], file: FoamFile) throws -> [Float] {
        let n = components
        var out = [Float](repeating: .nan, count: indices.count * n)
        if isUniform {
            let one = try values(of: data, file: file)
            for k in indices.indices { for c in 0..<n { out[k * n + c] = one[c] } }
            return out
        }
        if isBinary {
            let p = UnsafeRawPointer(file.base + data.lowerBound)
            for (k, i) in indices.enumerated() where i >= 0 && i < count {
                for c in 0..<n {
                    let at = i * n + c
                    out[k * n + c] = file.scalarBytes == 8 ? Float(p.loadUnaligned(fromByteOffset: at * 8, as: Double.self))
                        : p.loadUnaligned(fromByteOffset: at * 4, as: Float.self)
                }
            }
            return out
        }
        let base = file.base
        guard count > 10, data.count > 0, base[data.lowerBound] == 0x0A else {
            // A short list on a few lines: parsed whole.
            let all = try Self.parse(file, data, expected: count * n) { $0.double().map(Float.init) }
            for (k, i) in indices.enumerated() where i >= 0 && i < count {
                for c in 0..<n { out[k * n + c] = all[i * n + c] }
            }
            return out
        }
        // One entry per line: entry i starts after the (i + 1)-th line end from the list's start.
        var at = data.lowerBound, line = 0 // `at` is just after the `line`-th line end
        for (k, i) in indices.enumerated() where i >= 0 && i < count {
            guard let start = Self.skipLines(base, from: at, end: data.upperBound, count: i + 1 - line) else { break }
            at = start
            line = i + 1
            var stop = start
            while stop < data.upperBound, base[stop] != 0x0A { stop += 1 }
            let entry = try values(of: start..<stop, file: file)
            for c in 0..<n { out[k * n + c] = entry[c] }
        }
        return out
    }

    /// The `components` numbers in `range` (parentheses and spaces skipped).
    private func values(of range: Range<Int>, file: FoamFile) throws -> [Float] {
        if isBinary {
            let p = UnsafeRawPointer(file.base + range.lowerBound)
            return (0..<components).map {
                file.scalarBytes == 8 ? Float(p.loadUnaligned(fromByteOffset: $0 * 8, as: Double.self))
                    : p.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self)
            }
        }
        var c = TextCursor(file.base, range)
        var out: [Float] = []
        while out.count < components {
            while c.p < c.end, c.p.pointee <= 0x20 || c.p.pointee == UInt8(ascii: "(") || c.p.pointee == UInt8(ascii: ")") { c.p += 1 }
            guard c.p < c.end, let v = c.double() else {
                throw file.error(String(localized: "has something that isn’t a number on line \(TextChunks.lineNumber(file.base, offset: c.p - file.base))."))
            }
            out.append(Float(v))
        }
        return out
    }

    /// Just after the `lines`-th line end from `from` (`from` itself for 0); nil if the text ends first.
    /// Counts 32 bytes at a time, 8 per word (a line end's byte becomes 0x80, then a population
    /// count): memory speed, not a call per line.
    static func skipLines(_ base: UnsafePointer<UInt8>, from: Int, end: Int, count lines: Int) -> Int? {
        guard lines > 0 else { return from }
        var p = from, left = lines
        @inline(__always) func newlines(_ word: UInt64) -> Int {
            let x = word ^ 0x0A0A_0A0A_0A0A_0A0A // line ends are now 0
            let t = (x & 0x7F7F_7F7F_7F7F_7F7F) &+ 0x7F7F_7F7F_7F7F_7F7F
            return (~(t | x | 0x7F7F_7F7F_7F7F_7F7F)).nonzeroBitCount // 0x80 exactly where a byte was 0
        }
        let raw = UnsafeRawPointer(base)
        while p + 32 <= end {
            let found = newlines(raw.loadUnaligned(fromByteOffset: p, as: UInt64.self))
                + newlines(raw.loadUnaligned(fromByteOffset: p + 8, as: UInt64.self))
                + newlines(raw.loadUnaligned(fromByteOffset: p + 16, as: UInt64.self))
                + newlines(raw.loadUnaligned(fromByteOffset: p + 24, as: UInt64.self))
            if found >= left { break } // the line end sought is in these bytes
            left -= found
            p += 32
        }
        while p < end {
            if base[p] == 0x0A {
                left -= 1
                if left == 0 { return p + 1 }
            }
            p += 1
        }
        return nil
    }
}
