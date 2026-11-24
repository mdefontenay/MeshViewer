import Foundation
import MeshCore
import MeshRender
import simd

/// One section of the Section tab (DESIGN.md §8.6): its name, on or off, and its plane.
struct SectionItem: Identifiable, Equatable {
    /// Unique in the window, never reused (Undo brings deleted ones back with theirs).
    let id: Int
    var name: String
    var isOn: Bool
    var state: SectionState
}

/// A section as remembered for a file (`ViewerSettings.sections(forFile:)`), in file coordinates:
/// the model's center can differ between reads (STEP levels).
struct StoredSection: Codable, Equatable {
    var name: String
    var isOn: Bool
    var slot: Int
    var normal: [Double]
    /// Along the normal, file coordinates.
    var offset: Double
    var origin: [Double]
    var fillsCut: Bool
    var showsPlane: Bool
    /// The color the user chose (sRGB); nil: the slot's.
    var color: [Double]?

    init(_ item: SectionItem, modelOrigin: SIMD3<Double>) {
        color = item.state.customColor.map { [$0.x, $0.y, $0.z] }
        let plane = item.state.plane
        name = item.name
        isOn = item.isOn
        slot = item.state.slot
        normal = [plane.normal.x, plane.normal.y, plane.normal.z]
        offset = plane.offset + simd_dot(plane.normal, modelOrigin)
        let origin = item.state.origin + modelOrigin
        self.origin = [origin.x, origin.y, origin.z]
        fillsCut = item.state.fillsCut
        showsPlane = item.state.showsPlane
    }

    /// Back to a section of a model (positions relative to `modelOrigin`); nil if damaged.
    func item(id: Int, modelOrigin: SIMD3<Double>) -> SectionItem? {
        guard normal.count == 3, origin.count == 3, (0..<SectionState.limit).contains(slot) else { return nil }
        let n = SIMD3(normal[0], normal[1], normal[2])
        guard simd_length(n) > 1e-12, offset.isFinite else { return nil }
        let unit = simd_normalize(n)
        let plane = SectionPlane(normal: unit, offset: offset - simd_dot(unit, modelOrigin))
        let point = SIMD3(origin[0], origin[1], origin[2]) - modelOrigin
        var state = SectionState(plane: plane, origin: point, fillsCut: fillsCut, showsPlane: showsPlane, slot: slot)
        if let color, color.count == 3 { state.customColor = SIMD3(color[0], color[1], color[2]) }
        return SectionItem(id: id, name: name, isOn: isOn, state: state)
    }
}

extension ViewerSettings {
    private static let sectionsKey = "SectionsByFile"

    /// The sections last shown for a file, by path; nil if it never had any.
    static func sections(forFile path: String) -> [StoredSection]? {
        guard let data = store.dictionary(forKey: sectionsKey)?[path] as? Data else { return nil }
        return try? JSONDecoder().decode([StoredSection].self, from: data)
    }

    static func setSections(_ sections: [StoredSection], forFile path: String) {
        var stored = store.dictionary(forKey: sectionsKey) ?? [:]
        stored[path] = try? JSONEncoder().encode(sections)
        store.set(stored, forKey: sectionsKey)
    }
}
