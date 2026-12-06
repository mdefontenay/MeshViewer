import Foundation

/// One displacement result set of an `.op2` (DESIGN.md §5.16): a static load case, a normal mode,
/// a buckling mode, one step of a transient or nonlinear run. Indexed at open from its table's
/// header record (146 words); its values are read when asked for (`OP2Results.values(of:)`).
public struct OP2ResultSet: Sendable {
    /// From the header's analysis code.
    public enum Analysis: Sendable, Equatable {
        case statics
        case mode
        case buckling
        case transient
        /// Nonlinear statics: load steps.
        case nonlinear
    }

    public let analysis: Analysis
    /// The table ("OUGV1", "BOUGV1").
    public let table: String
    /// Its place among the file's tables (sets of one run share it).
    public let tableIndex: Int
    /// In the basic system (BOUGV1); else each grid's output system (its CD).
    public let inBasic: Bool
    public let subcase: Int
    /// Modes and buckling modes.
    public let mode: Int?
    /// λ: a mode's ω², a buckling mode's load factor.
    public let eigenvalue: Double?
    /// A mode's frequency in Hz (the eigenvalue table's cycles, else √λ / 2π).
    public internal(set) var frequency: Double?
    /// A transient step's time, a nonlinear step's load factor.
    public let time: Double?
    /// The case control's TITLE, SUBTITLE and LABEL, as the file keeps them.
    public let title: String
    public let subtitle: String
    public let label: String

    enum Storage: Sendable {
        /// SORT1: every grid's values in one record.
        case sort1(OP2File.Record)
        /// SORT2: a record per grid (its ID), each with every step; this set is entry `index`.
        case sort2(grids: [Int32], records: [OP2File.Record], index: Int)
    }
    let storage: Storage
}

/// The values of one result set: each grid's ID and its six numbers (T1 T2 T3 R1 R2 R3) in its
/// output system (`OP2ResultSet.inBasic`), file units.
public struct OP2Values: Sendable {
    public let gridIDs: [Int32]
    /// 6 per grid.
    public let values: [Float]
}

/// The displacement results of an `.op2`, indexed: what each set is and where its values are.
/// Tables other than displacements (stresses, forces, geometry) are skipped by their lengths.
public final class OP2Results: Sendable {
    /// Why an `.op2` gives nothing to show; the model opens anyway.
    public enum Problem: Error, Equatable, Sendable, LocalizedError {
        case formatted
        case notOP2
        case complexOnly(String)
        case noDisplacements
        /// None of the results' grids (this many) is in the model.
        case gridsDontMatch(Int)
        case unreadable(String)

        public var errorDescription: String? {
            switch self {
            case .formatted: String(localized: "This .op2 is formatted (text). Mesh Viewer reads binary .op2 files only: not supported yet.")
            case .notOP2: String(localized: "This file isn’t a Nastran .op2 file.")
            case .complexOnly(let kind): String(localized: "Its results are complex (\(kind)): not supported yet.")
            case .noDisplacements: String(localized: "This .op2 has no displacement results.")
            case .gridsDontMatch(let count): String(localized: "Its results don’t match this model: none of their \(count) grid IDs is in it. Nothing is shown.")
            case .unreadable(let reason): String(localized: "This .op2 couldn’t be read: \(reason)")
            }
        }
    }

    public let url: URL
    let file: OP2File
    public let sets: [OP2ResultSet]
    /// "NX2022.1", "MSC"; nil when the file has no header.
    public var version: String? { file.version }
    /// What was left out (complex results, a table that couldn't be followed), as sentences.
    public let notes: [String]

