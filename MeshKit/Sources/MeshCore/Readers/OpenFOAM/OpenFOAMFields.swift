import Foundation
import Synchronization

/// The fields of an OpenFOAM case (DESIGN.md §5.10): at open only the shown time step's files
/// are listed (their headers say scalar, vector, tensor; at cells or points); a contour reads one
/// file of one time step (every piece of a decomposed case) and lays it on the drawn surface:
/// 3D, each triangle takes its boundary face's value from `boundaryField` where the patch gives
/// one, else its cell's; 2D, its cell's; point fields go through the drawn node → point map.
/// Vectors are offered as components and magnitude ("U_x", "|U|": Velocity X, Velocity Magnitude).
final class OpenFOAMFieldSource: FieldReader {
    struct Variable: Sendable, Equatable {
        /// The field file ("U").
        let file: String
        /// The component, or -1 for the magnitude.
        let component: Int
        let atPoints: Bool
    }

    struct Piece: Sendable {
        let directory: URL
        let cellCount: Int
        let pointCount: Int
        let patches: [FoamPatch]
    }

    let pieces: [Piece]
    let variables: [Variable]
    let surface: FoamSurface
    /// "fluid/": a region's files in each time folder; "" for a case with one mesh.
    let regionPrefix: String
    /// The last file read, all its components: switching from U_x to U_y doesn't read U again.
    private let last = Mutex<(step: Int, file: String, raw: Raw)?>(nil) // by step id

    /// A field file's values with every component: per cell or point (pieces one after the
    /// other), and per drawn boundary face where the patch gives a value (NaN elsewhere).
    struct Raw: Sendable {
        let components: Int
        let atPoints: Bool
        let values: SharedArray<Float>
        let faces: SharedArray<Float>?
    }

    init(pieces: [Piece], variables: [Variable], surface: FoamSurface, regionPrefix: String = "") {
        self.pieces = pieces
        self.variables = variables
        self.surface = surface
        self.regionPrefix = regionPrefix
    }

    var cellTotal: Int { pieces.reduce(0) { $0 + $1.cellCount } }
    var pointTotal: Int { pieces.reduce(0) { $0 + $1.pointCount } }

    // MARK: - Listing (at open)

    /// What a field file offers, from its header: its variables (scalars by name, vectors as
    /// components and magnitude, tensors by component) and the unit its `dimensions` give ("" for
    /// none or ones the unit system doesn't know; nil: no dimensions). Nil for files a contour
    /// can't show: face fields (`surfaceScalarField`: phi), dictionaries, anything not OpenFOAM's.
    static func describe(_ name: String, in directory: URL, timeName: String)
        -> (variables: [(name: String, variable: Variable)], unit: String?)? {
        guard let file = try? FoamFile.open(directory.appending(path: name), displayName: "\(timeName)/\(name)", headerOnly: true),
              let (kind, atPoints) = kind(of: file.className) else { return nil }
        let unit = FoamField.dimensions(file).map { FoamField.unitText($0) ?? "" }
        // The unit also goes into the name where the catalog's default would be wrong:
        // incompressible solvers' p, pMean, wallShearStress are per unit density (Lessons §2).
        func tagged(_ name: String) -> String {
            guard let unit, !unit.isEmpty else { return name }
            let plain = FieldCatalog.identify(name), written = FieldCatalog.identify("\(name) [\(unit)]")
            return written.units != plain.units && (plain.kind == nil || written.kind != nil) ? "\(name) [\(unit)]" : name
        }
        var out: [(String, Variable)] = []
        switch kind {
        case 1:
            out.append((tagged(name), Variable(file: name, component: 0, atPoints: atPoints)))
        case 3:
            for (c, axis) in ["x", "y", "z"].enumerated() {
                out.append((tagged("\(name)_\(axis)"), Variable(file: name, component: c, atPoints: atPoints)))
            }
            out.append((tagged("|\(name)|"), Variable(file: name, component: -1, atPoints: atPoints)))
        default:
            let suffixes = kind == 6 ? ["xx", "xy", "xz", "yy", "yz", "zz"]
                : ["xx", "xy", "xz", "yx", "yy", "yz", "zx", "zy", "zz"]
            for (c, suffix) in suffixes.enumerated() {
                out.append((tagged("\(name)_\(suffix)"), Variable(file: name, component: c, atPoints: atPoints)))
            }
        }
        return (out, unit)
    }

