import Darwin
import Foundation

/// A whole file mapped read-only into memory (DESIGN.md §5). No `Data(contentsOf:)`,
/// no intermediate buffer: readers parse straight from the kernel's file cache.
public final class MappedFile: @unchecked Sendable {
    public let url: URL
    public let bytes: UnsafeRawBufferPointer
    private let mappedLength: Int
    /// Kept open so `isUnchanged` can check the file itself, wherever it has moved.
    private let descriptor: Int32
    private let modified: timespec

    /// - Parameter readAhead: ask the kernel to read the whole file ahead. Pass false for formats
    ///   that skip most of the file (UGRID volume cells) and call `prefetch(_:)` for the part needed.
    public init(url: URL, readAhead: Bool = true) throws {
        self.url = url
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw MeshReadError.cannotOpen(errno: errno) }
        var info = stat()
        guard fstat(fd, &info) == 0 else {
            close(fd)
            throw MeshReadError.cannotOpen(errno: errno)
        }
        descriptor = fd
        modified = info.st_mtimespec
        let size = Int(info.st_size)
        guard size > 0 else {
            bytes = UnsafeRawBufferPointer(start: nil, count: 0)
            mappedLength = 0
            return
        }
        guard let memory = mmap(nil, size, PROT_READ, MAP_PRIVATE, fd, 0), memory != MAP_FAILED else {
            let code = errno
            close(fd)
            throw MeshReadError.cannotOpen(errno: code)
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
        close(descriptor)
    }

    /// False if the file was written to since it was mapped. Reading a mapped page past a new,
    /// shorter end crashes (SIGBUS), so readers that come back later (volume cells) check first
    /// (Lessons §2). A file replaced by a new one (a save) leaves this mapping intact.
    public var isUnchanged: Bool {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return false }
        return Int(info.st_size) == mappedLength && info.st_mtimespec.tv_sec == modified.tv_sec
            && info.st_mtimespec.tv_nsec == modified.tv_nsec
    }

    public var count: Int { bytes.count }

    /// Reads a byte range into the file cache with large sequential reads (4 MB `pread`s, in
    /// parallel), so the mapping finds its pages there: reading a cold file through the mapping
    /// faults 16 KB at a time, several times slower (Lessons §2, Tecplot).
    public func readIntoCache(_ range: Range<Int>) {
        let range = max(0, range.lowerBound)..<min(mappedLength, range.upperBound)
        guard !range.isEmpty else { return }
        let step = 4 << 20, fd = descriptor
        let pieces = (range.count + step - 1) / step
        Parallel.forEach(pieces) { i in
            let start = range.lowerBound + i * step, length = min(step, range.upperBound - start)
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: length, alignment: 16_384)
            defer { buffer.deallocate() }
            _ = pread(fd, buffer, length, off_t(start))
        }
    }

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
