import Foundation
import MeshCore
import MeshRender

/// What a contour shows (DESIGN.md §8.12): its field (units: `+Units`), the field menu's names (the
/// file's, derived and geometry fields), the range drawn and the value at a node or triangle.
extension ContourController {
    // MARK: - What a contour shows

    func identity(of item: ContourItem) -> FieldIdentity? { identities[item.variable] }

    /// A field of the field menu: the file's, derived or the mesh's own.
    func offers(variable v: Int) -> Bool {
        variables.contains(v) || derivedFields.contains(v) || geometryFields.contains(v)
    }

    // MARK: - Derived fields and names

    static func variable(of derived: DerivedField) -> Int { -1 - (DerivedField.allCases.firstIndex(of: derived) ?? 0) }

    static func derived(_ variable: Int) -> DerivedField? {
        variable < 0 && -1 - variable < DerivedField.allCases.count ? DerivedField.allCases[-1 - variable] : nil
    }

    static func variable(of geometry: GeometryField) -> Int { -100 - (GeometryField.allCases.firstIndex(of: geometry) ?? 0) }

    static func geometry(_ variable: Int) -> GeometryField? {
        let index = -100 - variable
        return index >= 0 && index < GeometryField.allCases.count ? GeometryField.allCases[index] : nil
    }

    /// Geometry's X, Y, Z (and Deformation once the mesh is found to move), then the quality
    /// measures (meshes) or the parts' (CAD), a separator between them in the menu.
    var geometryCoordinates: [Int] {
        let deformation = Self.variable(of: .deformation)
        let moves = motion?.canMove == true && geometryFields.contains(deformation)
        return geometryFields.filter { Self.geometry($0).map(GeometryField.coordinates.contains) == true } + (moves ? [deformation] : [])
    }
    var geometryQuality: [Int] { geometryFields.filter { Self.geometry($0)?.metric != nil } }
    var geometryParts: [Int] { geometryFields.filter { Self.geometry($0).map(GeometryField.parts.contains) == true } }

    /// A variable as remembered: its file name, "derived:speed" or "geometry:x".
    func variableName(_ v: Int) -> String {
        if let d = Self.derived(v) { return "derived:" + d.rawValue }
        if let g = Self.geometry(v) { return "geometry:" + g.rawValue }
        guard let fields, fields.variableNames.indices.contains(v) else { return "" }
        return fields.variableNames[v]
    }

    func variable(named name: String) -> Int? {
        if name.hasPrefix("derived:") { return DerivedField(rawValue: String(name.dropFirst(8))).map(Self.variable(of:)) }
        if name.hasPrefix("geometry:") { return GeometryField(rawValue: String(name.dropFirst(9))).map(Self.variable(of:)) }
        return fields?.variableNames.firstIndex(of: name)
    }

    /// The file's fields in the menu's sections (Fields, Time Averages, Previous Step), each in the file's order.
    var fieldSections: [(group: FieldGroup, variables: [Int])] {
        let groups = Dictionary(grouping: variables) { identities[$0]?.group ?? .fields }
        return FieldGroup.allCases.compactMap { g in groups[g].map { (g, $0) } }
    }

    /// The field menu's line: "Velocity X (vx)"; derived: "Speed (vx, vy, vz)"; geometry: "X";
    /// unknown names once. Never the unit: it's in the Unit menu.
    func menuTitle(_ v: Int) -> String {
        guard let identity = identities[v] else { return "" }
        if Self.geometry(v) != nil { return identity.name }
        if Self.derived(v) != nil, let inputs = derivedInputs[v] {
            return "\(identity.name) (\(inputs.map { identities[$0]?.fileLabel ?? "" }.joined(separator: ", ")))"
        }
        return identity.kind == nil ? identity.fileLabel : "\(identity.name) (\(identity.fileLabel))"
    }

    /// The field's name, and "… Gradient" when it shows the gradient.
    func fieldTitle(_ item: ContourItem) -> String {
        let name = identity(of: item)?.name ?? ""
        return item.mode == .gradient ? String(localized: "\(name) Gradient") : name
    }

    /// The data a contour colors by, once read (and its gradient computed, and scaled by
    /// another field when its unit says so).
    func data(_ item: ContourItem) -> FieldData? {
        if isAnimating(item) { return animationData(item) } // the step shown
        guard let raw = rawData(item) else { return nil }
        guard let scaling = scaling(item) else { return raw }
        return scalingData(scaling).flatMap { scaledData[scaledKey(item, raw, $0)] }
    }

