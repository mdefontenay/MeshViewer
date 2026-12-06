import Foundation

/// Writes small Nastran OUTPUT2 files (DESIGN.md §5.16) the way Nastran does: Fortran records,
/// 32- or 64-bit words, either byte order (64-bit text 4 characters per word, as NX writes it).
public enum TestOP2Files {
    /// One result set of an OUGV1 table: its analysis code (1 static, 2 modes, 6 transient), its
    /// header's words 5 and 6 (mode and eigenvalue, or the time) and each grid's six values.
    public struct ResultSet {
        public var analysis: Int
        public var word5: Double
        public var word6: Double
        public var subtitle: String
        public var grids: [(id: Int, values: [Double])]

        public init(analysis: Int = 1, word5: Double = 1, word6: Double = 0, subtitle: String = "",
                    grids: [(id: Int, values: [Double])]) {
            self.analysis = analysis
            self.word5 = word5
            self.word6 = word6
            self.subtitle = subtitle
            self.grids = grids
        }
    }

    /// A 2 × 1 plate of two CQUAD4 (grids 1–6, subcase 1 "Pull") in a new folder, with `sets` as
    /// its `.op2` next to it (same name); returns the `.bdf`.
    public static func plate(_ sets: [ResultSet], bigEndian: Bool = false, wide: Bool = false) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "TestOP2-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bdf = folder.appending(path: "plate.bdf"), op2 = folder.appending(path: "plate.op2")
        try """
            SOL 101
            CEND
            SUBCASE 1
              SUBTITLE = Pull
            BEGIN BULK
            GRID,1,,0.,0.,0.
            GRID,2,,1.,0.,0.
            GRID,3,,2.,0.,0.
            GRID,4,,0.,1.,0.
            GRID,5,,1.,1.,0.
            GRID,6,,2.,1.,0.
            CQUAD4,1,1,1,2,5,4
            CQUAD4,2,1,2,3,6,5
            PSHELL,1,1,0.1
            MAT1,1,7e10,,0.3
            ENDDATA
            """.write(to: bdf, atomically: true, encoding: .utf8)
        try write(sets, to: op2, bigEndian: bigEndian, wide: wide)
        return bdf
    }

    public static func write(_ sets: [ResultSet], to url: URL, bigEndian: Bool = false, wide: Bool = false) throws {
        var out = Data()
        let word = wide ? 8 : 4
        func raw32(_ v: Int) {
            let x = UInt32(bitPattern: Int32(v))
            withUnsafeBytes(of: bigEndian ? x.bigEndian : x.littleEndian) { out.append(contentsOf: $0) }
        }
        func wordBytes(_ v: Int) -> Data {
            var d = Data()
            if wide {
                let x = UInt64(bitPattern: Int64(v))
                withUnsafeBytes(of: bigEndian ? x.bigEndian : x.littleEndian) { d.append(contentsOf: $0) }
            } else {
                let x = UInt32(bitPattern: Int32(v))
                withUnsafeBytes(of: bigEndian ? x.bigEndian : x.littleEndian) { d.append(contentsOf: $0) }
            }
            return d
        }
        func realBytes(_ v: Double) -> Data {
            var d = Data()
            if wide {
                let x = v.bitPattern
                withUnsafeBytes(of: bigEndian ? x.bigEndian : x.littleEndian) { d.append(contentsOf: $0) }
            } else {
                let x = Float(v).bitPattern
                withUnsafeBytes(of: bigEndian ? x.bigEndian : x.littleEndian) { d.append(contentsOf: $0) }
            }
            return d
        }
        /// Text, 4 characters per word (padded to `length` characters).
        func textBytes(_ s: String, length: Int) -> Data {
            let chars = Array((s + String(repeating: " ", count: max(length - s.count, 0))).utf8.prefix(length))
            var d = Data()
            for i in stride(from: 0, to: chars.count, by: 4) {
                d.append(contentsOf: chars[i..<min(i + 4, chars.count)])
                if wide { d.append(contentsOf: [0x20, 0x20, 0x20, 0x20]) }
            }
            return d
        }
        func block(_ data: Data) {
            raw32(data.count)
            out.append(data)
            raw32(data.count)
        }
        func marker(_ v: Int) { block(wordBytes(v)) }
        func record(_ data: Data) {
            marker(data.count / word)
            block(data)
        }

        // Header: date, tape code, version.
        marker(3)
        block(wordBytes(12) + wordBytes(5) + wordBytes(26))
        marker(7)
        block(textBytes("NASTRAN FORT TAPE ID CODE - ", length: 28))
        record(textBytes("NX2027.1", length: 8))
        marker(-1)
        marker(0)

        // OUGV1.
        record(textBytes("OUGV1", length: 8))
        marker(-1)
        record((0..<7).reduce(Data()) { d, k in d + wordBytes([101, 0, 1, 0, 0, 0, 3][k]) })
        marker(-2); marker(1); marker(0)
        record(textBytes("OUGV1", length: 8))
        marker(-3); marker(1); marker(0)
        var k = -3
        for set in sets {
            var header = Data()
            var words = [Int](repeating: 0, count: 50)
            words[0] = set.analysis * 10 + 1
            words[1] = 1 // displacements, SORT1 real
            words[3] = 1 // subcase
            words[8] = 1 // real
            words[9] = 8 // words per grid
            for w in 0..<50 {
                if w == 4, set.analysis != 1, set.analysis != 2, set.analysis != 8 {
                    header += realBytes(set.word5)
                } else if w == 4 {
                    header += wordBytes(Int(set.word5))
                } else if w == 5 {
                    header += realBytes(set.word6)
                } else {
                    header += wordBytes(words[w])
                }
            }
            header += textBytes("TEST RUN", length: 128) + textBytes(set.subtitle, length: 128) + textBytes("", length: 128)
            record(header)
            k -= 1
            marker(k); marker(1); marker(0)
            var data = Data()
            for grid in set.grids {
                data += wordBytes(grid.id * 10 + 1) + wordBytes(1)
                for v in grid.values.prefix(6) { data += realBytes(v) }
            }
            record(data)
            k -= 1
            marker(k); marker(1); marker(0)
        }
        marker(0)
        marker(0)
        try out.write(to: url)
    }
}
