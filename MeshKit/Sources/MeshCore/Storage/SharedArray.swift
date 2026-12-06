import Darwin

/// A fixed-size array in page-aligned memory that the CPU writes and the GPU reads directly
/// (DESIGN.md §2.1). MeshRender wraps `rawPointer`/`byteCapacity` in an `MTLBuffer` without copying.
///
/// Reference semantics on purpose: a 500 MB array must never be copied by accident.
/// Sendable under one rule: written only by its owner before it's published, or between frames
/// by the document's mutation path. Parallel builders write disjoint ranges.
public final class SharedArray<Element: BitwiseCopyable>: @unchecked Sendable {
    public let count: Int
    /// Page-aligned start of the memory.
    public let rawPointer: UnsafeMutableRawPointer
    /// Bytes reserved: `count * stride` rounded up to whole pages (at least one page).
    public let byteCapacity: Int

    /// Zero-filled memory for `count` elements. Pages are only touched (and zeroed by the kernel) when written.
    public init(count: Int) {
        precondition(count >= 0)
        self.count = count
        let bytes = max(count * MemoryLayout<Element>.stride, 1)
        let page = Int(getpagesize()) // 16 KB on Apple Silicon
        byteCapacity = (bytes + page - 1) / page * page
        let memory = mmap(nil, byteCapacity, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0)
        guard let memory, memory != MAP_FAILED else {
            fatalError("SharedArray: out of memory for \(byteCapacity) bytes")
        }
        rawPointer = memory
    }

    deinit {
        munmap(rawPointer, byteCapacity)
    }

    @inline(__always)
    public var pointer: UnsafeMutablePointer<Element> {
        rawPointer.assumingMemoryBound(to: Element.self)
    }

    public var buffer: UnsafeMutableBufferPointer<Element> {
        UnsafeMutableBufferPointer(start: pointer, count: count)
    }

    public var byteCount: Int { count * MemoryLayout<Element>.stride }

    @inline(__always)
    public subscript(index: Int) -> Element {
        get { pointer[index] }
        set { pointer[index] = newValue }
    }
}

extension SharedArray {
    /// A new array holding a copy of `elements`.
    public convenience init(_ elements: some Collection<Element>) {
        self.init(count: elements.count)
        _ = UnsafeMutableBufferPointer(start: pointer, count: count).initialize(from: elements)
    }

    /// A new shared array with the same elements (a mesh's positions kept before they're moved).
    public func copy() -> SharedArray<Element> {
        let out = SharedArray<Element>(count: count)
        out.pointer.update(from: pointer, count: count)
        return out
    }

    /// Copies the elements out (for tests and small arrays).
    public var array: [Element] { Array(buffer) }
}
