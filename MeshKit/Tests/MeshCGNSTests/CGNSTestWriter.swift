@preconcurrency import CHDF5
import Foundation
@testable import MeshHDF5

/// Writes small CGNS files the way the CGNS library lays them out in HDF5: one group per node
/// (creation order tracked) with "name", "label", "type" attributes and its data in " data".
/// Shapes are given in CGNS (Fortran) order and stored reversed, as the CGNS library does.
final class CGNSTestWriter {
    enum Data {
        case none
        case i4([Int32], shape: [Int]? = nil)
        case i8([Int64], shape: [Int]? = nil)
        case r4([Float])
        case r8([Double])
        case c1(String)
    }

    let file: hid_t
    /// Chunked and deflate-compressed data (to test the path through HDF5).
    let compressed: Bool
    private let order: hid_t

    init(url: URL, compressed: Bool = false) {
        file = H5Fcreate(url.path, H5F_ACC_TRUNC, HDF5ID.defaultList, HDF5ID.defaultList)
        precondition(file >= 0)
        self.compressed = compressed
        order = H5Pcreate(H5P_CLS_GROUP_CREATE_ID_g)
        H5Pset_link_creation_order(order, UInt32(H5P_CRT_ORDER_TRACKED | H5P_CRT_ORDER_INDEXED))
        let root = H5Gopen2(file, "/", HDF5ID.defaultList)
        attributes(root, name: "HDF5 MotherNode", label: "Root Node of HDF5 File", type: "MT")
        H5Gclose(root)
    }

    func close() {
        H5Pclose(order)
        H5Fclose(file)
    }

    /// The root group (close with H5Gclose).
    var root: hid_t { H5Gopen2(file, "/", HDF5ID.defaultList) }

    @discardableResult
    func node(_ parent: hid_t, _ name: String, _ label: String, _ data: Data = .none, close: Bool = true) -> hid_t {
        let group = H5Gcreate2(parent, name, HDF5ID.defaultList, order, HDF5ID.defaultList)
        precondition(group >= 0)
        let type: String
        switch data {
        case .none: type = "MT"
        case .i4(let values, let shape): type = "I4"; write(group, values, shape ?? [values.count], H5T_STD_I32LE_g, H5T_NATIVE_INT_g)
        case .i8(let values, let shape): type = "I8"; write(group, values, shape ?? [values.count], H5T_STD_I64LE_g, H5T_NATIVE_LLONG_g)
        case .r4(let values): type = "R4"; write(group, values, [values.count], H5T_IEEE_F32LE_g, H5T_NATIVE_FLOAT_g)
        case .r8(let values): type = "R8"; write(group, values, [values.count], H5T_IEEE_F64LE_g, H5T_NATIVE_DOUBLE_g)
        case .c1(let text): type = "C1"; write(group, Array(text.utf8).map { Int8(bitPattern: $0) }, [text.utf8.count], H5T_NATIVE_SCHAR_g, H5T_NATIVE_SCHAR_g)
        }
        attributes(group, name: name, label: label, type: type)
        if close {
            H5Gclose(group)
            return -1
        }
        return group
    }

    private func attributes(_ group: hid_t, name: String, label: String, type: String) {
        for (key, value, size) in [("name", name, 33), ("label", label, 33), ("type", type, 3)] {
            let stringType = H5Tcopy(H5T_C_S1_g)
            H5Tset_size(stringType, size)
            let space = H5Screate(H5S_SCALAR)
            let attribute = H5Acreate2(group, key, stringType, space, HDF5ID.defaultList, HDF5ID.defaultList)
            var bytes = [UInt8](repeating: 0, count: size)
            bytes.replaceSubrange(0..<min(value.utf8.count, size - 1), with: value.utf8.prefix(size - 1))
            H5Awrite(attribute, stringType, bytes)
            H5Aclose(attribute); H5Sclose(space); H5Tclose(stringType)
        }
    }

    private func write<T>(_ group: hid_t, _ values: [T], _ shape: [Int], _ fileType: hid_t, _ memoryType: hid_t) {
        var dims = shape.reversed().map { hsize_t($0) } // CGNS order → HDF5 order
        let space = H5Screate_simple(Int32(dims.count), &dims, nil)
        var creation = HDF5ID.defaultList
        if compressed && !values.isEmpty {
            creation = H5Pcreate(H5P_CLS_DATASET_CREATE_ID_g)
            var chunk = dims.map { max(1, $0) }
            H5Pset_chunk(creation, Int32(chunk.count), &chunk)
            H5Pset_deflate(creation, 4)
        }
        let dataset = H5Dcreate2(group, " data", fileType, space, HDF5ID.defaultList, creation, HDF5ID.defaultList)
        precondition(dataset >= 0)
        values.withUnsafeBytes { _ = H5Dwrite(dataset, memoryType, HDF5ID.all, HDF5ID.all, HDF5ID.defaultList, $0.baseAddress) }
        if creation != HDF5ID.defaultList { H5Pclose(creation) }
        H5Dclose(dataset); H5Sclose(space)
    }

    // MARK: - CGNS pieces

    func base(_ name: String = "Base", cellDimension: Int32 = 3) -> hid_t {
        let root = self.root
        defer { H5Gclose(root) }
        return node(root, name, "CGNSBase_t", .i4([cellDimension, 3]), close: false)
    }

    /// An unstructured zone with its coordinates.
    func zone(_ base: hid_t, _ name: String, nodes: [SIMD3<Double>], cells: Int, single: Bool = false) -> hid_t {
        let zone = node(base, name, "Zone_t", .i4([Int32(nodes.count), Int32(cells), 0], shape: [1, 3]), close: false)
        node(zone, "ZoneType", "ZoneType_t", .c1("Unstructured"))
        let grid = node(zone, "GridCoordinates", "GridCoordinates_t", close: false)
        for (axis, k) in [("X", 0), ("Y", 1), ("Z", 2)] {
            node(grid, "Coordinate" + axis, "DataArray_t", single ? .r4(nodes.map { Float($0[k]) }) : .r8(nodes.map { $0[k] }))
        }
        H5Gclose(grid)
        return zone
    }

    func section(_ zone: hid_t, _ name: String, type: Int32, range: ClosedRange<Int>, connectivity: [Int32],
                 offsets: [Int32]? = nil, parents: [Int32]? = nil) {
        let section = node(zone, name, "Elements_t", .i4([type, 0]), close: false)
        node(section, "ElementRange", "IndexRange_t", .i4([Int32(range.lowerBound), Int32(range.upperBound)]))
        if let offsets { node(section, "ElementStartOffset", "DataArray_t", .i4(offsets)) }
        node(section, "ElementConnectivity", "DataArray_t", .i4(connectivity))
        if let parents { node(section, "ParentElements", "DataArray_t", .i4(parents, shape: [parents.count / 2, 2])) }
        H5Gclose(section)
    }

    /// A boundary condition on elements (FaceCenter) or on nodes (Vertex), as a list or a range.
    func boundaryCondition(_ zoneBC: hid_t, _ name: String, location: String, list: [Int32]? = nil, range: ClosedRange<Int>? = nil) {
        let bc = node(zoneBC, name, "BC_t", .c1("BCWall"), close: false)
        node(bc, "GridLocation", "GridLocation_t", .c1(location))
        if let list { node(bc, "PointList", "IndexArray_t", .i4(list, shape: [1, list.count])) }
        if let range { node(bc, "PointRange", "IndexRange_t", .i4([Int32(range.lowerBound), Int32(range.upperBound)], shape: [1, 2])) }
        H5Gclose(bc)
    }
}
