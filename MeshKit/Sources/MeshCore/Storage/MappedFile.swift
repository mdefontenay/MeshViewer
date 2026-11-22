import Darwin
import Foundation

/// A whole file mapped read-only into memory (DESIGN.md §5). No `Data(contentsOf:)`,
/// no intermediate buffer: readers parse straight from the kernel's file cache.
public final class MappedFile: @unchecked Sendable {
    public let url: URL
    public let bytes: UnsafeRawBufferPointer
    private let mappedLength: Int

    /// - Parameter readAhead: ask the kernel to read the whole file ahead. Pass false for formats
    ///   that skip most of the file (UGRID volume cells) and call `prefetch(_:)` for the part needed.
    public init(url: URL, readAhead: Bool = true) throws {
        self.url = url
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw MeshReadError.cannotOpen(errno: errno) }
        defer { close(fd) }

        var info = stat()
        guard fstat(fd, &info) == 0 else { throw MeshReadError.cannotOpen(errno: errno) }
        let size = Int(info.st_size)
        guard size > 0 else {
            bytes = UnsafeRawBufferPointer(start: nil, count: 0)
            mappedLength = 0
            return
        }
        guard let memory = mmap(nil, size, PROT_READ, MAP_PRIVATE, fd, 0), memory != MAP_FAILED else {
            throw MeshReadError.cannotOpen(errno: errno)
        }
        // Readers mostly stream through the file once; ask the kernel to read ahead.
        if readAhead {
            madvise(memory, size, MADV_SEQUENTIAL)
            madvise(memory, size, MADV_WILLNEED)
        }
        bytes = UnsafeRawBufferPointer(start: memory, count: size)
        mappedLength = size
    }

    deinit {
        if let base = bytes.baseAddress, mappedLength > 0 {
            munmap(UnsafeMutableRawPointer(mutating: base), mappedLength)
        }
    }

    public var count: Int { bytes.count }

    /// Asks the kernel to read the first `length` bytes ahead (the part of the file that will be read).
    public func prefetch(first length: Int) {
        guard let base = bytes.baseAddress, mappedLength > 0 else { return }
        let length = min(length, mappedLength)
        madvise(UnsafeMutableRawPointer(mutating: base), length, MADV_WILLNEED)
    }

    /// Asks the kernel to read a byte range ahead (rounded out to whole pages).
    public func prefetch(_ range: Range<Int>) {
        guard let base = bytes.baseAddress, mappedLength > 0, !range.isEmpty else { return }
        let page = Int(getpagesize())
        let start = max(0, range.lowerBound / page * page)
        let end = min(mappedLength, range.upperBound)
        guard start < end else { return }
        madvise(UnsafeMutableRawPointer(mutating: base + start), end - start, MADV_WILLNEED)
    }

    /// Read access to the bytes; the pointer is only valid while `self` is alive.
    @inline(__always)
    public var base: UnsafePointer<UInt8> {
        bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) ?? UnsafePointer(bitPattern: 1)!
    }
}
