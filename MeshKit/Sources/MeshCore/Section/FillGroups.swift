/// Which stencil bit each part's surfaces flip for the Section tool's fill (DESIGN.md §8.6).
///
/// The fill is where the parity of surface layers on a pixel's ray is odd. With one shared bit,
/// two closed parts that overlap (threads modeled into each other, press fits) cancel out where
/// they overlap. So each closed part gets one of bits 1–7, parts whose boxes overlap getting
/// different bits where possible (greedy coloring, biggest first); open parts (patches that only
/// enclose something together, like a CFD domain's boundaries or an OBJ's groups) all share bit 0.
/// The fill is drawn where any bit is odd: the union of the parts.
public enum FillGroups {
    /// Above this many closed parts, bits go by part number (the pairwise test grows as n²).
    public static let colorLimit = 20_000

    /// A bit index (0–7) per part.
    public static func assign(bounds: [BoundingBox], closed: [Bool]) -> [UInt8] {
        var bits = [UInt8](repeating: 0, count: bounds.count)
        let closedParts = bounds.indices.filter { $0 < closed.count && closed[$0] && !bounds[$0].isEmpty }
        guard closedParts.count <= colorLimit else {
            for p in closedParts { bits[p] = UInt8(1 + p % 7) }
            return bits
        }
        func volume(_ b: BoundingBox) -> Double { b.size.x * b.size.y * b.size.z }
        let order = closedParts.sorted { volume(bounds[$0]) > volume(bounds[$1]) }
        var colored: [Int] = []
        var uses = [Int](repeating: 0, count: 8)
        for p in order {
            var taken = [Int](repeating: 0, count: 8)
            let box = bounds[p]
            for q in colored where all(box.min .<= bounds[q].max) && all(bounds[q].min .<= box.max) {
                taken[Int(bits[q])] += 1
            }
            // A free bit (the least used overall); else the one its neighbours use least.
            let candidates = (1...7).filter { taken[$0] == 0 }
            let bit = candidates.min { uses[$0] < uses[$1] } ?? (1...7).min { taken[$0] < taken[$1] }!
            bits[p] = UInt8(bit)
            uses[bit] += 1
            colored.append(p)
        }
        return bits
    }
}
