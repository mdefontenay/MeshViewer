import Foundation

/// A plot's points as CSV (DESIGN.md §8.13): Export Points… writes the points plotted, a header
/// with each axis's title and unit; Import Points… reads reference data (experiments) from any
/// file of number pairs: commas, semicolons, tabs or spaces between them, header and comment
/// lines skipped, the first two numbers of each line taken.
public enum PlotCSV {
    public enum Failure: LocalizedError, Equatable {
        case noPoints
        public var errorDescription: String? {
            switch self {
            case .noPoints: String(localized: "This file has no lines with two numbers.")
            }
        }
    }

    /// The points of a CSV (or text) file: each line's first two numbers.
    public static func points(_ text: String) throws -> [SIMD2<Double>] {
        var out: [SIMD2<Double>] = []
        text.enumerateLines { line, _ in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), !trimmed.hasPrefix("%"), !trimmed.hasPrefix("//") else { return }
            // A decimal comma only where nothing else separates (semicolons or tabs between the columns).
            let separators: Set<Character> = trimmed.contains(";") || trimmed.contains("\t") ? [";", "\t", " "] : [",", ";", "\t", " "]
            let fields = trimmed.split(whereSeparator: { separators.contains($0) }).map {
                $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")).replacingOccurrences(of: ",", with: ".")
            }
            let numbers = fields.compactMap { Double($0) }.filter(\.isFinite)
            guard numbers.count >= 2, Double(fields[0]) != nil else { return }
            out.append(SIMD2(numbers[0], numbers[1]))
        }
        guard !out.isEmpty else { throw Failure.noPoints }
        return out
    }

    /// The CSV of `points`: a header ("Time [s]","Pressure [Pa]"), then one line per point, full precision.
    public static func text(_ points: [SIMD2<Double>], xTitle: String, xUnit: String?, yTitle: String, yUnit: String?) -> String {
        func header(_ title: String, _ unit: String?) -> String {
            let text = unit.map { $0.isEmpty ? title : "\(title) [\($0)]" } ?? title
            return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        var lines = [header(xTitle, xUnit) + "," + header(yTitle, yUnit)]
        for p in points where p.x.isFinite && p.y.isFinite {
            lines.append("\(p.x),\(p.y)")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