    /// Indexes the file. Throws a `Problem` when there's nothing to show.
    public init(url: URL) throws(Problem) {
        self.url = url
        let file: OP2File
        do {
            file = try OP2File(url: url) { name in Self.isDisplacementTable(name) || name == "LAMA" || name == "BLAMA" }
        } catch OP2File.Failure.formatted {
            throw .formatted
        } catch OP2File.Failure.notOP2 {
            throw .notOP2
        } catch {
            throw .unreadable(error.localizedDescription)
        }
        self.file = file
        var sets: [OP2ResultSet] = []
        var complex: Set<String> = []
        var cycles: [Int: Double] = [:] // mode → Hz, from LAMA
        for (t, table) in file.tables.enumerated() {
            if table.name == "LAMA" {
                Self.eigenvalues(table, file).forEach { cycles[$0.mode] = $0.cycles }
            } else if !table.records.isEmpty {
                Self.index(table, at: t, file, into: &sets, complex: &complex)
            }
        }
        // Basic-system tables (BOUGV1) when the file has them: OUGV1 says the same in the grids' systems.
        if sets.contains(where: \.inBasic) { sets.removeAll { !$0.inBasic } }
        for i in sets.indices where sets[i].analysis == .mode {
            if let mode = sets[i].mode, let hz = cycles[mode] {
                sets[i].frequency = hz
            } else if let lambda = sets[i].eigenvalue {
                sets[i].frequency = abs(lambda).squareRoot() / (2 * .pi)
            }
        }
        var notes: [String] = []
        let kinds = complex.sorted().formatted(.list(type: .and))
        if !complex.isEmpty {
            if sets.isEmpty { throw .complexOnly(kinds) }
            notes.append(String(localized: "Complex results (\(kinds)) aren’t supported yet: not shown."))
        }
        if !file.isComplete {
            notes.append(String(localized: "Part of the file couldn’t be followed: results after it aren’t shown."))
        }
        guard !sets.isEmpty else { throw .noDisplacements }
        self.sets = sets
        self.notes = notes
    }

    /// Displacement and eigenvector tables (OUGV1, BOUGV1, OUGV1PAT, OUG1, OUGV2…), not random
    /// responses (PSD, ATO, RMS, CRM, NO).
    static func isDisplacementTable(_ name: String) -> Bool {
        guard name.hasPrefix("OUG") || name.hasPrefix("BOUG") else { return false }
        return !["PSD", "ATO", "RMS", "CRM", "NO"].contains { name.dropFirst(3).contains($0) }
    }

    // MARK: - Index

    /// The header words of a table-3 record.
    private struct Header {
        let words: [Int]
        let reals: [Double]
        let title: String
        let subtitle: String
        let label: String
    }

    private static func header(_ record: OP2File.Record, _ file: OP2File) -> Header? {
        guard record.byteCount == 146 * file.wordSize else { return nil }
        return file.withData(record) { data in
            let text = file.wordSize == 4 ? 200 : 400, length = 128
            let span = file.wordSize == 4 ? 128 : 256
            return Header(words: (0..<25).map { file.integer(data, $0) }, reals: (0..<25).map { file.real(data, $0) },
                          title: file.text(data, offset: text, count: length),
                          subtitle: file.text(data, offset: text + span, count: length),
                          label: file.text(data, offset: text + 2 * span, count: length))
        }
    }

    private static func index(_ table: OP2File.Table, at t: Int, _ file: OP2File, into sets: inout [OP2ResultSet],
                              complex: inout Set<String>) {
        let records = table.records
        var sort2: (header: Header, grids: [Int32], records: [OP2File.Record])?
        func flushSort2() {
            guard let run = sort2, let first = run.records.first else { sort2 = nil; return }
            sort2 = nil
            let count = first.byteCount / (8 * file.wordSize)
            let times = file.withData(first) { data in (0..<count).map { file.real(data, $0 * 8) } }
            for (k, time) in times.enumerated() {
                if let set = make(run.header, table, t, time: time, .sort2(grids: run.grids, records: run.records, index: k)) {
                    sets.append(set)
                }
            }
        }
        var r = 0
        while r + 1 < records.count {
            guard let header = header(records[r], file) else { r += 1; continue }
            let data = records[r + 1]
            r += 2
            let w = header.words
            let tableCode = w[1] % 1000, sortCode = w[1] / 1000, analysis = w[0] / 10
            guard tableCode == 1 || tableCode == 7, w[22] == 0 else { continue } // displacements, not heat
            if sortCode & 4 != 0 { continue } // random
            if sortCode & 1 != 0 || w[9] != 8 || analysis == 5 || analysis == 9 || w[8] == 2 || w[8] == 3 {
                complex.insert(analysis == 9 ? String(localized: "complex modes or flutter")
                               : analysis == 5 ? String(localized: "frequency response") : String(localized: "complex"))
                continue
            }
            if sortCode & 2 != 0 {
                // SORT2: one record per grid, each holding every step; a new run when the header changes.
                if let run = sort2, run.header.words[0] != w[0] || run.header.words[3] != w[3] { flushSort2() }
                let grid = Int32(truncatingIfNeeded: w[4] / 10)
                if sort2 == nil { sort2 = (header, [], []) }
                sort2?.grids.append(grid)
                sort2?.records.append(data)
                continue
            }
            flushSort2()
            if let set = make(header, table, t, time: nil, .sort1(data)) { sets.append(set) }
        }
        flushSort2()
    }

