import Foundation
import MeshCore

/// Faces given one by one: from MIXED sections (the 2D elements among them) and NGON_n sections
/// (the boundary faces only).
final class ListedFaces: Sendable {
    let elements: SharedArray<Int>  // element index in the section (for boundary conditions)
    let offsets: SharedArray<Int>   // first node in the connectivity
    let corners: SharedArray<Int>   // nodes drawn: the corners
    let flips: SharedArray<UInt8>   // 1: reversed so the normal points out of the domain (NGON)

    init(elements: [Int], offsets: [Int], corners: [Int], flips: [Bool]) {
        self.elements = SharedArray(elements)
        self.offsets = SharedArray(offsets)
        self.corners = SharedArray(corners)
        self.flips = SharedArray(flips.map { $0 ? 1 : 0 })
    }

    var count: Int { offsets.count }
}

/// The faces of one section, ready to be triangulated.
struct FaceList: @unchecked Sendable {
    enum Layout {
        /// TRI_* / QUAD_* sections: element `i`'s nodes start at `i * nodes`.
        case uniform(nodes: Int, corners: Int)
        case listed(ListedFaces)
    }

    let zone: Int
    let section: Int
    let connectivity: StoredArray
    let count: Int
    let layout: Layout

    /// The same faces without references, for the hot loops (the list keeps the memory alive).
    var view: FaceView {
        switch layout {
        case .uniform(let nodes, let corners):
            FaceView(connectivity: connectivity.raw, nodes: nodes, corners: corners,
                     elements: nil, offsets: nil, cornerCounts: nil, flips: nil)
        case .listed(let list):
            FaceView(connectivity: connectivity.raw, nodes: 0, corners: 0,
                     elements: list.elements.pointer, offsets: list.offsets.pointer,
                     cornerCounts: list.corners.pointer, flips: list.flips.pointer)
        }
    }
}

struct FaceView: BitwiseCopyable, @unchecked Sendable {
    let connectivity: RawNumbers
    let nodes: Int, corners: Int // uniform sections
    let elements: UnsafePointer<Int>?, offsets: UnsafePointer<Int>?, cornerCounts: UnsafePointer<Int>?
    let flips: UnsafePointer<UInt8>?

    @inline(__always)
    func face(_ i: Int) -> (element: Int, offset: Int, corners: Int, flip: Bool) {
        guard let offsets, let elements, let cornerCounts, let flips else { return (i, i * nodes, corners, false) }
        return (elements[i], offsets[i], cornerCounts[i], flips[i] != 0)
    }
}

enum CGNSFaces {
    /// The face lists of a zone's sections. Volume sections are skipped without reading them;
    /// NFACE_n sections are read only to find NGON boundary faces when there are no ParentElements.
    static func faces(of zone: CGNSZone, index: Int, _ file: MappedFile) throws -> [FaceList] {
        var lists: [FaceList] = []
        let cellsOnly = zone.cellOnlyMixedSections
        for (s, section) in zone.sections.enumerated() where section.mayHoldFaces {
            try Task.checkCancellation()
            if cellsOnly.contains(s), try startsAndEndsWithCells(section, file) {
                Diagnostics.log.info("CGNS section \(section.name, privacy: .public) (MIXED, \(section.count) elements): only cells, not read")
                continue
            }
            let start = ContinuousClock.now
            guard let connectivity = try section.array("ElementConnectivity", file, prefetch: true) else {
                throw MeshReadError.invalidCGNS(String(localized: "the section “\(section.name)” has no connectivity."))
            }
            let layout: FaceList.Layout
            let count: Int
            if section.type == CGNSElementType.mixed {
                let list = try mixed(section, connectivity, offsets: section.array("ElementStartOffset", file))
                (layout, count) = (.listed(list), list.count)
            } else if section.type == CGNSElementType.ngon {
                let list = try ngon(section, connectivity, zone: zone, file)
                (layout, count) = (.listed(list), list.count)
            } else {
                let info = CGNSElementType.info(section.type)!
                guard connectivity.count == section.count * info.nodes else {
                    throw MeshReadError.invalidCGNS(String(localized: "the section “\(section.name)” has \(connectivity.count) connectivity values for \(section.count) elements of \(info.nodes) nodes."))
                }
                (layout, count) = (.uniform(nodes: info.nodes, corners: info.corners), section.count)
            }
            if count > 0 {
                lists.append(FaceList(zone: index, section: s, connectivity: connectivity, count: count, layout: layout))
            }
            let ms = (ContinuousClock.now - start) / .milliseconds(1)
            Diagnostics.log.info("CGNS section \(section.name, privacy: .public) (type \(section.type), \(section.count) elements): \(count) faces; connectivity \(connectivity.byteCount / 1_000_000) MB \(connectivity.viaHDF5 ? "through HDF5" : "mapped", privacy: .public); \(ms) ms")
        }
        return lists
    }