    /// The field's own values (or gradient), before any scaling by another field.
    func rawData(_ item: ContourItem) -> FieldData? {
        if item.mode == .gradient { return gradients[item.variable] }
        let data = values[item.variable]
        // Fields per cell blur between the cells (not Cell Quality's measures: one color per cell).
        guard let data, data.location == .triangles, Self.geometry(item.variable)?.metric == nil else { return data }
        return smoothed[item.variable]
    }

    /// The range drawn, in the unit shown: the data's (widened if flat), or the one typed. Nil
    /// until the data is read for an automatic range.
    func scale(_ item: ContourItem) -> ContourScale? {
        if !item.autoRange {
            let range = ContourScale.widened(item.low, item.high, log: item.isLog)
            return ContourScale(low: range.lowerBound, high: range.upperBound, isLog: item.isLog)
        }
        let stats: (min: Double, max: Double, minPositive: Double?)?
        if flow(item.id) != nil {
            stats = flowStats(item.id) // a flow's colors: the values along its lines
        } else if isAnimating(item) {
            stats = animationStats(item)
        } else {
            stats = data(item).flatMap(shownStats)
        }
        guard let stats else { return nil }
        let c = conversion(item)
        var a = stats.min * c.a + c.b, b = stats.max * c.a + c.b
        if a > b { swap(&a, &b) }
        let positive = shownMinPositive(stats, c)
        let range = ContourScale.range(min: a, max: b, minPositive: positive, isLog: item.isLog && positive != nil)
        return ContourScale(low: range.lowerBound, high: range.upperBound, isLog: item.isLog && positive != nil)
    }

    /// The data's range over the parts shown (all of them: the data's own); while the range of the
    /// parts shown is computed (in the background), the whole data's.
    private func shownStats(_ data: FieldData) -> (min: Double, max: Double, minPositive: Double?)? {
        let whole = data.min.flatMap { low in data.max.map { (min: low, max: $0, minPositive: data.minPositive) } }
        guard !hiddenParts.isEmpty, let model else { return whole }
        if let cached = visibleRanges[ObjectIdentifier(data)], cached.hidden == hiddenParts { return cached.range ?? whole }
        computeVisibleRange(data, model: model)
        return whole
    }

    private func computeVisibleRange(_ data: FieldData, model: MeshModel) {
        let hidden = hiddenParts
        rangeTask?.cancel()
        rangeTask = Task { [weak self] in
            let range = await Self.visibleRange(data, model: model, hidden: hidden)
            guard let self, !Task.isCancelled, self.model === model else { return }
            visibleRanges[ObjectIdentifier(data)] = (hidden, range)
            apply()
        }
    }

    @concurrent
    private static func visibleRange(_ data: FieldData, model: MeshModel, hidden: Set<Int>) async
        -> (min: Double, max: Double, minPositive: Double?)? {
        data.range(on: model, hidden: hidden)
    }

    private func shownMinPositive(_ stats: (min: Double, max: Double, minPositive: Double?), _ c: (a: Double, b: Double)) -> Double? {
        if c.b == 0 { return stats.minPositive.map { $0 * c.a } }
        let low = stats.min, high = stats.max
        let a = low * c.a + c.b, b = high * c.a + c.b
        return min(a, b) > 0 ? min(a, b) : (max(a, b) > 0 ? max(a, b) * 1e-3 : nil)
    }

    /// Whether the values shown have any above 0 (nil: not read yet).
    func canLog(variable: Int, mode: ContourItem.Mode) -> Bool? {
        let data = mode == .gradient ? gradients[variable] : values[variable]
        guard let data else { return nil }
        return data.minPositive != nil
    }

    /// The value at a node or triangle of the shown contour, in the unit shown (the selection's
    /// details); nil when nothing is shown or it has none.
    func shownValue(node: Int) -> Double? {
        guard let item = shown, let data = data(item), data.location == .nodes, let v = data.value(at: node) else { return nil }
        let c = conversion(item)
        return v * c.a + c.b
    }

    func shownValue(triangle: Int, nodes: [UInt32]) -> Double? {
        guard let item = shown, let data = data(item) else { return nil }
        let c = conversion(item)
        guard data.location == .nodes || data.location == .triangles else { return nil } // CAD fields: not per node or cell
        if data.location == .triangles { return data.value(at: triangle).map { $0 * c.a + c.b } }
        let known = nodes.compactMap { data.value(at: Int($0)) }
        guard !known.isEmpty, known.count == nodes.count else { return nil }
        return known.reduce(0, +) / Double(known.count) * c.a + c.b
    }

}
