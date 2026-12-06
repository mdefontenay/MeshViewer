import Darwin
import Foundation

/// A file being exported: written to a hidden temporary file beside the destination, which
/// replaces the destination only when everything is written. A cancelled or failed export
/// leaves the old file (if any) as it was.
final class ExportFile: ExportSink {
    let destination: URL
    private let temporary: URL
    private var descriptor: Int32
    private(set) var bytesWritten = 0

    init(_ destination: URL) throws {
        self.destination = destination
        let folder = destination.deletingLastPathComponent()
        temporary = folder.appending(path: ".\(destination.lastPathComponent).\(UUID().uuidString.prefix(8)).export")
        descriptor = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else { throw ExportError.cannotWrite(errno: errno) }
    }

    deinit {
        if descriptor >= 0 { discard() }
    }

    func write(_ bytes: UnsafeRawBufferPointer) throws {
        guard var p = bytes.baseAddress else { return }
        var left = bytes.count
        while left > 0 {
            let n = Darwin.write(descriptor, p, min(left, 1 << 30))
            if n < 0 {
                if errno == EINTR { continue }
                throw ExportError.cannotWrite(errno: errno)
            }
            p += n
            left -= n
        }
        bytesWritten += bytes.count
    }

    func write(_ bytes: [UInt8]) throws {
        try bytes.withUnsafeBytes { try write($0) }
    }

    func write(_ text: String) throws {
        var text = text
        try text.withUTF8 { try write(UnsafeRawBufferPointer($0)) }
    }

    /// Writes at an offset already written (a count known only at the end).
    func write(_ bytes: [UInt8], at offset: Int) throws {
        let n = bytes.withUnsafeBytes { pwrite(descriptor, $0.baseAddress, $0.count, off_t(offset)) }
        guard n == bytes.count else { throw ExportError.cannotWrite(errno: errno) }
    }

    /// Puts the file in place of the destination.
    func commit() throws {
        let result = close(descriptor)
        descriptor = -1
        guard result == 0, rename(temporary.path, destination.path) == 0 else {
            let code = errno
            unlink(temporary.path)
            throw ExportError.cannotWrite(errno: code)
        }
    }

    func discard() {
        if descriptor >= 0 { close(descriptor) }
        descriptor = -1
        unlink(temporary.path)
    }
}

/// Why an export failed, as a sentence for the alert.
public enum ExportError: Error, LocalizedError, Equatable {
    case cannotWrite(errno: Int32)
    case nothingToExport
    case polyhedraInUGRID
    case polyhedraInCGNS
    case polyhedraInMSH
    case facesSharedByMoreThanTwoCells
    case boundaryNotInCells
    case tooLarge
    case stepFailed

    public var errorDescription: String? {
        switch self {
        case .cannotWrite(let code):
            String(localized: "The file couldn’t be written: \(String(cString: strerror(code))).")
        case .nothingToExport:
            String(localized: "Nothing is shown: show some parts, or turn on Include Hidden Parts.")
        case .polyhedraInUGRID:
            String(localized: "This mesh has polyhedral cells, which UGRID can’t hold. Export it as VTU instead.")
        case .polyhedraInCGNS:
            String(localized: "This mesh has polyhedral cells, which Mesh Viewer can’t write to CGNS yet. Export it as VTU instead.")
        case .polyhedraInMSH:
            String(localized: "This mesh has polyhedral cells, which Mesh Viewer can’t write to MSH yet. Export it as VTU instead.")
        case .facesSharedByMoreThanTwoCells:
            String(localized: "Some faces are shared by more than two cells, so the mesh can’t be written with its faces.")
        case .boundaryNotInCells:
            String(localized: "The boundary faces don’t match the volume cells’ nodes, so the mesh can’t be written.")
        case .tooLarge:
            String(localized: "The mesh is too large for this format.")
        case .stepFailed:
            String(localized: "OpenCASCADE couldn’t write the STEP file.")
        }
    }
}

/// Progress of an export: a rising fraction, called on the exporting thread between batches.
public typealias ExportProgress = @Sendable (Double) -> Void

/// Work done so far against the total, reported as a fraction; checks for cancellation.
struct ExportMeter {
    let total: Double
    let report: ExportProgress
    private(set) var done = 0.0

    init(total: Int, report: @escaping ExportProgress) {
        self.total = Double(max(total, 1))
        self.report = report
    }