    // MARK: - MIXED

    /// A check before skipping a MIXED section of cells: its first element (and its last, when
    /// ElementStartOffset gives it) is a cell. Reads one or two values, not the section.
    private static func startsAndEndsWithCells(_ section: CGNSSection, _ file: MappedFile) throws -> Bool {
        guard let connectivity = try section.array("ElementConnectivity", file), connectivity.count > 0,
              CGNSElementType.info(connectivity.int(0))?.dimension == 3 else { return false }
        if let offsets = try section.array("ElementStartOffset", file), offsets.count == section.count + 1 {
            let last = offsets.int(section.count - 1)
            guard last >= 0, last < connectivity.count else { return false }
            return CGNSElementType.info(connectivity.int(last))?.dimension == 3
        }
        return true
    }

    /// The 2D elements of a MIXED section: each element is its type code, then its nodes.
    /// ElementStartOffset is used only if it matches the element types all the way (some exporters
    /// fill it with type codes, Lessons §2); otherwise the offsets are rebuilt by walking.
    static func mixed(_ section: CGNSSection, _ connectivity: StoredArray, offsets: StoredArray?) throws -> ListedFaces {
        let count = section.count
        let length = connectivity.count
        func invalid() -> MeshReadError {
            MeshReadError.invalidCGNS(String(localized: "the MIXED section “\(section.name)” has an unknown element type or ends early."))
        }
        // Element e at offset o is valid if its type is known and the next one starts right after its nodes.
        @inline(__always) func step(_ o: Int) -> CGNSElementType.Info? {
            guard o >= 0, o < length else { return nil }
            return CGNSElementType.info(connectivity.int(o))
        }

        if let offsets, offsets.count == count + 1, offsets.int(0) == 0, offsets.int(count) == length {
            let ranges = Parallel.ranges(count)
            let valid = Parallel.map(ranges.count) { r in
                ranges[r].allSatisfy { e in
                    let o = offsets.int(e)
                    guard let info = step(o) else { return false }
                    return offsets.int(e + 1) - o == 1 + info.nodes
                }
            }.allSatisfy { $0 }
            if valid {
                let parts = Parallel.map(ranges.count) { r -> (e: [Int], o: [Int], c: [Int]) in
                    var e: [Int] = [], o: [Int] = [], c: [Int] = []
                    for element in ranges[r] {
                        let at = offsets.int(element)
                        let info = step(at)!
                        if info.dimension == 2 { e.append(element); o.append(at + 1); c.append(info.corners) }
                    }
                    return (e, o, c)
                }
                return ListedFaces(elements: parts.flatMap(\.e), offsets: parts.flatMap(\.o),
                                   corners: parts.flatMap(\.c), flips: [Bool](repeating: false, count: parts.reduce(0) { $0 + $1.e.count }))
            }
            Diagnostics.log.info("CGNS: ElementStartOffset of “\(section.name, privacy: .public)” doesn’t match its element types; walking the connectivity")
        }

        var elements: [Int] = [], starts: [Int] = [], corners: [Int] = []
        var o = 0
        for element in 0..<count {
            guard let info = step(o), o + 1 + info.nodes <= length else { throw invalid() }
            if info.dimension == 2 { elements.append(element); starts.append(o + 1); corners.append(info.corners) }
            o += 1 + info.nodes
        }
        guard o == length else { throw invalid() }
        return ListedFaces(elements: elements, offsets: starts, corners: corners, flips: [Bool](repeating: false, count: elements.count))
    }

    // MARK: - NGON_n

