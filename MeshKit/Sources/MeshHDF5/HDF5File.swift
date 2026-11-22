import CHDF5
import Foundation

/// An HDF5 file opened read-only. Groups and datasets opened from it keep it open.
public final class HDF5File: Sendable {
    public let url: URL
    let handle: HDF5Handle

    public init(url: URL) throws {
        self.url = url
        let path = url.path
        handle = try HDF5Library.call {
            guard H5Fis_accessible(path, HDF5ID.defaultList) > 0 else {
                throw FileManager.default.isReadableFile(atPath: path)
                    ? HDF5Error.notHDF5(path: url.lastPathComponent) : HDF5Error.cannotOpen(path: url.lastPathComponent)
            }
            guard let handle = HDF5Handle(H5Fopen(path, H5F_ACC_RDONLY, HDF5ID.defaultList), close: H5Fclose) else {
                throw HDF5Error.cannotOpen(path: url.lastPathComponent)
            }
            return handle
        }
    }

    /// The root group, "/".
    public func root() throws -> HDF5Group {
        try HDF5Group(opening: "/", in: handle, path: "/", file: self)
    }
}

/// Something with attributes: a group or a dataset.
public protocol HDF5Object: Sendable {
    /// Path in the file, for messages.
    var path: String { get }
    var handle: HDF5Handle { get }
}

/// A group: the CGNS tree is made of them (one per CGNS node, its data in a " data" dataset).
public final class HDF5Group: HDF5Object {
    public let path: String
    public let handle: HDF5Handle
    let file: HDF5File

    init(opening name: String, in parent: HDF5Handle, path: String, file: HDF5File) throws {
        self.path = path
        self.file = file
        handle = try HDF5Library.call {
            guard H5Lexists(parent.id, name, HDF5ID.defaultList) > 0 || name == "/" else { throw HDF5Error.missing(path: path) }
            guard let handle = HDF5Handle(H5Gopen2(parent.id, name, HDF5ID.defaultList), close: H5Gclose) else {
                throw HDF5Error.cannotOpen(path: path)
            }
            return handle
        }
    }

    /// The names of the links in this group (groups and datasets), in creation order when the file
    /// tracks it (CGNS files do), else by name.
    public func childNames() throws -> [String] {
        try HDF5Library.call {
            final class Names { var list: [String] = [] }
            let names = Names()
            let callback: H5L_iterate2_t = { _, name, _, context in
                guard let name, let context else { return -1 }
                Unmanaged<Names>.fromOpaque(context).takeUnretainedValue().list.append(String(cString: name))
                return 0
            }
            let context = Unmanaged.passUnretained(names).toOpaque()
            for index in [H5_INDEX_CRT_ORDER, H5_INDEX_NAME] {
                names.list.removeAll()
                var position: hsize_t = 0
                if H5Literate2(handle.id, index, H5_ITER_INC, &position, callback, context) >= 0 {
                    return names.list
                }
            }
            throw HDF5Error.readFailed(path: path)
        }
    }

    public func contains(_ name: String) throws -> Bool {
        try HDF5Library.call { H5Lexists(handle.id, name, HDF5ID.defaultList) > 0 }
    }

    public func group(_ name: String) throws -> HDF5Group {
        try HDF5Group(opening: name, in: handle, path: childPath(name), file: file)
    }

    public func dataset(_ name: String) throws -> HDF5Dataset {
        try HDF5Dataset(opening: name, in: handle, path: childPath(name), file: file)
    }

    private func childPath(_ name: String) -> String {
        path.hasSuffix("/") ? path + name : path + "/" + name
    }
}
