/// What a triangle is within the file's own face (DESIGN.md §2.2): readers that cut a quad or a
/// polygon into triangles give each triangle a byte of flags. The surface builder stores them in
/// the top 4 bits of the triangle's part word (`MeshModel.triangleParts`), so they cost no memory
/// and the shader reads them with the part it already reads.
///
/// - Bits 0–2: the edge is a cut inside the face, not one of its edges: corners 0–1, 1–2, 2–0.
///   Mesh edges skip it.
/// - Bit 3: the triangle belongs to the same face as the triangle before it. A face's triangles
///   are consecutive, so a face is a triangle without this bit and the ones with it that follow.
///
/// 0 (a triangle that is a whole face) is the default: triangle files need no flags.
/// Same values as `MVTriangleCut…` and `MVTriangleSameFace` in MeshShaderTypes.h.
package enum TriangleFlags {
    package static let cut01: UInt8 = 1 << 0
    package static let cut12: UInt8 = 1 << 1
    package static let cut20: UInt8 = 1 << 2
    package static let sameFace: UInt8 = 1 << 3

    /// Where the flags sit in the part word, and the part bits under them.
    package static let shift: UInt32 = 28
    package static let partMask: UInt32 = (1 << 28) - 1

    /// Flags of a fan triangle (corner 0, k, k + 1) of a face, `earlier` and `later` telling
    /// whether the face has triangles before and after this one. Its 0–k edge is a cut if there
    /// are earlier ones, its (k + 1)–0 edge if there are later ones; `reversed`: stored as
    /// (0, k + 1, k), which swaps the two.
    @inline(__always)
    package static func fan(earlier: Bool, later: Bool, reversed: Bool = false) -> UInt8 {
        let toEarlier = earlier ? (reversed ? cut20 : cut01) : 0
        let toLater = later ? (reversed ? cut01 : cut20) : 0
        return toEarlier | toLater | (earlier ? sameFace : 0)
    }

    /// The flags of a triangle's part word.
    @inline(__always)
    package static func flags(ofPartWord word: UInt32) -> UInt8 { UInt8(truncatingIfNeeded: word >> shift) }

    /// The part of a triangle's part word.
    @inline(__always)
    package static func part(ofPartWord word: UInt32) -> Int { Int(word & partMask) }
}
