import Foundation
import MeshCore
import Observation

/// Every custom unit (DESIGN.md §8.8): the global ones, offered for every file, and each file's
/// own, by path. Shared by every window and Settings ▸ Units, observed: a change shows at once.
/// Stored in `ViewerSettings.store` (read again when tests swap it).
@MainActor @Observable
final class CustomUnits {
    static let shared = CustomUnits()

    static let globalKey = "CustomUnits"
    static let byFileKey = "CustomUnitsByFile"

    private var globalUnits: [CustomUnit] = []
    private var fileUnits: [String: [CustomUnit]] = [:]
    /// Rises with every change: windows apply the new definitions (`WindowModel.customUnitsChanged`).
    private(set) var revision = 0
    @ObservationIgnored private var loadedStore: UserDefaults?

    /// The units offered for every file.
    var global: [CustomUnit] {
        reloadIfNeeded()
        return globalUnits
    }

    /// The units of one file only.
    func units(forFile path: String?) -> [CustomUnit] {
        reloadIfNeeded()
        return path.flatMap { fileUnits[$0] } ?? []
    }

    /// What a file can use: its own, then the global ones.
    func available(forFile path: String?) -> [CustomUnit] { units(forFile: path) + global }

    /// Whether a symbol is free for a new unit of this file (or for `editing` itself).
    func isFree(_ symbol: String, forFile path: String?, editing: UUID? = nil) -> Bool {
        let symbol = symbol.trimmingCharacters(in: .whitespaces)
        guard !symbol.isEmpty, !CustomUnit.builtInSymbols.contains(symbol) else { return false }
        return !available(forFile: path).contains { $0.symbol == symbol && $0.id != editing }
    }

    /// A new unit, or one edited (by its id): global, or the file's (moved between them if it changed).
    func save(_ unit: CustomUnit, global isGlobal: Bool, forFile path: String?) {
        reloadIfNeeded()
        remove(unit.id, write: false)
        if isGlobal || path == nil {
            globalUnits.append(unit)
        } else if let path {
            fileUnits[path, default: []].append(unit)
        }
        write()
    }

    func delete(_ id: UUID) {
        reloadIfNeeded()
        remove(id, write: true)
    }

    func isGlobal(_ id: UUID) -> Bool { global.contains { $0.id == id } }

    /// Settings ▸ File ▸ Reset forgot the file's units: read them again.
    func reload() {
        loadedStore = nil
        reloadIfNeeded()
        revision += 1
    }

    private func remove(_ id: UUID, write: Bool) {
        globalUnits.removeAll { $0.id == id }
        for path in fileUnits.keys {
            fileUnits[path]?.removeAll { $0.id == id }
            if fileUnits[path]?.isEmpty == true { fileUnits[path] = nil }
        }
        if write { self.write() }
    }

    private func reloadIfNeeded() {
        let store = ViewerSettings.store
        guard loadedStore !== store else { return }
        loadedStore = store
        let decoder = JSONDecoder()
        globalUnits = store.data(forKey: Self.globalKey).flatMap { try? decoder.decode([CustomUnit].self, from: $0) } ?? []
        fileUnits = (store.dictionary(forKey: Self.byFileKey) ?? [:]).compactMapValues {
            ($0 as? Data).flatMap { try? decoder.decode([CustomUnit].self, from: $0) }
        }
    }

    private func write() {
        let store = ViewerSettings.store, encoder = JSONEncoder()
        store.set(try? encoder.encode(globalUnits), forKey: Self.globalKey)
        store.set(fileUnits.compactMapValues { try? encoder.encode($0) }, forKey: Self.byFileKey)
        revision += 1
    }
}
