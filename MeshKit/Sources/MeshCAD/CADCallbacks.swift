import MeshCADBridge
import Synchronization

/// The C callbacks' context: maps each bridge call's 0…1 onto a whole operation, and carries the
/// task's cancellation to OpenCASCADE's threads (`Task.isCancelled` is false outside the task).
final class CADCallbacks: Sendable {
    private let progress: @Sendable (Double) -> Void
    private let cancelled = Atomic<Bool>(false)
    private let phase = Mutex((base: 0.0, span: 1.0, reported: 0.0))
    /// A preview's stop (its budget ran out), seen by OpenCASCADE like a cancellation.
    private let stop: CADStop?

    init(progress: @escaping @Sendable (Double) -> Void, stop: CADStop? = nil) {
        self.progress = progress
        self.stop = stop
    }

    func cancel() { cancelled.store(true, ordering: .relaxed) }
    var isCancelled: Bool { cancelled.load(ordering: .relaxed) || stop?.isStopped == true }

    /// Reports the fraction of the whole operation, never going back.
    func report(_ fraction: Double) {
        let rising = phase.withLock { phase -> Bool in
            guard fraction > phase.reported else { return false }
            phase.reported = fraction
            return true
        }
        if rising { progress(fraction) }
    }

    /// Runs a bridge call whose progress covers `base ..< base + span` of the operation.
    func withPhase<T>(base: Double, span: Double, _ body: (MCADCallbacks) -> T) -> T {
        phase.withLock { $0.base = base; $0.span = span }
        return withExtendedLifetime(self) {
            body(MCADCallbacks(
                context: Unmanaged.passUnretained(self).toOpaque(),
                progress: { context, fraction in
                    let callbacks = Unmanaged<CADCallbacks>.fromOpaque(context!).takeUnretainedValue()
                    let (base, span) = callbacks.phase.withLock { ($0.base, $0.span) }
                    callbacks.report(base + span * min(max(fraction, 0), 1))
                },
                isCancelled: { context in
                    Unmanaged<CADCallbacks>.fromOpaque(context!).takeUnretainedValue().isCancelled
                }))
        }
    }
}

/// Stops a preview's meshing from any thread, keeping what's meshed (DESIGN.md §6).
public final class CADStop: Sendable {
    private let flag = Atomic<Bool>(false)

    public init() {}

    public func stop() { flag.store(true, ordering: .relaxed) }
    public var isStopped: Bool { flag.load(ordering: .relaxed) }
}