    /// Components of a field class ("volVectorField": 3), and whether it's per point; nil for
    /// fields a contour can't show (per face: `surfaceScalarField`).
    static func kind(of className: String) -> (Int, Bool)? {
        let atPoints = className.hasPrefix("point")
        guard atPoints || className.hasPrefix("vol"), className.hasSuffix("Field") else { return nil }
        if className.contains("SymmTensor") { return (6, atPoints) }
        if className.contains("SphericalTensor") || className.contains("Scalar") { return (1, atPoints) }
        if className.contains("Vector") { return (3, atPoints) }
        if className.contains("Tensor") { return (9, atPoints) }
        return nil
    }

    // MARK: - Reading

    /// A step's directory name in every piece ("0.6"): its location's.
    static func timeName(_ step: TimeStep) -> String { step.location.lastPathComponent }

    func read(_ v: Int, at step: TimeStep, model: MeshModel) throws -> FieldData {
        let variable = variables[v]
        let raw = try rawField(variable.file, step: step)
        guard let raw else {
            // Not in this time step: shown missing.
            let count = variable.atPoints ? model.nodeCount : model.triangleCount
            let out = SharedArray<Float>(count: count)
            out.pointer.update(repeating: .nan, count: count)
            return FieldData(location: variable.atPoints ? .nodes : .triangles, values: out)
        }
        let n = raw.components, component = variable.component
        @inline(__always) func pick(_ a: UnsafeMutablePointer<Float>, _ i: Int) -> Float {
            if n == 1 { return component == 0 ? a[i] : .nan }
            if component >= 0 { return component < n ? a[i * n + component] : .nan }
            var sum: Float = 0
            for c in 0..<n { sum += a[i * n + c] * a[i * n + c] }
            return sum.squareRoot()
        }
        let values = raw.values.pointer
        if raw.atPoints {
            let count = model.nodeCount, total = raw.values.count / n
            let out = SharedArray<Float>(count: count)
            let o = SharedPointer(out.pointer), map = surface.nodeMap.pointer
            let ranges = Parallel.ranges(count, minimum: 65_536)
            Parallel.forEach(ranges.count) { r in
                for i in ranges[r] {
                    let p = Int(map[i])
                    o[i] = p < total ? pick(values, p) : .nan
                }
            }
            return FieldData(location: .nodes, values: out)
        }
        let count = model.triangleCount, cells = raw.values.count / n
        let out = SharedArray<Float>(count: count)
        let o = SharedPointer(out.pointer), triangleCells = surface.triangleCells.pointer
        let slots = surface.triangleSlots?.pointer, faces = raw.faces?.pointer, faceCount = (raw.faces?.count ?? 0) / n
        let ranges = Parallel.ranges(count, minimum: 65_536)
        Parallel.forEach(ranges.count) { r in
            for t in ranges[r] {
                if let slots, let faces {
                    let s = Int(slots[t])
                    if s < faceCount {
                        let value = pick(faces, s)
                        if !value.isNaN { o[t] = value; continue }
                    }
                }
                let c = Int(triangleCells[t])
                o[t] = c < cells ? pick(values, c) : .nan
            }
        }
        return FieldData(location: .triangles, values: out)
    }

