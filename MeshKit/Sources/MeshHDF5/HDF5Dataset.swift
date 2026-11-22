// HDF5's native type ids are C globals, set once by H5open and never changed after.
@preconcurrency import CHDF5
import Foundation
import MeshCore

/// A number type HDF5 can convert stored values to while reading.
public protocol HDF5Scalar: BitwiseCopyable {
    /// The HDF5 memory type of `Self`.
    static var memoryType: hid_t { get }
}

// The native type identifiers are set by H5open (HDF5Library opens the library before any read).
extension Int32: HDF5Scalar { public static var memoryType: hid_t { H5T_NATIVE_INT_g } }
extension Int64: HDF5Scalar { public static var memoryType: hid_t { H5T_NATIVE_LLONG_g } }
extension UInt8: HDF5Scalar { public static var memoryType: hid_t { H5T_NATIVE_UCHAR_g } }
extension Float: HDF5Scalar { public static var memoryType: hid_t { H5T_NATIVE_FLOAT_g } }
extension Double: HDF5Scalar { public static var memoryType: hid_t { H5T_NATIVE_DOUBLE_g } }

/// What a dataset or attribute stores, as written in the file.
public enum HDF5ElementType: Equatable, Sendable {
    case integer(bytes: Int, signed: Bool, bigEndian: Bool)
    case float(bytes: Int, bigEndian: Bool)
    /// Fixed-length strings of `bytes` characters (CGNS names: 33).
    case string(bytes: Int)
    case other

    init(_ type: hid_t) {
        let size = H5Tget_size(type)
        let bigEndian = H5Tget_order(type) == H5T_ORDER_BE
        switch H5Tget_class(type) {
        case H5T_INTEGER: self = .integer(bytes: size, signed: H5Tget_sign(type) == H5T_SGN_2, bigEndian: bigEndian)
        case H5T_FLOAT: self = .float(bytes: size, bigEndian: bigEndian)
        case H5T_STRING: self = H5Tis_variable_str(type) > 0 ? .other : .string(bytes: size)
        default: self = .other
        }
    }
}

/// An n-dimensional array in the file (a CGNS node's " data").
public final class HDF5Dataset: HDF5Object {
    public let path: String
    public let handle: HDF5Handle
    let file: HDF5File
    /// Dimensions as HDF5 stores them (C order: the last one varies fastest).
    public let shape: [Int]
    public let elementType: HDF5ElementType

    init(opening name: String, in parent: HDF5Handle, path: String, file: HDF5File) throws {
        self.path = path
        self.file = file
        (handle, shape, elementType) = try HDF5Library.call {
            guard H5Lexists(parent.id, name, HDF5ID.defaultList) > 0 else { throw HDF5Error.missing(path: path) }
            guard let handle = HDF5Handle(H5Dopen2(parent.id, name, HDF5ID.defaultList), close: H5Dclose),
                  let space = HDF5Handle(H5Dget_space(handle.id), close: H5Sclose),
                  let type = HDF5Handle(H5Dget_type(handle.id), close: H5Tclose)
            else { throw HDF5Error.cannotOpen(path: path) }
            let rank = Int(H5Sget_simple_extent_ndims(space.id))
            guard rank >= 0 else { throw HDF5Error.readFailed(path: path) }
            var dims = [hsize_t](repeating: 0, count: rank)
            H5Sget_simple_extent_dims(space.id, &dims, nil)
            return (handle, dims.map { Int($0) }, HDF5ElementType(type.id))
        }
    }

    /// Number of values (1 for a scalar dataset).
    public var count: Int { shape.reduce(1, *) }

