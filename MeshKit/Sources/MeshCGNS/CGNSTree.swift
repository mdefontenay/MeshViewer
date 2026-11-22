import Foundation
import MeshCore
import MeshHDF5

/// A CGNS node in an HDF5 file: a group with a "label" attribute (its SIDS type, e.g. "Zone_t"),
/// its data in a " data" dataset, its children as subgroups (names not starting with a space).
struct CGNSNode {
    let group: HDF5Group
    let name: String
    let label: String

    init(_ group: HDF5Group, name: String) throws {
        self.group = group
        self.name = name
        label = (try? group.stringAttribute("label")) ?? ""
    }

    func children() throws -> [CGNSNode] {
        try group.childNames().filter { !$0.hasPrefix(" ") }.map { try CGNSNode(group.group($0), name: $0) }
    }

    func children(labeled label: String) throws -> [CGNSNode] {
        try children().filter { $0.label == label }
    }

    func child(named name: String) throws -> CGNSNode? {
        try group.contains(name) ? CGNSNode(group.group(name), name: name) : nil
    }

    var hasData: Bool { (try? group.contains(" data")) ?? false }

    func dataset() throws -> HDF5Dataset { try group.dataset(" data") }

    /// Character data (C1), e.g. "Unstructured" or "FaceCenter".
    func text() throws -> String {
        let bytes = try dataset().read(as: UInt8.self).array
        let end = bytes.firstIndex(of: 0) ?? bytes.count
        return String(decoding: bytes[..<end], as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }

    /// Small integer data (I4 or I8), e.g. a zone's sizes or an element range.
    func integers() throws -> [Int] {
        try dataset().read(as: Int64.self).array.map { Int($0) }
    }
}

/// A numeric CGNS array as stored: read in place from the mapped file when it's contiguous and
/// uncompressed (the fast path: no copy, converted where it's used, on all cores), else read by
/// HDF5 in one call into a shared array of the same type. `owner` keeps the memory alive.
struct StoredArray: @unchecked Sendable {
    typealias Kind = RawNumbers.Kind

    let raw: RawNumbers
    let owner: AnyObject?
    /// True if read through HDF5 (compressed or chunked data).
    let viaHDF5: Bool

    var base: UnsafeRawPointer { raw.base }
    var count: Int { raw.count }
    var kind: Kind { raw.kind }
    var byteCount: Int { count * (kind == .int32 || kind == .float32 ? 4 : 8) }

    init(base: UnsafeRawPointer, count: Int, kind: Kind, swap: Bool, owner: AnyObject?, viaHDF5: Bool) {
        raw = RawNumbers(base: base, count: count, kind: kind, swap: swap)
        self.owner = owner
        self.viaHDF5 = viaHDF5
    }

    /// The empty array (a missing coordinate in a 2D file reads as zeros through `zeros`).
    static let empty = StoredArray(base: UnsafeRawPointer(bitPattern: 8)!, count: 0, kind: .float64, swap: false, owner: nil, viaHDF5: false)

    /// - Parameter prefetch: ask the kernel to read the array ahead: for arrays read from start to
    ///   end (connectivity), not for coordinates, of which only the boundary's nodes are used.
    static func load(_ dataset: HDF5Dataset, from file: MappedFile, path: String, prefetch: Bool = false) throws -> StoredArray {
        let kind: Kind
        switch dataset.elementType {
        case .integer(4, _, _): kind = .int32
        case .integer(8, _, _): kind = .int64
        case .float(4, _): kind = .float32
        case .float(8, _): kind = .float64
        default: throw MeshReadError.invalidCGNS(String(localized: "“\(path)” isn’t an array of numbers."))
        }
        let count = dataset.count
        let size = kind == .int32 || kind == .float32 ? 4 : 8
        if let place = try dataset.storedBytes(), place.byteCount == count * size,
           place.offset >= 0, place.offset + place.byteCount <= file.count {
            if prefetch { file.prefetch(place.offset ..< place.offset + place.byteCount) }
            let bigEndian: Bool
            switch dataset.elementType {
            case .integer(_, _, let big), .float(_, let big): bigEndian = big
            default: bigEndian = false
            }
            return StoredArray(base: UnsafeRawPointer(file.base) + place.offset, count: count, kind: kind,
                               swap: bigEndian, owner: file, viaHDF5: false)
        }
        func read<T: HDF5Scalar>(_ type: T.Type) throws -> StoredArray {
            let array: SharedArray<T> = try dataset.read()
            return StoredArray(base: UnsafeRawPointer(array.rawPointer), count: count, kind: kind,
                               swap: false, owner: array, viaHDF5: true)
        }
        switch kind {
        case .int32: return try read(Int32.self)
        case .int64: return try read(Int64.self)
        case .float32: return try read(Float.self)
        case .float64: return try read(Double.self)
        }
    }

    @inline(__always) func int(_ i: Int) -> Int { raw.int(i) }
    @inline(__always) func double(_ i: Int) -> Double { raw.double(i) }
}