    /// The file of `step` with every component, from every piece; nil if the step hasn't it.
    func rawField(_ name: String, step: TimeStep) throws -> Raw? {
        if let kept = last.withLock({ $0 }), kept.step == step.id, kept.file == name { return kept.raw }
        let time = Self.timeName(step)
        var raw: Raw?
        var valueBase = 0
        for (k, piece) in pieces.enumerated() {
            try Task.checkCancellation()
            let prefix = pieces.count > 1 ? piece.directory.lastPathComponent + "/" : ""
            guard let file = try FoamFile.open(piece.directory.appending(path: "\(time)/\(regionPrefix)\(name)"),
                                               displayName: "\(prefix)\(time)/\(regionPrefix)\(name)") else {
                if k == 0 { return nil }
                throw MeshReadError.invalidOpenFOAM(String(localized: "“\(prefix)\(time)/\(regionPrefix)\(name)” is missing."))
            }
            guard let (components, atPoints) = Self.kind(of: file.className) else { return nil }
            let parsed = try FoamField.parse(file)
            if raw == nil {
                let total = (atPoints ? pointTotal : cellTotal) * components
                let values = SharedArray<Float>(count: total)
                var faces: SharedArray<Float>?
                if !atPoints, surface.triangleSlots != nil {
                    let slots = surface.blocks.reduce(0) { $0 + $1.count }
                    let f = SharedArray<Float>(count: slots * components)
                    f.pointer.update(repeating: .nan, count: f.count)
                    faces = f
                }
                raw = Raw(components: components, atPoints: atPoints, values: values, faces: faces)
            }
            guard let raw, raw.components == components, raw.atPoints == atPoints else {
                throw file.error(String(localized: "isn’t the same kind of field as in the other processors."))
            }
            let count = atPoints ? piece.pointCount : piece.cellCount
            try parsed.internalField.fill(raw.values, at: valueBase, count: count, components: components, file: file,
                                          what: atPoints ? String(localized: "points") : String(localized: "cells"))
            valueBase += count * components
            if let faces = raw.faces {
                for block in surface.blocks where block.piece == k {
                    let patch = piece.patches[block.patch]
                    guard let value = parsed.value(for: patch) else { continue }
                    try? value.fill(faces, at: block.firstSlot * components, count: block.count, components: components,
                                    file: file, what: String(localized: "faces"))
                }
            }
        }
        if let raw { last.withLock { $0 = (step.id, name, raw) } }
        return raw
    }
}

/// A field file's `internalField` and `boundaryField` (DESIGN.md §5.10), located; lists are
/// parsed only when they're used.
struct FoamField {
    enum Value {
        /// `uniform 1` or `uniform (1 0 0)`: the text of the value.
        case uniform(Range<Int>)
        case list(FoamList)

        /// `count` entries of `components` values into `out` from `at`.
        func fill(_ out: SharedArray<Float>, at: Int, count: Int, components: Int, file: FoamFile, what: String) throws {
            let o = out.pointer + at
            switch self {
            case .uniform(let range):
                let one = try FoamList.parse(file, range, expected: components) { $0.double().map(Float.init) }
                for i in 0..<count { for c in 0..<components { o[i * components + c] = one[c] } }
            case .list(let list):
                guard list.count == count, list.components == components else {
                    throw file.error(String(localized: "has \(list.count) values for \(count) \(what)."))
                }
                let values = try list.floats(file)
                o.update(from: values.pointer, count: count * components)
            }
        }
    }

    let internalField: Value
    /// Patch entries in file order: the key (a name, a group or a quoted regular expression) and
    /// its `value`, if it has one.
    let patches: [(key: String, isPattern: Bool, value: Value?)]

    /// The value a patch takes: its own entry, else a group's, else the first pattern matching it.
    func value(for patch: FoamPatch) -> Value? {
        if let entry = patches.first(where: { !$0.isPattern && $0.key == patch.name }) { return entry.value }
        if let entry = patches.first(where: { !$0.isPattern && patch.groups.contains($0.key) }) { return entry.value }
        for entry in patches where entry.isPattern {
            if let regex = try? Regex("^(?:\(entry.key))$"), patch.name.wholeMatch(of: regex) != nil { return entry.value }
        }
        return nil
    }

