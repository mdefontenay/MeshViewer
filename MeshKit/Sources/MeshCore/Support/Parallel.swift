import Dispatch
import Foundation

/// Data-parallel loops for readers and builders (DESIGN.md §4–5).
///
/// These are synchronous CPU loops over disjoint ranges, so they use `concurrentPerform`
/// (GCD sizes it to the cores, no task or actor hops). Callers run them from a background task.
package enum Parallel {
    package static let width = max(ProcessInfo.processInfo.activeProcessorCount, 1)

    /// Splits `0..<count` into at most `chunks` contiguous ranges of at least `minimum` elements.
    package static func ranges(_ count: Int, chunks: Int = width * 4, minimum: Int = 4096) -> [Range<Int>] {
        guard count > 0 else { return [] }
        let n = max(1, min(chunks, count / max(minimum, 1)))
        return (0..<n).map { i in (count * i / n)..<(count * (i + 1) / n) }
    }

    /// Runs `body(i)` for `i` in `0..<iterations`, in parallel, and returns the results in order.
    package static func map<T>(_ iterations: Int, _ body: (Int) -> T) -> [T] {
        guard iterations > 1 else { return iterations == 1 ? [body(0)] : [] }
        return [T](unsafeUninitializedCapacity: iterations) { buffer, initialized in
            nonisolated(unsafe) let base = buffer.baseAddress!
            withoutActuallyEscaping(body) { body in
                nonisolated(unsafe) let body = body
                DispatchQueue.concurrentPerform(iterations: iterations) { i in
                    (base + i).initialize(to: body(i))
                }
            }
            initialized = iterations
        }
    }

    /// Runs `body(i)` for `i` in `0..<iterations`, in parallel.
    package static func forEach(_ iterations: Int, _ body: (Int) -> Void) {
        guard iterations > 1 else {
            if iterations == 1 { body(0) }
            return
        }
        withoutActuallyEscaping(body) { body in
            nonisolated(unsafe) let body = body
            DispatchQueue.concurrentPerform(iterations: iterations) { i in body(i) }
        }
    }
}

/// An unsafe pointer that parallel loops may share because each iteration writes its own elements.
struct SharedPointer<T>: @unchecked Sendable {
    let base: UnsafeMutablePointer<T>
    init(_ base: UnsafeMutablePointer<T>) { self.base = base }

    @inline(__always)
    subscript(i: Int) -> T {
        get { base[i] }
        nonmutating set { base[i] = newValue }
    }
}