    /// The boundary faces of an NGON_n section (it holds every face of the zone). A face is on the
    /// boundary if it has one parent cell (ParentElements), or is used by one NFACE_n cell; if
    /// neither is in the file (a surface made of polygons), every face is drawn. Faces whose only
    /// cell is on their other side are flipped, so all normals point out of the domain.
    static func ngon(_ section: CGNSSection, _ connectivity: StoredArray, zone: CGNSZone, _ file: MappedFile) throws -> ListedFaces {
        let count = section.count
        let (starts, sizes) = try polygonOffsets(section, connectivity, offsets: section.array("ElementStartOffset", file))

        var keep: (Int) -> (Bool, Bool) = { _ in (true, false) } // (on the boundary, flip)
        if let parents = try section.array("ParentElements", file), parents.count == 2 * count {
            keep = { e in
                let left = parents.int(e), right = parents.int(count + e)
                return (left == 0 || right == 0, left == 0)
            }
        } else if let usage = try nfaceUsage(of: section, in: zone, file) {
            keep = { e in (usage.uses[e] == 1, usage.inward[e]) }
        }

        let ranges = Parallel.ranges(count)
        let parts = Parallel.map(ranges.count) { r -> (e: [Int], o: [Int], c: [Int], f: [Bool]) in
            var e: [Int] = [], o: [Int] = [], c: [Int] = [], f: [Bool] = []
            for element in ranges[r] where sizes[element] >= 3 {
                let (boundary, flip) = keep(element)
                guard boundary else { continue }
                e.append(element); o.append(starts[element]); c.append(sizes[element]); f.append(flip)
            }
            return (e, o, c, f)
        }
        return ListedFaces(elements: parts.flatMap(\.e), offsets: parts.flatMap(\.o),
                           corners: parts.flatMap(\.c), flips: parts.flatMap(\.f))
    }

    /// Where each polygon's nodes start and how many there are. CGNS 4: ElementStartOffset
    /// (checked: starts at 0, rises, ends at the connectivity's length). CGNS 3: each face is its
    /// node count followed by its nodes.
    private static func polygonOffsets(_ section: CGNSSection, _ connectivity: StoredArray,
                                       offsets: StoredArray?) throws -> (starts: [Int], sizes: [Int]) {
        let count = section.count
        let invalid = MeshReadError.invalidCGNS(String(localized: "the NGON section “\(section.name)” has invalid face offsets."))
        if let offsets {
            guard offsets.count == count + 1, offsets.int(0) == 0, offsets.int(count) == connectivity.count else { throw invalid }
            let ranges = Parallel.ranges(count)
            var starts = [Int](repeating: 0, count: count), sizes = [Int](repeating: 0, count: count)
            let ok = starts.withUnsafeMutableBufferPointer { s in
                sizes.withUnsafeMutableBufferPointer { n in
                    nonisolated(unsafe) let s = s, n = n
                    return Parallel.map(ranges.count) { r in
                        var ok = true
                        for e in ranges[r] {
                            let o = offsets.int(e), next = offsets.int(e + 1)
                            ok = ok && next > o
                            s[e] = o
                            n[e] = next - o
                        }
                        return ok
                    }.allSatisfy { $0 }
                }
            }
            guard ok else { throw invalid }
            return (starts, sizes)
        }
        var starts: [Int] = [], sizes: [Int] = []
        starts.reserveCapacity(count); sizes.reserveCapacity(count)
        var o = 0
        for _ in 0..<count {
            guard o < connectivity.count else { throw invalid }
            let n = connectivity.int(o)
            guard n > 0, o + 1 + n <= connectivity.count else { throw invalid }
            starts.append(o + 1); sizes.append(n)
            o += 1 + n
        }
        return (starts, sizes)
    }

    /// How many NFACE_n cells use each face of an NGON section, and whether the last one uses it
    /// reversed (a negative face number: the face's normal points into that cell). Nil if the zone
    /// has no NFACE_n section. One sequential pass over the cells' face lists.
    private static func nfaceUsage(of ngon: CGNSSection, in zone: CGNSZone, _ file: MappedFile) throws -> (uses: [UInt8], inward: [Bool])? {
        let cells = zone.sections.filter { $0.type == CGNSElementType.nface }
        guard !cells.isEmpty else { return nil }
        var uses = [UInt8](repeating: 0, count: ngon.count)
        var inward = [Bool](repeating: false, count: ngon.count)
        for section in cells {
            guard let connectivity = try section.array("ElementConnectivity", file) else { continue }
            let hasOffsets = try section.array("ElementStartOffset", file) != nil
            var i = 0
            while i < connectivity.count {
                var n = connectivity.count - i
                if !hasOffsets { // CGNS 3: each cell is its face count, then its faces
                    n = connectivity.int(i)
                    i += 1
                    guard n >= 0, i + n <= connectivity.count else {
                        throw MeshReadError.invalidCGNS(String(localized: "the NFACE section “\(section.name)” ends early."))
                    }
                }
                for k in i..<(i + n) {
                    let face = connectivity.int(k)
                    let e = abs(face) - ngon.first
                    guard e >= 0, e < ngon.count else { continue } // a face of another NGON section
                    uses[e] = uses[e] &+ (uses[e] < 2 ? 1 : 0)
                    inward[e] = face < 0
                }
                i += n
            }
        }
        return (uses, inward)
    }
}
