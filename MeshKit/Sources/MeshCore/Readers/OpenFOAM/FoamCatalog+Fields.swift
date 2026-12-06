import Foundation

/// A case's fields over every step (DESIGN.md §5.10): steps don't all hold the same files (a
/// function object writes Ma every 50 iterations, the solver p only at the end), so each file is
/// listed once, from its header in the last step that has it, with the steps that have it.
extension FoamCatalog {
    struct Listing {
        struct Field {
            let name: String
            let variable: OpenFOAMFieldSource.Variable
            /// From `dimensions` ("Pa"; "": none or unknown; nil: no dimensions).
            let unit: String?
            /// Step ids; nil: every step.
            let steps: Set<Int>?
        }
        var fields: [Field] = []
        /// The files offered (`U`, `p`…).
        var files: Set<String> = []
        /// Files left out by their class: face fields (`phi`).
        var faceFields: [String] = []
    }

    /// Every field file of every step, classified by its header's class: `vol…Field` per cell,
    /// `point…Field` per point; `surface…Field` (face fluxes) left out and named; other files ignored.
    func fields() -> Listing {
        var last: [String: Int] = [:]
        var stepsOf: [String: Set<Int>] = [:]
        for (id, step) in steps.enumerated() {
            for file in step.files {
                last[file] = id
                stepsOf[file, default: []].insert(id)
            }
        }
        let names = last.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        // One header per file, in parallel (gzipped ones are unzipped only as far as the header).
        let described = Parallel.map(names.count) { k -> (variables: [(name: String, variable: OpenFOAMFieldSource.Variable)], unit: String?)? in
            let step = steps[last[names[k]]!]
            let folder = pieces[0].appending(path: "\(step.name)/\(regionPrefix)")
            return OpenFOAMFieldSource.describe(names[k], in: folder, timeName: step.name)
        }
        var listing = Listing()
        for (k, name) in names.enumerated() {
            guard let found = described[k] else {
                if isFaceField(name, step: steps[last[name]!]) { listing.faceFields.append(name) }
                continue
            }
            let ids = stepsOf[name] ?? []
            listing.files.insert(name)
            for v in found.variables {
                listing.fields.append(.init(name: v.name, variable: v.variable, unit: found.unit,
                                            steps: ids.count == steps.count ? nil : ids))
            }
        }
        return listing
    }

    private func isFaceField(_ name: String, step: Step) -> Bool {
        let url = pieces[0].appending(path: "\(step.name)/\(regionPrefix)\(name)")
        return (try? FoamFile.open(url, displayName: name, headerOnly: true))?.className.hasPrefix("surface") == true
    }

    // MARK: - Summary

    /// The sidebar's Case group: the mesh, the steps, which fields are at which steps, what's left
    /// out, warnings and extras.
    func summary(_ listing: Listing, cells: Int) -> CaseSummary {
        var lines: [String] = []
        let processors = isDecomposed ? pieces.count : 0
        let mesh = processors == 1 ? String(localized: "Decomposed: 1 processor")
            : processors > 1 ? String(localized: "Decomposed: \(processors) processors") : String(localized: "Serial mesh")
        let place = meshPath.hasPrefix("constant/") ? "" : String(localized: " in “\(meshPath)”")
        lines.append(mesh + place + (application.map { " · \($0)" } ?? ""))
        if let first = steps.first, let last = steps.last {
            let n = steps.count
            let count = isSteady ? (n == 1 ? String(localized: "1 iteration") : String(localized: "\(n) iterations"))
                : (n == 1 ? String(localized: "1 time step") : String(localized: "\(n) time steps"))
            lines.append(steps.count == 1 ? "\(count): \(first.name)" : String(localized: "\(count): \(first.name) to \(last.name)"))
        }
        // Files grouped by the steps that have them: "Ma: 50, 100, 150, 200".
        var groups: [[String]: [String]] = [:]
        var order: [[String]] = []
        let offered = listing.files.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        for file in offered {
            let at = steps.filter { $0.files.contains(file) }.map(\.name)
            if groups[at] == nil { order.append(at) }
            groups[at, default: []].append(file)
        }
        for at in order {
            let files = groups[at]!.joined(separator: ", ")
            if order.count == 1, at.count == steps.count {
                lines.append(String(localized: "\(files) at every step"))
            } else {
                let where_ = at.count <= 4 ? at.joined(separator: ", ")
                    : String(localized: "\(at.count) of \(steps.count) steps, \(at.first ?? "") to \(at.last ?? "")")
                lines.append("\(files): \(where_)")
            }
        }
        if !listing.faceFields.isEmpty {
            lines.append(String(localized: "Not shown (face fields): \(listing.faceFields.joined(separator: ", "))"))
        }
        let shownRegion = regions.isEmpty ? nil : region ?? FoamCatalog.defaultRegion
        return CaseSummary(lines: lines, format: format(), warnings: warnings, regions: regions, region: shownRegion, extras: extras)
    }

    /// How the mesh is written, from its points file's header and banner: "Binary, 32-bit labels,
    /// 64-bit scalars · OpenFOAM 2606".
    func format() -> String? {
        let url = pieces[0].appending(path: "\(meshPath)/points")
        guard let file = try? FoamFile.open(url, displayName: "points", headerOnly: true) else { return nil }
        var text = file.isBinary
            ? String(localized: "Binary, \(file.labelBytes * 8)-bit labels, \(file.scalarBytes * 8)-bit scalars")
            : String(localized: "ASCII")
        // The banner's "Version:  2606" (a comment before the header).
        let banner = String(decoding: UnsafeBufferPointer(start: file.base, count: min(file.bodyStart, 1_024)), as: UTF8.self)
        if let range = banner.range(of: "Version:") {
            let version = banner[range.upperBound...].drop { $0 == " " }.prefix { !$0.isWhitespace && $0 != "|" }
            if !version.isEmpty { text += " · OpenFOAM \(version)" }
        }
        return text
    }
}
