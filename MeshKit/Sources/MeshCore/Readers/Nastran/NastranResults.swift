import Foundation

/// A Nastran model with its `.op2` results as a case (DESIGN.md §5.16): one step per result set
/// (each transient or nonlinear step its own), the displacements as fields (T1 T2 T3 and
/// magnitude, R1 R2 R3 and magnitude; mode and buckling shapes as "Shape …", without a unit), and
/// one numbered `Deformation` per static case, mode, buckling mode or run. The `.op2` is only
/// indexed here; each set is read when shown.
public enum NastranResults {
    /// The `.op2` for a model file: the same name next to it, else ASSIGN OUTPUT2's file (relative
    /// to the model's folder); nil: none exists.
    public static func detect(model url: URL, caseControl: NastranCaseControl? = nil) -> URL? {
        let folder = url.deletingLastPathComponent(), base = url.deletingPathExtension().lastPathComponent
        for ext in ["op2", "OP2"] {
            let candidate = folder.appending(path: "\(base).\(ext)")
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        let control = caseControl ?? NastranCaseControl.read(url)
        if let name = control.output2 {
            let candidate = NastranReader.resolve(name, from: url)
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    /// The case: `model` (read from `modelURL`) with the results of `results`. `lengthUnit` is the
    /// file's unit symbol ("mm"), nil when the user gave none. Blocking: call it off the main thread.
    public static func load(model: MeshModel, modelURL: URL, results: URL, lengthUnit: String?) throws(OP2Results.Problem) -> SimulationCase {
        guard let nastran = model.nastran else { throw .notOP2 }
        let start = ContinuousClock.now
        let index = try OP2Results(url: results)
        let control = NastranCaseControl.read(modelURL)
        let tags: NodeTags
        do {
            let ids = SharedArray<Int>(count: nastran.gridCount)
            for g in 0..<nastran.gridCount { ids[g] = Int(nastran.gridIDs[g]) }
            tags = try NodeTags(ids)
        } catch {
            throw .unreadable(error.localizedDescription)
        }

        // The grids of each table's first set, against the model's.
        var notes = index.notes
        var resultGrids = 0, missing = 0
        var seen = Set<Int>()
        for set in index.sets where seen.insert(set.tableIndex).inserted {
            let ids = index.gridIDs(of: set)
            resultGrids += ids.count
            missing += ids.reduce(0) { $0 + (tags.index(Int($1)) < 0 ? 1 : 0) }
        }
        if resultGrids > 0, missing == resultGrids { throw .gridsDontMatch(missing) }
        if missing > 0 {
            notes.append(String(localized: "\(missing) of \(resultGrids) grids in the results aren’t in this model: they’re left out."))
        }

        let (steps, deformations) = arrange(index.sets, control: control, url: results)
        let shapes = Set(deformations.filter(\.isShape).flatMap(\.steps))
        let others = Set(steps.map(\.id)).subtracting(shapes)
        var fields: [SimulationCase.Field] = []
        var components: [(component: Int, shape: Bool)] = []
        let rotation = "rad"
        for (shape, ids) in [(false, others), (true, shapes)] where !ids.isEmpty {
            let stepSet: Set<Int>? = ids.count == steps.count ? nil : ids
            for (c, name) in ["T1", "T2", "T3", "|T|", "R1", "R2", "R3", "|R|"].enumerated() {
                let unit = shape ? "" : (c < 4 ? lengthUnit : rotation)
                fields.append(SimulationCase.Field(name: shape ? "Shape \(name)" : name, perCell: false, unit: unit, steps: stepSet))
                components.append((c, shape))
            }
        }
        let reader = NastranResultsReader(results: index, tags: tags, nastran: nastran, components: components)
        var simulation = SimulationCase(solverName: NastranLoader.name, folder: modelURL, mesh: model, fields: fields,
                                        timeSteps: steps, shownStep: 0, hasZ: true, reader: reader)
        let count = deformations.count
        simulation.summary = CaseSummary(
            lines: [count == 1 ? String(localized: "1 deformation") : String(localized: "\(count) deformations")],
            format: [results.lastPathComponent, index.version].compactMap { $0 }.joined(separator: " · "),
            warnings: notes)
        simulation.deformations = deformations
        simulation.displacements = reader
        let ms = (ContinuousClock.now - start) / .milliseconds(1)
        Diagnostics.log.info("Nastran results: \(index.sets.count) sets in \(deformations.count) deformations, \(index.version ?? "no header", privacy: .public); indexed in \(ms, format: .fixed(precision: 2)) ms")
        return simulation
    }

    // MARK: - Steps and labels

    /// One step per set; one deformation per set, or per run of transient or nonlinear steps.
    static func arrange(_ sets: [OP2ResultSet], control: NastranCaseControl, url: URL) -> ([TimeStep], [Deformation]) {
        var steps: [TimeStep] = []
        var deformations: [Deformation] = []
        var i = 0
        while i < sets.count {
            let set = sets[i]
            if set.analysis == .transient || set.analysis == .nonlinear {
                var j = i
                while j < sets.count, sets[j].analysis == set.analysis, sets[j].tableIndex == set.tableIndex,
                      sets[j].subcase == set.subcase { j += 1 }
                let ids = Array(i..<j)
                for k in i..<j { steps.append(TimeStep(id: k, time: sets[k].time, number: k - i + 1, location: url)) }
                let kind = set.analysis == .transient ? String(localized: "Transient") : String(localized: "Nonlinear static")
                deformations.append(Deformation(id: deformations.count, label: "\(kind) · \(title(set, control))",
                                                playback: .sequence, steps: ids, isShape: false))
                i = j
                continue
            }
            steps.append(TimeStep(id: i, time: nil, number: set.mode, location: url))
            deformations.append(Deformation(id: deformations.count, label: label(set, control), playback: playback(set, control),
                                            steps: [i], isShape: set.analysis == .mode || set.analysis == .buckling))
            i += 1
        }
        return (steps, deformations)
    }

    static func isBuckling(_ set: OP2ResultSet, _ control: NastranCaseControl) -> Bool {
        set.analysis == .buckling || (set.analysis == .mode && control.solution == 105)
    }

    static func playback(_ set: OP2ResultSet, _ control: NastranCaseControl) -> Deformation.Playback {
        set.analysis == .mode && !isBuckling(set, control) ? .oscillation : .ramp
    }

    /// "Static · Wing load", "Mode 3 · 12.4 Hz", "Buckling 1 · factor 1.8", "Static aeroelastic · Trim".
    static func label(_ set: OP2ResultSet, _ control: NastranCaseControl) -> String {
        let n = set.mode ?? 1
        if isBuckling(set, control) {
            return String(localized: "Buckling \(n) · factor \(number(set.eigenvalue ?? 0))")
        }
        if set.analysis == .mode {
            return String(localized: "Mode \(n) · \(number(set.frequency ?? 0)) Hz")
        }
        return "\(control.staticName ?? String(localized: "Static")) · \(title(set, control))"
    }

    /// The user's words for a set: LABEL, SUBTITLE, then TITLE (each the file's, else the input's), else the subcase.
    static func title(_ set: OP2ResultSet, _ control: NastranCaseControl) -> String {
        let input = control.titles(ofSubcase: set.subcase)
        // Nastran fills an empty LABEL with "SUBCASE 1": not the user's words.
        func isAutomatic(_ text: String) -> Bool {
            let words = text.uppercased().split(separator: " ")
            return words.count == 2 && words[0] == "SUBCASE" && Int(words[1]) != nil
        }
        for text in [set.label, input.label, set.subtitle, input.subtitle, set.title, input.title]
        where !text.isEmpty && !isAutomatic(text) {
            return text
        }
        return String(localized: "Subcase \(set.subcase)")
    }

    /// Three significant digits; powers of ten outside 0.001…100 000.
    static func number(_ value: Double) -> String {
        let magnitude = abs(value)
        if magnitude != 0, magnitude < 1e-3 || magnitude >= 1e5 {
            return value.formatted(.number.notation(.scientific).precision(.significantDigits(3)))
        }
        return value.formatted(.number.precision(.significantDigits(1...3)).grouping(.never))
    }
}
