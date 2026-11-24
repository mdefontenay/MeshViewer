/// Triangles as a reader collects them in a parallel piece: 3 corners each (node numbers) and,
/// once one of its faces has been cut up, a `TriangleFlags` byte each. While every triangle is a
/// whole face, `flags` stays empty: triangle-only files pay nothing for them.
package struct TriangleList: Sendable {
    package var corners: [UInt32] = []
    package var flags: [UInt8] = []

    package init() {}

    package var count: Int { corners.count / 3 }

    @inline(__always)
    package mutating func append(_ a: UInt32, _ b: UInt32, _ c: UInt32, flags f: UInt8 = 0) {
        if flags.isEmpty && f != 0 { flags = [UInt8](repeating: 0, count: count) }
        corners.append(a); corners.append(b); corners.append(c)
        if !flags.isEmpty || f != 0 { flags.append(f) }
    }

    /// A face of `count` corners at `nodes`, fanned from its first corner; `reversed` flips each
    /// triangle (0, k + 1, k).
    @inline(__always)
    package mutating func appendFan(_ nodes: UnsafePointer<UInt32>, _ count: Int, reversed: Bool) {
        guard count >= 3 else { return }
        for k in 1..<(count - 1) {
            let f = count == 3 ? 0 : TriangleFlags.fan(earlier: k > 1, later: k < count - 2, reversed: reversed)
            if reversed {
                append(nodes[0], nodes[k + 1], nodes[k], flags: f)
            } else {
                append(nodes[0], nodes[k], nodes[k + 1], flags: f)
            }
        }
    }

    /// Turns every triangle over (a, c, b): its 0–1 and 2–0 edges swap, and so do their cut flags.
    package mutating func turnOver() {
        for t in 0..<count { corners.swapAt(t * 3 + 1, t * 3 + 2) }
        for t in flags.indices {
            let f = flags[t]
            flags[t] = f & ~(TriangleFlags.cut01 | TriangleFlags.cut20)
                | (f & TriangleFlags.cut01 != 0 ? TriangleFlags.cut20 : 0) | (f & TriangleFlags.cut20 != 0 ? TriangleFlags.cut01 : 0)
        }
    }

    /// The lists' flags one after the other, in parallel (lists without flags stay 0); nil if
    /// none has any.
    package static func joinedFlags(_ lists: [TriangleList]) -> SharedArray<UInt8>? {
        guard lists.contains(where: { !$0.flags.isEmpty }) else { return nil }
        var offsets: [Int] = []
        var running = 0
        for list in lists {
            offsets.append(running)
            running += list.count
        }
        let flags = SharedArray<UInt8>(count: running) // zero-filled
        let out = SharedPointer(flags.pointer)
        Parallel.forEach(lists.count) { i in
            lists[i].flags.withUnsafeBufferPointer { source in
                guard let from = source.baseAddress, !source.isEmpty else { return }
                (out.base + offsets[i]).update(from: from, count: source.count)
            }
        }
        return flags
    }
}
