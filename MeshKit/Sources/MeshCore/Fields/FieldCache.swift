import Foundation
import Synchronization

/// What a `FieldCache` keeps: its bytes count against the budget.
public protocol CacheCost: Sendable {
    var byteCount: Int { get }
}

extension SharedArray: CacheCost {}

/// Fields read (or a moving mesh's positions, §5.12), by key, the least recently used dropped once
/// their bytes pass a budget (DESIGN.md §2.5): long transient runs (601 steps) would otherwise keep
/// every step read while animating. Thread-safe; a lookup moves the entry to the most recent end.
public final class FieldCache<Key: Hashable & Sendable, Value: CacheCost>: Sendable {
    private struct Store {
        var entries: [Key: (data: Value, use: UInt64)] = [:]
        var bytes = 0
        var clock: UInt64 = 0
    }

    private let store = Mutex(Store())
    /// The most bytes kept (a single bigger field is still kept, alone).
    public let budget: Int

    public init(budget: Int) {
        self.budget = budget
    }

    /// A share of the Mac's memory, between `minimum` and `maximum` bytes.
    public static func budget(fraction: Double, minimum: Int, maximum: Int) -> Int {
        let memory = Double(ProcessInfo.processInfo.physicalMemory)
        return min(max(Int(memory * fraction), minimum), maximum)
    }

    public subscript(key: Key) -> Value? {
        store.withLock { s in
            guard let entry = s.entries[key] else { return nil }
            s.clock += 1
            s.entries[key] = (entry.data, s.clock)
            return entry.data
        }
    }

    /// Keeps `data`, then drops the least recently used until the budget holds (never `data`).
    public func insert(_ data: Value, for key: Key) {
        store.withLock { s in
            s.clock += 1
            if let old = s.entries.updateValue((data, s.clock), forKey: key) { s.bytes -= old.data.byteCount }
            s.bytes += data.byteCount
            guard s.bytes > budget else { return }
            let byAge = s.entries.filter { $0.key != key }.sorted { $0.value.use < $1.value.use }
            for (old, entry) in byAge where s.bytes > budget {
                s.entries[old] = nil
                s.bytes -= entry.data.byteCount
            }
        }
    }

    public var byteCount: Int { store.withLock { $0.bytes } }
    public var count: Int { store.withLock { $0.entries.count } }
    public func contains(_ key: Key) -> Bool { store.withLock { $0.entries[key] != nil } }
}

extension FieldData: CacheCost {
    /// The memory its values take.
    public var byteCount: Int { values.count * MemoryLayout<Float>.stride }
}
