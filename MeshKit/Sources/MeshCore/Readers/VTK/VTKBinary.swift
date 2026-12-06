import Compression
import Foundation
import zlib

/// Base64 text decoded a few bytes at a time (DESIGN.md §5.14): VTK writes an array's size header
/// and its data either as one stream or as two, the first padded with "=", so a "=" ends a group
/// and decoding goes on with the next one. Spaces and line ends are skipped.
struct Base64Stream {
    private var p: UnsafePointer<UInt8>
    private let end: UnsafePointer<UInt8>
    /// Bytes decoded from the last group and not handed out yet.
    private var pending: (UInt8, UInt8, UInt8) = (0, 0, 0)
    private var pendingCount = 0
    private var pendingAt = 0

    init(_ base: UnsafePointer<UInt8>, _ range: Range<Int>) {
        p = base + range.lowerBound
        end = base + range.upperBound
    }

    /// At most the bytes the text left can hold.
    var remainingBound: Int { (end - p) / 4 * 3 + 3 }

    private static let table: [UInt8] = {
        var t = [UInt8](repeating: 0xFF, count: 256)
        for (i, c) in "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8.enumerated() { t[Int(c)] = UInt8(i) }
        t[Int(UInt8(ascii: "="))] = 0xFE
        return t
    }()

    /// Decodes `count` bytes into `out`; returns how many it could (fewer at the end of the text).
    mutating func read(into out: UnsafeMutableRawPointer, count: Int) -> Int {
        var n = 0
        let o = out.assumingMemoryBound(to: UInt8.self)
        while n < count, pendingAt < pendingCount {
            o[n] = pendingAt == 0 ? pending.0 : pendingAt == 1 ? pending.1 : pending.2
            pendingAt += 1
            n += 1
        }
        Self.table.withUnsafeBufferPointer { t in
            // Whole groups straight into the output while 3 bytes fit.
            while count - n >= 3 {
                guard let (bytes, a, b, c) = nextGroup(t) else { return }
                o[n] = a
                if bytes > 1 { o[n + 1] = b }
                if bytes > 2 { o[n + 2] = c }
                n += bytes
            }
            while n < count {
                guard let (bytes, a, b, c) = nextGroup(t) else { return }
                pending = (a, b, c)
                pendingCount = bytes
                pendingAt = 0
                while n < count, pendingAt < pendingCount {
                    o[n] = pendingAt == 0 ? pending.0 : pendingAt == 1 ? pending.1 : pending.2
                    pendingAt += 1
                    n += 1
                }
            }
        }
        return n
    }

    /// The next group of 4 characters: 1 to 3 bytes; nil at the end or on a character that isn't base64.
    @inline(__always)
    private mutating func nextGroup(_ t: UnsafeBufferPointer<UInt8>) -> (Int, UInt8, UInt8, UInt8)? {
        var v: (UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0)
        var k = 0, padding = 0
        while k < 4 {
            guard p < end else { return nil }
            let c = p.pointee
            p += 1
            if c <= 0x20 { continue }
            let d = t[Int(c)]
            if d == 0xFF { return nil }
            if d == 0xFE { padding += 1 }
            let value = d == 0xFE ? 0 : UInt32(d)
            switch k {
            case 0: v.0 = value
            case 1: v.1 = value
            case 2: v.2 = value
            default: v.3 = value
            }
            k += 1
        }
        let word = v.0 << 18 | v.1 << 12 | v.2 << 6 | v.3
        return (3 - padding, UInt8(word >> 16), UInt8(truncatingIfNeeded: word >> 8), UInt8(truncatingIfNeeded: word))
    }
}

/// One compressed block of an XML file (DESIGN.md §5.14): zlib (VTK's default), LZ4 (raw block)
/// and LZMA (xz), the last two through the system's Compression framework.
enum VTKDecompression {
    /// Returns the bytes written (the block's size when it went well).
    static func decode(_ source: UnsafeRawPointer, count: Int, into out: UnsafeMutablePointer<UInt8>, capacity: Int,
                       compressor: VTKCompressor) -> Int {
        guard capacity > 0 else { return 0 }
        switch compressor {
        case .zlib:
            var length = uLongf(capacity)
            let status = uncompress(out, &length, source.assumingMemoryBound(to: Bytef.self), uLong(count))
            return status == Z_OK ? Int(length) : -1
        case .lz4:
            return compression_decode_buffer(out, capacity, source.assumingMemoryBound(to: UInt8.self), count, nil, COMPRESSION_LZ4_RAW)
        case .lzma:
            return compression_decode_buffer(out, capacity, source.assumingMemoryBound(to: UInt8.self), count, nil, COMPRESSION_LZMA)
        }
    }
}
