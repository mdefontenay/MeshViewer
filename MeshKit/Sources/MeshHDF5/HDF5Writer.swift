// HDF5's type ids are C globals, set once by H5open and never changed after.
@preconcurrency import CHDF5
import Foundation

/// How values are stored in a written dataset (little-endian, as Apple Silicon holds them).
public enum HDF5StoredType: Sendable {
    case char, int32, int64, float32, float64

    var fileType: hid_t {
        switch self {
        case .char: H5T_NATIVE_SCHAR_g
        case .int32: H5T_STD_I32LE_g
        case .int64: H5T_STD_I64LE_g
        case .float32: H5T_IEEE_F32LE_g
        case .float64: H5T_IEEE_F64LE_g
        }
    }

    var memoryType: hid_t {
        switch self {
        case .char: H5T_NATIVE_SCHAR_g
        case .int32: H5T_NATIVE_INT_g
        case .int64: H5T_NATIVE_LLONG_g
        case .float32: H5T_NATIVE_FLOAT_g
        case .float64: H5T_NATIVE_DOUBLE_g
        }
    }

    var size: Int {
        switch self {
        case .char: 1
        case .int32, .float32: 4
        case .int64, .float64: 8
        }
    }
}

/// A new HDF5 file being written (CGNS export, DESIGN.md §8.11): groups (link creation order
/// tracked, as CGNS files do), attributes, and datasets, small ones whole and large ones
/// appended in pieces (one HDF5 call each, under its lock; the pieces are formatted in parallel
/// before). Objects use the HDF5 1.8 format, so older CGNS tools read the file.
public final class HDF5Writer {
    public let url: URL
    private var file: HDF5Handle?
    private let groupCreation: HDF5Handle
    /// The dataset being appended to, its length and how much is written.
    private var open: (dataset: HDF5Handle, type: HDF5StoredType, count: Int, written: Int, path: String)?

    /// Creates the file (replacing one at `url`).
    public init(creating url: URL) throws {
        self.url = url
        let name = url.lastPathComponent
        (file, groupCreation) = try HDF5Library.call {
            guard let fileCreation = HDF5Handle(H5Pcreate(H5P_CLS_FILE_CREATE_ID_g), close: H5Pclose),
                  let access = HDF5Handle(H5Pcreate(H5P_CLS_FILE_ACCESS_ID_g), close: H5Pclose),
                  let groups = HDF5Handle(H5Pcreate(H5P_CLS_GROUP_CREATE_ID_g), close: H5Pclose)
            else { throw HDF5Error.cannotOpen(path: name) }
            let order = UInt32(H5P_CRT_ORDER_TRACKED | H5P_CRT_ORDER_INDEXED)
            H5Pset_link_creation_order(fileCreation.id, order)
            H5Pset_link_creation_order(groups.id, order)
            H5Pset_libver_bounds(access.id, H5F_LIBVER_V18, H5F_LIBVER_V18)
            guard let file = HDF5Handle(H5Fcreate(url.path, UInt32(H5F_ACC_TRUNC), fileCreation.id, access.id), close: H5Fclose) else {
                throw HDF5Error.cannotOpen(path: name)
            }
            return (file, groups)
        }
    }

    /// Writes everything and closes the file.
    public func close() throws {
        try finishArray()
        guard let file else { return }
        try HDF5Library.call {
            guard H5Fflush(file.id, H5F_SCOPE_GLOBAL) >= 0 else { throw HDF5Error.writeFailed(path: url.lastPathComponent) }
        }
        self.file = nil // closed with its last reference
    }

    private var fileID: hid_t {
        get throws {
            guard let file else { throw HDF5Error.writeFailed(path: url.lastPathComponent) }
            return file.id
        }
    }

    /// A new group at `path` ("/Base/Zone"); its parent exists.
    public func createGroup(_ path: String) throws {
        try finishArray()
        let id = try fileID
        try HDF5Library.call {
            guard HDF5Handle(H5Gcreate2(id, path, HDF5ID.defaultList, groupCreation.id, HDF5ID.defaultList), close: H5Gclose) != nil else {
                throw HDF5Error.writeFailed(path: path)
            }
        }
    }

    /// A fixed-length string attribute of `size` bytes, zero-padded (CGNS: "name", "label", "type").
    public func setAttribute(_ name: String, string value: String, size: Int, on path: String) throws {
        var bytes = [UInt8](repeating: 0, count: size)
        let utf8 = Array(value.utf8.prefix(size - 1))
        bytes.replaceSubrange(0..<utf8.count, with: utf8)
        try attribute(name, on: path, dimensions: nil, type: {
            let type = H5Tcopy(H5T_C_S1_g)
            if type >= 0 { H5Tset_size(type, size) }
            return type
        }, write: { H5Awrite($0, $1, bytes) })
    }

