import Foundation
import MeshCAD
import MeshCore
import Observation
import simd

/// The Measure tab's material block (DESIGN.md §8.7): the exact volume, center of mass and inertia
/// of the selected STEP parts (OpenCASCADE, for a density of 1, kept per part in the file's own
/// numbers), which `MaterialReport` turns into the tables with the file's materials and the
/// window's units. Nothing is computed until the section is open; the rest of the model's parts
/// follow in the background, for the share of the model's mass.
@MainActor @Observable
final class PartMaterialController {
    var sortKey = MaterialReport.SortKey.mass
    var ascending = false
    /// Exact properties by part, as they arrive.
    private(set) var properties: [Int: PartMassProperties] = [:]
    /// Parts that can't be weighed (loose faces, an open shell).
    private(set) var cannotWeigh: Set<Int> = []
    private(set) var isWorking = false
    /// The model's other parts are being weighed, for the share of its mass.
    private(set) var isWeighingModel = false
    /// The center of mass shown in the 3D view, in file coordinates.
    private(set) var marker: SIMD3<Double>?
    /// The row clicked in the parts table: lit in the 3D view.
    private(set) var focusedPart: Int?
    /// The window's length unit, and with it mass, density and inertia.
    var units = MassUnits(display: LengthDisplay())

    /// The file's materials and the parts' geometry; nil for other file types.
    @ObservationIgnored private(set) var extras: CADExtras?
    @ObservationIgnored private var file: CADFile?
    @ObservationIgnored private var model: MeshModel?
    /// Draws or removes the marker (file coordinates).
    @ObservationIgnored var onMarker: ((SIMD3<Double>?) -> Void)?
    /// Lights a part in the 3D view (nil: none).
    @ObservationIgnored var onFocus: ((Int?) -> Void)?

    /// STEP only: other file types gray the section out.
    var isAvailable: Bool { file != nil && model?.cad != nil }

    func load(model: MeshModel, file: CADFile?) {
        self.model = model
        self.file = model.cad == nil ? nil : file
        extras = model.cad?.extras
        properties = [:]
        cannotWeigh = []
        isWorking = false
        isWeighingModel = false
        focusedPart = nil
        hideCenter()
    }

    /// Density of the part's material, kg/m³; nil when the file gives it none.
    func density(ofPart part: Int) -> Double? { extras?.material(ofPart: part)?.density }

    /// kg of every part with a material, once they're all weighed; nil until then.
    var modelMass: Double? {
        guard let extras, !isWeighingModel else { return nil }
        let withMaterial = extras.parts.indices.filter { extras.parts[$0].material != nil }
        guard !withMaterial.isEmpty, withMaterial.allSatisfy({ properties[$0] != nil || cannotWeigh.contains($0) }) else { return nil }
        let weighed = withMaterial.compactMap { id in properties[id].map { (part: id, properties: $0, density: density(ofPart: id)) } }
        return CombinedMass.combine(weighed, units: units).mass
    }

    /// Works out the parts not known yet, one after the other (the task is cancelled when the
    /// selection changes), then the model's other parts that have a material.
    func compute(_ parts: [Int]) async {
        guard !parts.isEmpty else { return }
        isWorking = true
        await weigh(parts)
        isWorking = false
        guard !Task.isCancelled, let extras else { return }
        isWeighingModel = true
        await weigh(extras.parts.indices.filter { extras.parts[$0].material != nil })
        isWeighingModel = false
    }

    private func weigh(_ parts: [Int]) async {
        guard let file, let model else { return }
        for part in parts where properties[part] == nil && !cannotWeigh.contains(part) {
            let found: PartMassProperties?
            do { found = try await file.massProperties(ofPart: part, model: model) } catch { return }
            if let found { properties[part] = found } else { cannotWeigh.insert(part) }
        }
    }

    /// The tables for these parts.
    func report(for ids: [Int], parts: PartsController) -> MaterialReport? {
        guard let model, isAvailable, !ids.isEmpty else { return nil }
        let inputs = ids.map { id in
            MaterialReport.Input(id: id, name: parts.name(of: id), path: parts.catalog.assemblyPath(ofPart: id),
                                 partNumber: extras?.parts[id].partNumber ?? "", material: extras?.material(ofPart: id),
                                 properties: properties[id], area: parts.area(of: id),
                                 isSolid: !cannotWeigh.contains(id))
        }
        var box = model.bounds(ofParts: ids)
        if !box.isEmpty { box = BoundingBox(min: box.min + model.origin, max: box.max + model.origin) }
        return MaterialReport.make(inputs, units: units, bounds: box, modelMass: modelMass)
    }

    func showCenter(_ center: SIMD3<Double>) {
        marker = center
        onMarker?(center)
    }

    func hideCenter() {
        guard marker != nil else { return }
        marker = nil
        onMarker?(nil)
    }

    /// A click on a parts-table row lights that part in the 3D view; a second click puts it out.
    func focus(_ part: Int?) {
        focusedPart = part == focusedPart ? nil : part
        onFocus?(focusedPart)
    }

    func clearFocus() {
        guard focusedPart != nil else { return }
        focusedPart = nil
        onFocus?(nil)
    }

    /// Clicking a column heading: that key, largest first for mass and share, A first for the
    /// rest; again, the other way.
    func sort(by key: MaterialReport.SortKey) {
        if sortKey == key {
            ascending.toggle()
        } else {
            sortKey = key
            ascending = key != .mass && key != .share
        }
    }
}
