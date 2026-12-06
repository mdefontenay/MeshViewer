import Darwin
import Foundation
import MeshCAD
import MeshCGNS
import MeshCore
import Synchronization

/// A file's surface read for a preview (DESIGN.md §6), through the app's own readers: they
/// already read only the boundary of volume meshes and leave fields, cells and other time steps
/// for later. STEP goes through `PreviewSTEP` (tiers of coarser meshing).
struct PreviewRead {
    let model: MeshModel
    /// Cases: their steps and fields (the model has only the mesh).
    var timeSteps: Int?
    var fields: Int?
    /// STEP: the meshing tier, and the share of the faces meshed (below 1: stopped by the budget).
    var cadTier: PreviewSTEP.Tier?
    var meshedShare: Double?

    typealias Outcome = Watched<PreviewRead>

    /// Reads in a task of its own while watching the clock and the footprint every few
    /// milliseconds; past the deadline or the memory budget the read is cancelled and this returns
    /// at once (the readers stop at their next check, in the background).
    static func read(_ url: URL, format: MeshFormat, name: String, deadline: ContinuousClock.Instant,
                     memoryBytes: Int, fileColors: Bool = false) async -> Outcome {
        if format == .step {
            return await PreviewSTEP.read(url, name: name, deadline: deadline, memoryBytes: memoryBytes, fileColors: fileColors)
        }
        return await watch(deadline: deadline, memoryBytes: memoryBytes) { try await load(url, format: format, name: name) }
    }

    /// Runs `load` in a task of its own, watched as `read` says; the footprint counts from `baseline` (default: now).
    static func watch<Value: Sendable>(deadline: ContinuousClock.Instant, memoryBytes: Int, baseline: UInt64? = nil,
                                       _ load: @escaping @Sendable () async throws -> Value) async -> Watched<Value> {
        let baseline = baseline ?? Footprint.now()
        let once = OneShot<Watched<Value>>()
        return await withCheckedContinuation { continuation in
            once.set(continuation)
            let reader = Task.detached(priority: .userInitiated) {
                do {
                    once.resume(.done(try await load()))
                } catch is CancellationError {
                    once.resume(.failed(.timedOut))
                } catch {
                    once.resume(.failed(.unreadable(error.localizedDescription)))
                }
            }
            Task.detached(priority: .userInitiated) {
                while !once.isDone {
                    if ContinuousClock.now >= deadline {
                        reader.cancel()
                        once.resume(.failed(.timedOut))
                    } else if Footprint.now() > baseline + UInt64(memoryBytes) {
                        reader.cancel()
                        once.resume(.failed(.outOfMemory))
                    }
                    try? await Task.sleep(for: .milliseconds(2))
                }
            }
        }
    }

    private static func load(_ url: URL, format: MeshFormat, name: String) async throws -> PreviewRead {
        switch format {
        case .cgns:
            return PreviewRead(model: try CGNSReader.read(url))
        case .simulationCase:
            guard let loader = CaseLoaders.loader(for: url) else { throw MeshReadError.notACase }
            let loaded = try loader.load(url)
            return PreviewRead(model: loaded.mesh, timeSteps: loaded.timeSteps.count, fields: loaded.fields.count)
        default:
            return PreviewRead(model: try MeshFileReader.read(url, name: name))
        }
    }
}

/// What a watched task gives: its value, or why it was stopped.
enum Watched<Value: Sendable>: Sendable {
    case done(Value)
    case failed(PreviewFallback)
}

/// A continuation resumed once, by whichever comes first.
private final class OneShot<Value: Sendable>: Sendable {
    private let state = Mutex<(continuation: CheckedContinuation<Value, Never>?, done: Bool, early: Value?)>((nil, false, nil))

    var isDone: Bool { state.withLock(\.done) }

    func set(_ continuation: CheckedContinuation<Value, Never>) {
        let early: Value? = state.withLock { s in
            if s.done { return s.early }
            s.continuation = continuation
            return nil
        }
        if let early { continuation.resume(returning: early) }
    }

    func resume(_ value: Value) {
        let continuation: CheckedContinuation<Value, Never>? = state.withLock { s in
            guard !s.done else { return nil }
            s.done = true
            guard let c = s.continuation else {
                s.early = value
                return nil
            }
            s.continuation = nil
            return c
        }
        continuation?.resume(returning: value)
    }
}

/// The process's memory footprint (what Jetsam counts).
enum Footprint {
    static func now() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    /// The footprint now and its peak over the process's life (Metal's fixed cost included).
    static func nowAndPeak() -> (now: UInt64, peak: UInt64) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? (info.phys_footprint, UInt64(info.ledger_phys_footprint_peak)) : (0, 0)
    }
}