    private static func make(_ header: Header, _ table: OP2File.Table, _ t: Int, time: Double?,
                             _ storage: OP2ResultSet.Storage) -> OP2ResultSet? {
        let w = header.words, f = header.reals
        let analysis: OP2ResultSet.Analysis
        var mode: Int?, eigenvalue: Double?, stepTime = time
        switch w[0] / 10 {
        case 1, 3, 4, 7, 11, 12: analysis = .statics
        case 2: analysis = .mode; mode = w[4]; eigenvalue = f[5]
        case 8: analysis = .buckling; mode = w[4]; eigenvalue = f[5]
        case 6: analysis = .transient; stepTime = time ?? f[4]
        case 10: analysis = .nonlinear; stepTime = time ?? f[4]
        default: return nil
        }
        return OP2ResultSet(analysis: analysis, table: table.name, tableIndex: t, inBasic: table.name.hasPrefix("B"),
                            subcase: w[3], mode: mode, eigenvalue: eigenvalue, frequency: nil, time: stepTime,
                            title: header.title, subtitle: header.subtitle, label: header.label, storage: storage)
    }

    /// LAMA's rows: mode, extraction order, eigenvalue, radians, cycles, generalized mass and stiffness.
    private static func eigenvalues(_ table: OP2File.Table, _ file: OP2File) -> [(mode: Int, cycles: Double)] {
        guard table.records.count >= 2 else { return [] }
        return file.withData(table.records[1]) { data in
            let rows = data.count / (7 * file.wordSize)
            return (0..<rows).map { (file.integer(data, $0 * 7), file.real(data, $0 * 7 + 4)) }
        }
    }

    // MARK: - Values

    /// A set's values, read now (blocking). Scalar and extra points are left out.
    public func values(of set: OP2ResultSet) -> OP2Values { read(set, values: true) }

    /// Only the grid IDs of a set (checking them against the model at open).
    public func gridIDs(of set: OP2ResultSet) -> [Int32] { read(set, values: false).gridIDs }

    /// The grid points' entries (`grid × 10 + device, type, T1 T2 T3 R1 R2 R3`): SORT1, all of one
    /// record; SORT2, entry `index` of each grid's record.
    private func read(_ set: OP2ResultSet, values wanted: Bool) -> OP2Values {
        let file = file
        var ids: [Int32] = [], values: [Float] = []
        func take(_ data: UnsafeRawBufferPointer, entry e: Int, id: Int32?) {
            guard (e + 8) * file.wordSize <= data.count, file.integer(data, e + 1) == 1 else { return }
            ids.append(id ?? Int32(truncatingIfNeeded: file.integer(data, e) / 10))
            if wanted { for k in 2..<8 { values.append(Float(file.real(data, e + k))) } }
        }
        switch set.storage {
        case .sort1(let record):
            file.withData(record) { data in
                let count = data.count / (8 * file.wordSize)
                ids.reserveCapacity(count)
                values.reserveCapacity(wanted ? count * 6 : 0)
                for e in 0..<count { take(data, entry: e * 8, id: nil) }
            }
        case .sort2(let grids, let records, let index):
            guard wanted else { return OP2Values(gridIDs: grids, values: []) }
            for (grid, record) in zip(grids, records) {
                file.withData(record) { take($0, entry: index * 8, id: grid) }
            }
        }
        return OP2Values(gridIDs: ids, values: values)
    }
}
