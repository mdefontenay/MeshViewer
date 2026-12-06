import Foundation

/// A binary Nastran OUTPUT2 file (`.op2`, DESIGN.md §5.16), walked without a library: Fortran
/// records (`[length][bytes][length]`), 32- or 64-bit words, either byte order, MSC or NX.
///
/// The file is a header, then tables. Each table: its name, a header record, a name record, then
/// subtables (records) separated by marker triples `[-k, 1, 0]`, ended by a `0` marker. A marker is
/// a record of one word; a record's data may continue over several Fortran blocks (each one
/// announced by a positive marker). Only the lengths are read when the file is indexed: each
/// subtable is kept as the byte ranges of its blocks, read when its results are asked for.
final class OP2File: Sendable {
    /// A record's data, possibly cut into several blocks.
    struct Record: Sendable {
        let blocks: [Range<Int>]
        var byteCount: Int { blocks.reduce(0) { $0 + $1.count } }
    }

    struct Table: Sendable {
        let name: String
        /// The records after the name ones (subtables -3, -4…); empty for tables not kept.
        let records: [Record]
    }

    enum Failure: Error, Equatable {
        /// Not a binary OUTPUT2 file: its first bytes are text (`FORM=FORMATTED`).
        case formatted
        case notOP2
    }

    let file: MappedFile
    let littleEndian: Bool
    /// 4 or 8 bytes.
    let wordSize: Int
    /// The program that wrote it ("NX8.5", "MSC" for MSC's `XXXXXXXX`); nil without a header (POST -2).
    let version: String?
    let tables: [Table]
    /// The walk reached the end; false: it stopped at a table it couldn't follow (the ones before are kept).
    let isComplete: Bool

    /// Indexes the file: tables named by `keep` get their records' ranges, the others are skipped.
    init(url: URL, keep: (String) -> Bool) throws {
        let file = try MappedFile(url: url)
        self.file = file
        let bytes = file.bytes
        guard bytes.count >= 4 else { throw Failure.notOP2 }
        let first = bytes.loadUnaligned(fromByteOffset: 0, as: UInt32.self)
        if first == 4 || first == 8 {
            littleEndian = true
            wordSize = Int(first)
        } else if first.byteSwapped == 4 || first.byteSwapped == 8 {
            littleEndian = false
            wordSize = Int(first.byteSwapped)
        } else {
            let head = bytes.prefix(256)
            throw head.allSatisfy({ $0 == 0x0A || $0 == 0x0D || $0 == 0x09 || ($0 >= 0x20 && $0 < 0x7F) }) ? Failure.formatted : Failure.notOP2
        }
        var walker = Walker(bytes: bytes, little: littleEndian, word: wordSize)
        version = try walker.header()
        var tables: [Table] = []
        var complete = true
        while walker.position < bytes.count {
            guard let marker = walker.peekMarker(), marker > 0 else { break } // the closing 0, or the end
            do {
                tables.append(try walker.table(keep: keep))
            } catch {
                complete = false
                break
            }
        }
        self.tables = tables
        isComplete = complete
    }

    // MARK: - Words

    /// Word `i` of a record's data as an integer.
    func integer(_ data: UnsafeRawBufferPointer, _ i: Int) -> Int {
        Self.integer(data, i, word: wordSize, little: littleEndian)
    }

    /// Word `i` as a real number (Float32 or Float64 in the file).
    func real(_ data: UnsafeRawBufferPointer, _ i: Int) -> Double {
        if wordSize == 4 {
            let bits = data.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
            return Double(Float(bitPattern: littleEndian ? bits : bits.byteSwapped))
        }
        let bits = data.loadUnaligned(fromByteOffset: i * 8, as: UInt64.self)
        return Double(bitPattern: littleEndian ? bits : bits.byteSwapped)
    }

    static func integer(_ data: UnsafeRawBufferPointer, _ i: Int, word: Int, little: Bool) -> Int {
        if word == 4 {
            let bits = data.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
            return Int(Int32(bitPattern: little ? bits : bits.byteSwapped))
        }
        let bits = data.loadUnaligned(fromByteOffset: i * 8, as: UInt64.self)
        return Int(Int64(bitPattern: little ? bits : bits.byteSwapped))
    }

