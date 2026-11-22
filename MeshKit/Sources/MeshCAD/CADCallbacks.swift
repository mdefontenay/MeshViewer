import MeshCADBridge
import Synchronization

/// The C callbacks' context: maps each bridge call's 0…1 onto a whole operation, and carries the
/// task's cancellation to OpenCASCADE's threads (`Task.isCancelled` is false outside the task).
final class CADCallbacks: Sendable {
    private let progress: @Sendable (Double) -> Void
    private let cancelled = Atomic<Bool>(false)
    private let phase = Mutex((base: 0.0, span: 1.0, reported: 0.0))

    init(progress: @escaping @Sendable (Double) -> Void) {
        self.progress = progress
    }

    func cancel() { cancelled.store(true, ordering: .relaxed) }
    var isCancelled: Bool { cancelled.load(ordering: .relaxed) }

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