    mutating func advance(_ amount: Int) throws {
        try Task.checkCancellation()
        done += Double(amount)
        report(min(done / total, 1))
    }
}

/// Where `BatchWriter` puts its bytes, in order: a file, or a CGNS array (`CGNSTree`).
protocol ExportSink {
    func write(_ bytes: [UInt8]) throws
}

/// Formats items in parallel, a batch of pieces at a time, and writes each batch in order: the
/// memory used is one batch's bytes, whatever the file's size.
enum BatchWriter {
    static var batchSize: Int { Parallel.width }

    /// `0..<count` in ranges of `size` (the last one shorter): small pieces keep a batch's bytes small.
    static func ranges(_ count: Int, size: Int = 32_768) -> [Range<Int>] {
        stride(from: 0, to: count, by: size).map { $0..<min($0 + size, count) }
    }

    static func write(_ count: Int, to file: some ExportSink, meter: inout ExportMeter, work: (Int) -> Int = { _ in 1 },
                      _ format: (Int) -> [UInt8]) throws {
        var start = 0
        while start < count {
            let end = min(start + batchSize, count)
            let first = start
            let parts = Parallel.map(end - start) { format(first + $0) }
            for bytes in parts { try file.write(bytes) }
            try meter.advance((start..<end).reduce(0) { $0 + work($1) })
            start = end
        }
    }

    /// `count` items in pieces of `chunk`, formatted in parallel into one buffer per batch.
    static func write(items count: Int, chunk: Int = 32_768, to file: some ExportSink, meter: inout ExportMeter,
                      _ format: (Range<Int>, inout ByteBuffer) -> Void) throws {
        let chunks = (count + chunk - 1) / chunk
        try write(chunks, to: file, meter: &meter, work: { min(chunk, count - $0 * chunk) }) { c in
            var buffer = ByteBuffer()
            format((c * chunk)..<min((c + 1) * chunk, count), &buffer)
            return buffer.bytes
        }
    }
}

/// Bytes being formatted: text without a String per value, and little-endian binary values.
struct ByteBuffer {
    var bytes: [UInt8] = []

    init(capacity: Int = 1 << 16) {
        bytes.reserveCapacity(capacity)
    }

    @inline(__always)
    mutating func append(_ text: StaticString) {
        text.withUTF8Buffer { bytes.append(contentsOf: $0) }
    }

    mutating func append(_ text: String) {
        var text = text
        text.withUTF8 { bytes.append(contentsOf: $0) }
    }

    @inline(__always)
    mutating func append(byte: UInt8) { bytes.append(byte) }

    /// A Float32 as its shortest text that reads back the same.
    @inline(__always)
    mutating func append(_ value: Float) {
        var text = value.description // short: stored inline, no allocation
        text.withUTF8 { bytes.append(contentsOf: $0) }
    }

    /// A Float64 as its shortest text that reads back the same ("0.1", "1e-05").
    @inline(__always)
    mutating func append(_ value: Double) {
        var text = value.description
        text.withUTF8 { bytes.append(contentsOf: $0) }
    }

    /// A non-negative integer in lowercase hexadecimal (Fluent's numbers).
    @inline(__always)
    mutating func append(hex value: Int) {
        let v = UInt(value)
        var shift = 0
        while shift < 60, v >> (shift + 4) != 0 { shift += 4 }
        while true {
            let digit = UInt8((v >> shift) & 15)
            bytes.append(digit < 10 ? UInt8(ascii: "0") + digit : UInt8(ascii: "a") + digit - 10)
            if shift == 0 { break }
            shift -= 4
        }
    }

    /// A non-negative or negative integer in decimal.
    @inline(__always)
    mutating func append(_ value: Int) {
        if value < 0 { bytes.append(UInt8(ascii: "-")) }
        var v = value.magnitude
        var digits: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                     UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) =
            (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        var n = 0
        withUnsafeMutableBytes(of: &digits) { d in
            repeat {
                d[n] = UInt8(ascii: "0") + UInt8(v % 10)
                v /= 10
                n += 1
            } while v > 0
            for i in stride(from: n - 1, through: 0, by: -1) { bytes.append(d[i]) }
        }
    }

    @inline(__always)
    mutating func append<T: FixedWidthInteger>(binary value: T) {
        withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
    }

    @inline(__always)
    mutating func append(binary value: Float) { append(binary: value.bitPattern) }

    @inline(__always)
    mutating func append(binary value: Double) { append(binary: value.bitPattern) }
}
