import Foundation

/// What a Nastran input says before its bulk data, for its results (DESIGN.md §5.16): the
/// solution (SOL), where OUTPUT2 goes (ASSIGN), and the titles of the run and of each subcase.
public struct NastranCaseControl: Sendable, Equatable {
    public struct Titles: Sendable, Equatable {
        public var title = ""
        public var subtitle = ""
        public var label = ""
    }

    /// SOL's number (a name such as SESTATIC turned to its number); nil if the file has none.
    public var solution: Int?
    /// ASSIGN OUTPUT2's file name, as written.
    public var output2: String?
    /// Before the first SUBCASE.
    public var global = Titles()
    public var subcases: [Int: Titles] = [:]

    public init(solution: Int? = nil, output2: String? = nil) {
        self.solution = solution
        self.output2 = output2
    }

    /// A subcase's titles, the global ones where it has none.
    public func titles(ofSubcase id: Int) -> Titles {
        let own = subcases[id] ?? Titles()
        return Titles(title: own.title.isEmpty ? global.title : own.title,
                      subtitle: own.subtitle.isEmpty ? global.subtitle : own.subtitle,
                      label: own.label.isEmpty ? global.label : own.label)
    }

    /// Solutions whose static results are something more specific: SOL 144 is static aeroelastic.
    public var staticName: String? {
        switch solution {
        case 144: String(localized: "Static aeroelastic")
        default: nil
        }
    }

    /// Solutions named instead of numbered.
    private static let names: [String: Int] = [
        "SESTATIC": 101, "SEMODES": 103, "SEBUCKL": 105, "NLSTATIC": 106, "SEDCEIG": 107, "SEDFREQ": 108,
        "SEDTRAN": 109, "SEMCEIG": 110, "SEMFREQ": 111, "SEMTRAN": 112, "NLTRAN": 129, "AESTAT": 144,
        "STATICAERO": 144, "SEFLUTTR": 145, "SEAERO": 146, "DESOPT": 200,
    ]

    /// Reads the file's executive and case control: only the lines before its bulk data (found
    /// without parsing it, `NastranReader.bulkRange`).
    public static func read(_ url: URL) -> NastranCaseControl {
        guard let file = try? MappedFile(url: url, readAhead: false), file.count > 0 else { return NastranCaseControl() }
        let end = NastranReader.bulkRange(file.base, file.count).lowerBound
        return parse(String(decoding: UnsafeBufferPointer(start: file.base, count: end), as: UTF8.self))
    }

    public static func parse(_ text: String) -> NastranCaseControl {
        var result = NastranCaseControl()
        var subcase: Int?
        for raw in text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("$") else { continue }
            let upper = line.uppercased()
            if upper.hasPrefix("BEGIN") && upper.dropFirst(5).trimmingCharacters(in: .whitespaces).hasPrefix("BULK") { break }
            let word = upper.prefix { $0.isLetter || $0.isNumber }
            switch word {
            case "ASSIGN":
                if let range = line.range(of: "OUTPUT2", options: .caseInsensitive) { result.output2 = fileName(after: line, from: range.upperBound) }
            case "SOL":
                let value = upper.dropFirst(3).trimmingCharacters(in: .whitespaces).prefix { $0.isLetter || $0.isNumber }
                result.solution = Int(value) ?? names[String(value)]
            case "SUBCASE":
                subcase = Int(upper.dropFirst(7).trimmingCharacters(in: .whitespaces).prefix { $0.isNumber })
                if let subcase, result.subcases[subcase] == nil { result.subcases[subcase] = Titles() }
            case "TITLE", "SUBTITLE", "LABEL":
                guard let equal = line.firstIndex(of: "=") else { continue }
                let value = line[line.index(after: equal)...].trimmingCharacters(in: .whitespaces)
                func set(_ titles: inout Titles) {
                    switch word {
                    case "TITLE": titles.title = value
                    case "SUBTITLE": titles.subtitle = value
                    default: titles.label = value
                    }
                }
                if let subcase { set(&result.subcases[subcase, default: Titles()]) } else { set(&result.global) }
            default:
                break
            }
        }
        return result
    }

    /// `= 'name.op2'` or `=name.op2,` after OUTPUT2.
    private static func fileName(after line: String, from index: String.Index) -> String? {
        let rest = line[index...].drop { $0 == " " || $0 == "=" }
        if let quote = rest.first, quote == "'" || quote == "\"" {
            let name = rest.dropFirst().prefix { $0 != quote }
            return name.isEmpty ? nil : String(name)
        }
        let name = rest.prefix { $0 != "," && $0 != " " }
        return name.isEmpty ? nil : String(name)
    }
}