    /// Reads every value into `array` from `offset` on, converted to `T` by HDF5 (byte order,
    /// Float64 → Float32…). One HDF5 call, no temporary copy.
    public func read<T: HDF5Scalar>(into array: SharedArray<T>, at offset: Int = 0) throws {
        let available = array.count - offset
        guard offset >= 0, count <= available else {
            throw HDF5Error.tooSmall(path: path, needed: count, available: max(available, 0))
        }
        try HDF5Library.call {
            guard H5Dread(handle.id, T.memoryType, HDF5ID.all, HDF5ID.all, HDF5ID.defaultList, array.pointer + offset) >= 0 else {
                throw HDF5Error.readFailed(path: path)
            }
        }
    }

    /// Reads every value into a new shared array.
    public func read<T: HDF5Scalar>(as type: T.Type = T.self) throws -> SharedArray<T> {
        let array = SharedArray<T>(count: count)
        try read(into: array)
        return array
    }

    /// Where the values lie in the file, if they're stored in one piece without compression:
    /// `offset` and `byteCount` in the file, values in `elementType`'s layout. Nil otherwise
    /// (chunked or filtered data, or not written yet). Lets a reader map the file and convert in
    /// parallel without going through HDF5's lock (DESIGN.md §7).
    public func storedBytes() throws -> (offset: Int, byteCount: Int)? {
        try HDF5Library.call {
            guard let plist = HDF5Handle(H5Dget_create_plist(handle.id), close: H5Pclose) else { return nil }
            guard H5Pget_layout(plist.id) == H5D_CONTIGUOUS, H5Pget_nfilters(plist.id) == 0 else { return nil }
            let offset = H5Dget_offset(handle.id)
            guard offset != HADDR_UNDEF else { return nil }
            return (Int(offset), Int(H5Dget_storage_size(handle.id)))
        }
    }
}

// MARK: - Attributes

extension HDF5Object {
    public func hasAttribute(_ name: String) throws -> Bool {
        try HDF5Library.call { H5Aexists(handle.id, name) > 0 }
    }

    /// A fixed-length string attribute (CGNS "name", "label", "type"), without the padding.
    public func stringAttribute(_ name: String) throws -> String {
        try HDF5Library.call {
            let attribute = try openAttribute(name)
            guard let type = HDF5Handle(H5Aget_type(attribute.id), close: H5Tclose),
                  case .string(let size) = HDF5ElementType(type.id)
            else { throw HDF5Error.wrongType(path: attributePath(name)) }
            var bytes = [UInt8](repeating: 0, count: size)
            guard H5Aread(attribute.id, type.id, &bytes) >= 0 else { throw HDF5Error.readFailed(path: attributePath(name)) }
            let end = bytes.firstIndex(of: 0) ?? bytes.count
            return String(decoding: bytes[..<end], as: UTF8.self).trimmingCharacters(in: .whitespaces)
        }
    }

    /// A numeric attribute, converted to `T`.
    public func attribute<T: HDF5Scalar>(_ name: String, as type: T.Type = T.self) throws -> [T] {
        try HDF5Library.call {
            let attribute = try openAttribute(name)
            guard let space = HDF5Handle(H5Aget_space(attribute.id), close: H5Sclose) else {
                throw HDF5Error.readFailed(path: attributePath(name))
            }
            let count = Int(H5Sget_simple_extent_npoints(space.id))
            guard count >= 0 else { throw HDF5Error.readFailed(path: attributePath(name)) }
            return try [T](unsafeUninitializedCapacity: count) { buffer, initialized in
                guard H5Aread(attribute.id, T.memoryType, buffer.baseAddress) >= 0 else {
                    throw HDF5Error.wrongType(path: attributePath(name))
                }
                initialized = count
            }
        }
    }

    private func openAttribute(_ name: String) throws -> HDF5Handle {
        guard H5Aexists(handle.id, name) > 0 else { throw HDF5Error.missing(path: attributePath(name)) }
        guard let attribute = HDF5Handle(H5Aopen(handle.id, name, HDF5ID.defaultList), close: H5Aclose) else {
            throw HDF5Error.cannotOpen(path: attributePath(name))
        }
        return attribute
    }

    private func attributePath(_ name: String) -> String { path + " @" + name }
}