    /// Text of `count` characters from byte `offset`: 64-bit files keep 4 characters per 8-byte word.
    func text(_ data: UnsafeRawBufferPointer, offset: Int, count: Int) -> String {
        var out: [UInt8] = []
        out.reserveCapacity(count)
        if wordSize == 4 {
            out.append(contentsOf: data[offset..<min(offset + count, data.count)])
        } else {
            var p = offset
            while out.count < count, p + 4 <= data.count {
                out.append(contentsOf: data[p..<(p + 4)])
                p += 8
            }
        }
        return String(decoding: out.map { $0 < 0x20 || $0 >= 0x7F ? 0x20 : $0 }, as: UTF8.self)
            .trimmingCharacters(in: .whitespaces)
    }

    /// A record's bytes in one piece (a copy only when it spans several blocks).
    func withData<T>(_ record: Record, _ body: (UnsafeRawBufferPointer) throws -> T) rethrows -> T {
        let bytes = file.bytes
        if record.blocks.count == 1, let range = record.blocks.first {
            return try body(UnsafeRawBufferPointer(rebasing: bytes[range]))
        }
        var joined = [UInt8]()
        joined.reserveCapacity(record.byteCount)
        for range in record.blocks { joined.append(contentsOf: bytes[range]) }
        return try joined.withUnsafeBytes(body)
    }

    // MARK: - Walking

    private struct Walker {
        let bytes: UnsafeRawBufferPointer
        let little: Bool
        let word: Int
        var position = 0

        struct Broken: Error {}

        /// The next Fortran block's data range, moving past it.
        mutating func block() throws -> Range<Int> {
            guard position + 4 <= bytes.count else { throw Broken() }
            let length = Int(length(at: position))
            let start = position + 4, end = start + length
            guard length >= 0, end + 4 <= bytes.count, Int(self.length(at: end)) == length else { throw Broken() }
            position = end + 4
            return start..<end
        }

        private func length(at offset: Int) -> Int32 {
            let bits = bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
            return Int32(bitPattern: little ? bits : bits.byteSwapped)
        }

        mutating func marker() throws -> Int {
            let range = try block()
            guard range.count == word else { throw Broken() }
            return OP2File.integer(UnsafeRawBufferPointer(rebasing: bytes[range]), 0, word: word, little: little)
        }

        /// The next marker without moving; nil: the next block isn't one (or the file ends).
        func peekMarker() -> Int? {
            var copy = self
            return try? copy.marker()
        }

        mutating func expect(_ markers: [Int]) throws {
            for m in markers where try marker() != m { throw Broken() }
        }

        /// A record: its length marker, then blocks while a positive marker announces another.
        mutating func record() throws -> Record {
            _ = try marker()
            var blocks = [try block()]
            while let next = peekMarker(), next > 0 {
                _ = try marker()
                blocks.append(try block())
            }
            return Record(blocks: blocks)
        }

        /// POST -1's header (date, "NASTRAN FORT TAPE ID CODE", the version); POST -2 has none.
        mutating func header() throws -> String? {
            guard let first = peekMarker() else { throw OP2File.Failure.notOP2 }
            guard first == 3 else { return nil }
            do {
                try expect([3])
                _ = try block() // date
                try expect([7])
                _ = try block() // tape code
                let version = try record()
                try expect([-1, 0])
                let range = version.blocks[0]
                var text = [UInt8]()
                var p = range.lowerBound
                while p < range.upperBound {
                    text.append(contentsOf: bytes[p..<min(p + 4, range.upperBound)])
                    p += word == 8 ? 8 : 4
                }
                let name = String(decoding: text, as: UTF8.self).trimmingCharacters(in: .whitespaces)
                return name == "XXXXXXXX" ? "MSC" : name
            } catch {
                throw OP2File.Failure.notOP2
            }
        }

        mutating func table(keep: (String) -> Bool) throws -> Table {
            let nameRecord = try record()
            let range = nameRecord.blocks[0]
            var name = [UInt8]()
            var p = range.lowerBound
            while p < range.upperBound, name.count < 8 {
                name.append(contentsOf: bytes[p..<min(p + 4, range.upperBound)])
                p += word == 8 ? 8 : 4
            }
            let title = String(decoding: name.prefix(8), as: UTF8.self).trimmingCharacters(in: .whitespaces)
            let kept = keep(title)
            try expect([-1])
            _ = try record()
            try expect([-2, 1, 0])
            _ = try record()
            try expect([-3, 1, 0])
            var records: [Record] = []
            var k = -3
            while let next = peekMarker(), next != 0 {
                let record = try record()
                if kept { records.append(record) }
                k -= 1
                try expect([k, 1, 0])
            }
            try expect([0])
            return Table(name: title, records: records)
        }
    }
}
