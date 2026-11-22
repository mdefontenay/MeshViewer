@preconcurrency import CHDF5
import Foundation
import MeshCore
import Testing
@testable import MeshHDF5

/// A tiny HDF5 file shaped like CGNS, written with the C API, read back through MeshHDF5.
struct HDF5Tests {
    static let directory: URL = {
        let url = FileManager.default.temporaryDirectory.appending(path: "MeshHDF5Tests-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static let coordinates: [Double] = [0, 1.5, -2.25, 3, 4.125, 5e6]
    static let chunked: [Double] = (0..<1000).map { Double($0) * 0.5 }

    /// /Base (CGNS-like attributes, I4 " data" [2, 3]), with children "Zeta" then "Alpha"
    /// (creation order tracked) and, in Zeta, a contiguous " data" and a compressed "chunked".
    static let file: URL = {
        let url = directory.appending(path: "tiny.h5")
        let fileID = H5Fcreate(url.path, H5F_ACC_TRUNC, HDF5ID.defaultList, HDF5ID.defaultList)
        precondition(fileID >= 0)
        defer { H5Fclose(fileID) }
        let order = H5Pcreate(H5P_CLS_GROUP_CREATE_ID_g)
        H5Pset_link_creation_order(order, UInt32(H5P_CRT_ORDER_TRACKED | H5P_CRT_ORDER_INDEXED))
        defer { H5Pclose(order) }

        let base = H5Gcreate2(fileID, "Base", HDF5ID.defaultList, order, HDF5ID.defaultList)
        defer { H5Gclose(base) }
        writeString(base, "name", "Base")
        writeString(base, "label", "CGNSBase_t")
        writeString(base, "type", "I4")
        writeInts(base, "version", [3, 4])
        write(base, " data", [2, 3], H5T_STD_I32BE_g, H5T_NATIVE_INT_g, [Int32(1), 2, 3, 4, 5, 6])

        let zeta = H5Gcreate2(base, "Zeta", HDF5ID.defaultList, order, HDF5ID.defaultList)
        H5Gclose(H5Gcreate2(base, "Alpha", HDF5ID.defaultList, order, HDF5ID.defaultList))
        defer { H5Gclose(zeta) }
        write(zeta, " data", [2, 3], H5T_IEEE_F64LE_g, H5T_NATIVE_DOUBLE_g, coordinates)

        let chunking = H5Pcreate(H5P_CLS_DATASET_CREATE_ID_g)
        var chunk: [hsize_t] = [100]
        H5Pset_chunk(chunking, 1, &chunk)
        H5Pset_deflate(chunking, 6)
        defer { H5Pclose(chunking) }
        write(zeta, "chunked", [chunked.count], H5T_IEEE_F64LE_g, H5T_NATIVE_DOUBLE_g, chunked, creation: chunking)
        return url
    }()

    private static func writeString(_ object: hid_t, _ name: String, _ value: String) {
        let type = H5Tcopy(H5T_C_S1_g)
        H5Tset_size(type, 33)
        let space = H5Screate(H5S_SCALAR)
        let attribute = H5Acreate2(object, name, type, space, HDF5ID.defaultList, HDF5ID.defaultList)
        var bytes = [UInt8](repeating: 0, count: 33)
        bytes.replaceSubrange(0..<value.utf8.count, with: value.utf8)
        H5Awrite(attribute, type, bytes)
        H5Aclose(attribute); H5Sclose(space); H5Tclose(type)
    }

    private static func writeInts(_ object: hid_t, _ name: String, _ values: [Int32]) {
        var dims = [hsize_t(values.count)]
        let space = H5Screate_simple(1, &dims, nil)
        let attribute = H5Acreate2(object, name, H5T_STD_I32LE_g, space, HDF5ID.defaultList, HDF5ID.defaultList)
        H5Awrite(attribute, H5T_NATIVE_INT_g, values)
        H5Aclose(attribute); H5Sclose(space)
    }

    private static func write<T>(_ group: hid_t, _ name: String, _ shape: [Int], _ fileType: hid_t, _ memoryType: hid_t,
                                 _ values: [T], creation: hid_t = HDF5ID.defaultList) {
        var dims = shape.map { hsize_t($0) }
        let space = H5Screate_simple(Int32(dims.count), &dims, nil)
        let dataset = H5Dcreate2(group, name, fileType, space, HDF5ID.defaultList, creation, HDF5ID.defaultList)
        precondition(dataset >= 0)
        values.withUnsafeBytes { _ = H5Dwrite(dataset, memoryType, HDF5ID.all, HDF5ID.all, HDF5ID.defaultList, $0.baseAddress) }
        H5Dclose(dataset); H5Sclose(space)
    }

    // MARK: - Reading

    @Test func walksGroupsInCreationOrder() throws {
        let root = try HDF5File(url: Self.file).root()
        #expect(try root.childNames() == ["Base"])
        let base = try root.group("Base")
        #expect(base.path == "/Base")
        #expect(try base.childNames() == [" data", "Zeta", "Alpha"])
        #expect(try base.contains("Zeta") && !base.contains("Beta"))
        #expect(try base.group("Zeta").path == "/Base/Zeta")
    }

    @Test func readsAttributes() throws {
        let base = try HDF5File(url: Self.file).root().group("Base")
        #expect(try base.stringAttribute("name") == "Base")
        #expect(try base.stringAttribute("label") == "CGNSBase_t")
        #expect(try base.stringAttribute("type") == "I4")
        #expect(try base.attribute("version", as: Int32.self) == [3, 4])
        #expect(try base.attribute("version", as: Double.self) == [3, 4])
        #expect(try !base.hasAttribute("missing"))
        #expect(throws: HDF5Error.missing(path: "/Base @missing")) { try base.stringAttribute("missing") }
        #expect(throws: HDF5Error.wrongType(path: "/Base @version")) { try base.stringAttribute("version") }
    }

    @Test func readsDataIntoSharedArrays() throws {
        let base = try HDF5File(url: Self.file).root().group("Base")
        let ints = try base.dataset(" data")
        #expect(ints.shape == [2, 3])
        #expect(ints.elementType == .integer(bytes: 4, signed: true, bigEndian: true))
        #expect(try ints.read(as: Int32.self).array == [1, 2, 3, 4, 5, 6]) // big-endian in the file

        let zeta = try base.group("Zeta")
        let data = try zeta.dataset(" data")
        #expect(data.elementType == .float(bytes: 8, bigEndian: false))
        #expect(try data.read(as: Double.self).array == Self.coordinates)
        // Converted by HDF5 while reading: Float64 → Float32, at an offset in a larger array.
        let floats = SharedArray<Float>(count: 8)
        try data.read(into: floats, at: 2)
        #expect(Array(floats.array[2...]) == Self.coordinates.map { Float($0) })
        #expect(throws: HDF5Error.tooSmall(path: "/Base/Zeta/ data", needed: 6, available: 5)) {
            try data.read(into: floats, at: 3)
        }
        // Deflate-compressed chunks: zlib is linked.
        #expect(try zeta.dataset("chunked").read(as: Double.self).array == Self.chunked)
    }

    @Test func contiguousDataCanBeReadWithoutHDF5() throws {
        let zeta = try HDF5File(url: Self.file).root().group("Base").group("Zeta")
        let place = try #require(try zeta.dataset(" data").storedBytes())
        #expect(place.byteCount == Self.coordinates.count * 8)
        let mapped = try MappedFile(url: Self.file)
        let values = (0..<Self.coordinates.count).map {
            Double(bitPattern: UnsafeRawPointer(mapped.base).loadUnaligned(fromByteOffset: place.offset + $0 * 8, as: UInt64.self).littleEndian)
        }
        #expect(values == Self.coordinates)
        #expect(try zeta.dataset("chunked").storedBytes() == nil) // compressed: HDF5 has to read it
    }

    @Test func manyTasksAtOnce() async throws {
        let file = try HDF5File(url: Self.file)
        let sums = try await withThrowingTaskGroup(of: Double.self) { group in
            for _ in 0..<16 {
                group.addTask {
                    let zeta = try file.root().group("Base").group("Zeta")
                    return try zeta.dataset("chunked").read(as: Double.self).array.reduce(0, +)
                }
            }
            return try await group.reduce(into: [Double]()) { $0.append($1) }
        }
        #expect(sums == [Double](repeating: Self.chunked.reduce(0, +), count: 16))
    }

    // MARK: - Errors

    @Test func notAnHDF5File() throws {
        let url = Self.directory.appending(path: "not.h5")
        try Data("hello".utf8).write(to: url)
        #expect(throws: HDF5Error.notHDF5(path: "not.h5")) { try HDF5File(url: url) }
        #expect(throws: HDF5Error.cannotOpen(path: "absent.h5")) {
            try HDF5File(url: Self.directory.appending(path: "absent.h5"))
        }
        let root = try HDF5File(url: Self.file).root()
        #expect(throws: HDF5Error.missing(path: "/Nothing")) { try root.group("Nothing") }
    }

    @Test func versionAndLicense() throws {
        #expect(HDF5Library.version == "2.2.0")
        let license = try String(contentsOf: try #require(HDF5Library.licenseURL), encoding: .utf8)
        #expect(license.contains("HDF5"))
    }
}
