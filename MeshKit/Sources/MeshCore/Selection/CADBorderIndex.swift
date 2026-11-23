/// A CAD model's border segments by face (DESIGN.md §8.5): picking an edge or a vertex near the
/// pointer looks only at the borders of the faces under it. Built once, in the background, the
/// first time Feature Edge or Feature Node is chosen (one pass over the borders, 8 bytes each).
public final class CADBorderIndex: Sendable {
    private let starts: SharedArray<UInt32>
    private let segments: SharedArray<UInt32>

    public init(_ cad: CADStructure) {
        let faces = cad.borderFaces.pointer, borderCount = cad.borderCount
        let starts = SharedArray<UInt32>(count: cad.faceCount + 1)
        for s in 0..<(2 * borderCount) where faces[s] != CADStructure.noFace {
            // Both sides of a seam are one face: listed once.
            if s & 1 == 1, faces[s] == faces[s - 1] { continue }
            starts[Int(faces[s]) + 1] += 1
        }
        for f in 0..<cad.faceCount { starts[f + 1] += starts[f] }
        let segments = SharedArray<UInt32>(count: Int(starts[cad.faceCount]))
        var cursor = (0..<cad.faceCount).map { starts[$0] }
        for s in 0..<(2 * borderCount) where faces[s] != CADStructure.noFace {
            if s & 1 == 1, faces[s] == faces[s - 1] { continue }
            let f = Int(faces[s])
            segments[Int(cursor[f])] = UInt32(s / 2)
            cursor[f] += 1
        }
        self.starts = starts
        self.segments = segments
    }

    /// The border segments of a face.
    public func segments(ofFace face: Int) -> UnsafeBufferPointer<UInt32> {
        UnsafeBufferPointer(start: segments.pointer + Int(starts[face]), count: Int(starts[face + 1] - starts[face]))
    }
}