    /// The `dimensions [kg m s K mol A cd]` near the top of a field file; nil if there are none.
    static func dimensions(_ file: FoamFile) -> [Double]? {
        var s = file.scanner()
        for _ in 0..<64 {
            guard let token = s.next() else { return nil }
            guard token == .word("dimensions") else { continue }
            guard s.next() == .symbol(UInt8(ascii: "[")) else { return nil }
            var values: [Double] = []
            while let t = s.next(), t != .symbol(UInt8(ascii: "]")) {
                if case .word(let w) = t, let v = Double(w) { values.append(v) }
            }
            return values
        }
        return nil
    }

    /// The unit of `dimensions [kg m s K …]` as the field catalog reads it ("m^2/s^2"); nil for
    /// dimensions it has no unit for.
    static func unitText(_ dimensions: [Double]) -> String? {
        guard dimensions.count >= 4, dimensions.dropFirst(4).allSatisfy({ $0 == 0 }) else { return nil }
        let units: [[Double]: String] = [
            [1, -1, -2, 0]: "Pa", [2, -2, -4, 0]: "Pa^2", [0, 1, -1, 0]: "m/s", [0, 2, -2, 0]: "m^2/s^2",
            [0, 4, -4, 0]: "m^4/s^4", [1, -3, 0, 0]: "kg/m^3", [0, 0, 0, 1]: "K", [0, 0, 0, 2]: "K^2", [0, 1, 0, 0]: "m",
            [1, -1, -1, 0]: "Pa·s", [0, 2, -1, 0]: "m^2/s", [0, 2, -3, 0]: "m^2/s^3", [0, 0, -1, 0]: "1/s",
            [0, 0, -2, 0]: "1/s^2", [1, 0, -3, 0]: "W/m^2", [0, 3, -1, 0]: "m^3/s",
        ]
        return units[Array(dimensions.prefix(4))]
    }

    static func parse(_ file: FoamFile) throws -> FoamField {
        var s = file.scanner()
        var internalField: Value?
        var patches: [(String, Bool, Value?)] = []
        while let token = s.next() {
            switch token {
            case .word("internalField"):
                internalField = try value(&s, file)
            case .word("boundaryField"):
                guard s.next() == .symbol(UInt8(ascii: "{")) else { throw file.error(String(localized: "has a boundaryField that isn’t a dictionary.")) }
                patches = try boundary(&s, file)
            case .word(let w) where w.hasPrefix("#"):
                s.skipLine()
            case .word, .string:
                try s.skipValue(file)
            case .symbol:
                continue
            }
        }
        guard let internalField else { throw file.error(String(localized: "has no internalField.")) }
        return FoamField(internalField: internalField, patches: patches)
    }

    /// As `parse`, for a few entries (a time probe, DESIGN.md §8.13): a big ASCII internal list
    /// isn't walked to its end; `boundaryField` is found from the file's end instead (numbers
    /// hold no letters), so only the bytes before the entries asked for and the patches are read.
    static func locate(_ file: FoamFile) throws -> FoamField {
        var s = file.scanner()
        var internalField: Value?
        while let token = s.next() {
            switch token {
            case .word("internalField"):
                internalField = try lazyValue(&s, file)
            case .word("boundaryField"):
                return try parse(file) // before the internal field: an unusual file
            case .word(let w) where w.hasPrefix("#"):
                s.skipLine()
            case .word, .string:
                try s.skipValue(file)
            case .symbol:
                continue
            }
            if internalField != nil { break }
        }
        guard let internalField else { throw file.error(String(localized: "has no internalField.")) }
        guard let start = boundaryStart(file, after: s.at) else { return FoamField(internalField: internalField, patches: []) }
        var b = FoamScanner(file.base, start..<file.count)
        _ = b.next() // boundaryField
        guard b.next() == .symbol(UInt8(ascii: "{")) else { throw file.error(String(localized: "has a boundaryField that isn’t a dictionary.")) }
        return FoamField(internalField: internalField, patches: try boundary(&b, file))
    }

