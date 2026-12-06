import MeshCore
import SwiftUI

/// The Info popover's STEP data (DESIGN.md §8.16, §5.3): who made the file and with what, its
/// materials, layers, repeated parts, face names and saved views. Shown only for STEP files read
/// with their extras, and only the lines the file has something for.
extension FileInfoView {
    @ViewBuilder var stepDataSection: some View {
        if let extras = model.cad?.extras, !Self.lines(extras, model: model).isEmpty {
            Divider()
            let lines = Self.lines(extras, model: model)
            FactSection("STEP Data") {
                ForEach(lines.indices, id: \.self) { i in
                    FactRow(lines[i].title) { Text(verbatim: lines[i].value).textSelection(.enabled) }
                }
            }
        }
    }

    struct Line {
        let title: LocalizedStringKey
        let value: String
    }

    static func lines(_ extras: CADExtras, model: MeshModel) -> [Line] {
        var lines: [Line] = []
        func add(_ title: LocalizedStringKey, _ value: String?) {
            if let value, !value.isEmpty { lines.append(Line(title: title, value: value)) }
        }
        add("Author", extras.value(forKey: "author"))
        add("Company", extras.value(forKey: "company"))
        add("Date", extras.value(forKey: "date").map(Self.date))
        add("CAD software", extras.value(forKey: "software"))
        add("Revision", extras.value(forKey: "revision"))
        add("Made in", extras.value(forKey: "units").map { LengthUnit(named: $0)?.title ?? $0 })
        if !extras.materials.isEmpty {
            let used = extras.parts.filter { $0.material != nil }.count
            let names = extras.materials.map(\.name).sorted().joined(separator: ", ")
            add("Materials", String(localized: "\(names) (\(used) parts)"))
        }
        let layers = Set(extras.parts.map(\.layer).filter { !$0.isEmpty }).sorted()
        if !layers.isEmpty { add("Layers", layers.joined(separator: ", ")) }
        let repeated = extras.parts.filter { $0.repeats > 1 }.count
        if repeated > 0 { add("Repeated parts", String(localized: "\(repeated) parts used more than once")) }
        let seeThrough = model.parts.filter { $0.opacity < 1 }.count
        if seeThrough > 0 { add("See-through", String(localized: "\(seeThrough) parts")) }
        let hidden = model.parts.filter(\.startsHidden).count
        if hidden > 0 { add("Hidden in CAD", String(localized: "\(hidden) parts")) }
        if !extras.faceNames.isEmpty {
            add("Named faces", String(localized: "\(extras.faceNames.count) faces"))
        }
        if !extras.views.isEmpty { add("Saved views", extras.views.map(\.name).filter { !$0.isEmpty }.joined(separator: ", ")
                                       .nonEmpty ?? String(localized: "\(extras.views.count) views")) }
        return lines
    }

    /// The file's ISO time stamp as the user's date and time.
    static func date(_ stamp: String) -> String {
        let formatter = ISO8601DateFormatter()
        for options: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withFullDate, .withTime, .withColonSeparatorInTime]] {
            formatter.formatOptions = options
            if let date = formatter.date(from: stamp) { return date.formatted(date: .abbreviated, time: .shortened) }
        }
        return stamp
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