    /// A one-value Int32 attribute (CGNS: "flags").
    public func setAttribute(_ name: String, int32 value: Int32, on path: String) throws {
        var value = value
        try attribute(name, on: path, dimensions: [1], type: { H5Tcopy(H5T_STD_I32LE_g) },
                      write: { attribute, _ in H5Awrite(attribute, H5T_NATIVE_INT_g, &value) })
    }

    /// - dimensions: nil for a scalar.
    private func attribute(_ name: String, on path: String, dimensions: [Int]?, type makeType: () -> hid_t,
                           write: (_ attribute: hid_t, _ type: hid_t) -> herr_t) throws {
        let id = try fileID
        let failed = HDF5Error.writeFailed(path: path + " @" + name)
        try HDF5Library.call {
            var dims = (dimensions ?? []).map { hsize_t($0) }
            let space = dimensions == nil ? H5Screate(H5S_SCALAR) : H5Screate_simple(Int32(dims.count), &dims, nil)
            guard let type = HDF5Handle(makeType(), close: H5Tclose),
                  let space = HDF5Handle(space, close: H5Sclose),
                  let attribute = HDF5Handle(H5Acreate_by_name(id, path, name, type.id, space.id, HDF5ID.defaultList,
                                                               HDF5ID.defaultList, HDF5ID.defaultList), close: H5Aclose),
                  write(attribute.id, type.id) >= 0
            else { throw failed }
        }
    }

    // MARK: - Datasets

    /// A dataset written whole. `shape` in HDF5 order (the last dimension varies fastest).
    public func writeDataset(_ path: String, type: HDF5StoredType, shape: [Int], bytes: [UInt8]) throws {
        try beginDataset(path, type: type, shape: shape)
        try append(bytes)
        try finishArray()
    }

    /// A dataset whose values come next through `append`, in order, until the next call.
    public func beginDataset(_ path: String, type: HDF5StoredType, shape: [Int]) throws {
        try finishArray()
        let id = try fileID
        let dataset = try HDF5Library.call {
            var dims = shape.map { hsize_t($0) }
            guard let space = HDF5Handle(H5Screate_simple(Int32(dims.count), &dims, nil), close: H5Sclose),
                  let dataset = HDF5Handle(H5Dcreate2(id, path, type.fileType, space.id, HDF5ID.defaultList,
                                                      HDF5ID.defaultList, HDF5ID.defaultList), close: H5Dclose)
            else { throw HDF5Error.writeFailed(path: path) }
            return dataset
        }
        open = (dataset, type, shape.reduce(1, *), 0, path)
    }

    /// The next values of the dataset begun, as stored in memory (whole values).
    public func append(_ bytes: [UInt8]) throws {
        guard var current = open else { throw HDF5Error.writeFailed(path: url.lastPathComponent) }
        let count = bytes.count / current.type.size
        guard count > 0 else { return }
        guard bytes.count % current.type.size == 0, current.written + count <= current.count else {
            throw HDF5Error.writeFailed(path: current.path)
        }
        try HDF5Library.call {
            var start = hsize_t(current.written), length = hsize_t(count)
            guard let fileSpace = HDF5Handle(H5Dget_space(current.dataset.id), close: H5Sclose),
                  let memory = HDF5Handle(H5Screate_simple(1, &length, nil), close: H5Sclose)
            else { throw HDF5Error.writeFailed(path: current.path) }
            // A dataset of rank 1 is selected as is; others (small, written whole) take everything.
            let rank = H5Sget_simple_extent_ndims(fileSpace.id)
            let target = rank == 1 ? fileSpace.id : HDF5ID.all
            if rank == 1 {
                guard H5Sselect_hyperslab(fileSpace.id, H5S_SELECT_SET, &start, nil, &length, nil) >= 0 else {
                    throw HDF5Error.writeFailed(path: current.path)
                }
            } else if count != current.count {
                throw HDF5Error.writeFailed(path: current.path)
            }
            let status = bytes.withUnsafeBytes {
                H5Dwrite(current.dataset.id, current.type.memoryType, rank == 1 ? memory.id : HDF5ID.all, target,
                         HDF5ID.defaultList, $0.baseAddress)
            }
            guard status >= 0 else { throw HDF5Error.writeFailed(path: current.path) }
        }
        current.written += count
        open = current
    }

    /// Closes the dataset begun; it must be complete.
    private func finishArray() throws {
        guard let current = open else { return }
        open = nil
        guard current.written == current.count else { throw HDF5Error.writeFailed(path: current.path) }
    }
}