    /// The internal field's value; a big one-entry-per-line ASCII list is left open-ended (its
    /// entries are found by counting lines from its start).
    private static func lazyValue(_ s: inout FoamScanner, _ file: FoamFile) throws -> Value? {
        let mark = s.at
        if !file.isBinary, s.next() == .word("nonuniform") {
            var type: String?
            var next = s.next()
            if case .word(let w) = next, w.hasPrefix("List<") { type = w; next = s.next() }
            if case .word(let w) = next, let count = Int(w), count > 64, let kind = FoamList.kind(type), !kind.isLabel,
               s.peek() == UInt8(ascii: "("), s.at + 1 < s.end, file.base[s.at + 1] == 0x0A {
                return .list(FoamList(count: count, components: kind.components, isBinary: false, data: (s.at + 1)..<s.end,
                                      isUniform: false, isLabel: false))
            }
        }
        s.at = mark
        return try value(&s, file)
    }

    /// Where the `boundaryField` keyword starts, searched from the end back to `after`; nil if there's none.
    private static func boundaryStart(_ file: FoamFile, after: Int) -> Int? {
        let word = Array("boundaryField".utf8), base = file.base
        var k = file.count - word.count
        while k > after {
            if base[k] == word[0], (0..<word.count).allSatisfy({ base[k + $0] == word[$0] }),
               base[k - 1] <= 0x20, k + word.count < file.count, base[k + word.count] <= 0x20 || base[k + word.count] == UInt8(ascii: "{") {
                return k
            }
            k -= 1
        }
        return nil
    }

    /// A value after its key: `uniform …;`, `nonuniform List<type> N(…);`; nil for anything else
    /// (`$internalField`, a value of another kind): the cells' values are used.
    private static func value(_ s: inout FoamScanner, _ file: FoamFile) throws -> Value? {
        guard let token = s.next() else { return nil }
        switch token {
        case .word("uniform"):
            _ = s.peek()
            let start = s.at
            if s.peek() == UInt8(ascii: "(") {
                _ = s.next()
                s.skipGroup(closing: UInt8(ascii: ")"))
            } else {
                _ = s.next()
            }
            let end = s.at
            if s.peek() == UInt8(ascii: ";") { _ = s.next() }
            return .uniform(start..<end)
        case .word("nonuniform"):
            var type: String?
            var next = s.next()
            if case .word(let w) = next, w.hasPrefix("List<") { type = w; next = s.next() }
            guard case .word(let w) = next, let count = Int(w) else { try s.skipValue(file); return nil }
            let list = try FoamList.read(&s, count: count, type: type, file: file)
            if s.peek() == UInt8(ascii: ";") { _ = s.next() }
            return .list(list)
        case .symbol(let c) where c == UInt8(ascii: ";"):
            return nil
        default:
            try s.skipValue(file)
            return nil
        }
    }

    private static func boundary(_ s: inout FoamScanner, _ file: FoamFile) throws -> [(String, Bool, Value?)] {
        var patches: [(String, Bool, Value?)] = []
        while let token = s.next() {
            let key: String, isPattern: Bool
            switch token {
            case .symbol(let c) where c == UInt8(ascii: "}"): return patches
            case .word(let w) where w.hasPrefix("#"): s.skipLine(); continue
            case .word(let w): (key, isPattern) = (w, false)
            case .string(let w): (key, isPattern) = (w, true)
            case .symbol: continue
            }
            guard s.peek() == UInt8(ascii: "{") else { try s.skipValue(file); continue }
            _ = s.next()
            var found: Value?
            while let entry = s.next(), entry != .symbol(UInt8(ascii: "}")) {
                switch entry {
                case .word("value"): found = try value(&s, file)
                case .word(let w) where w.hasPrefix("#"): s.skipLine()
                case .word, .string: try s.skipValue(file)
                case .symbol: continue
                }
            }
            patches.append((key, isPattern, found))
        }
        throw file.error(String(localized: "ends inside its boundaryField."))
    }
}
