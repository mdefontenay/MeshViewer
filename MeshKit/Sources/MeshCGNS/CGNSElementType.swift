/// CGNS `ElementType_t` codes (CGNS SIDS §7.3; the numbers are part of the file format).
///
/// The node count of every type is needed to walk `MIXED` connectivity, where each element is its
/// type code followed by its nodes: one missing entry (a quadratic or higher-order type) and every
/// following element is misread (Lessons §2). Higher-order elements list their corner nodes first,
/// so only the first `corners` nodes are drawn.
enum CGNSElementType {
    static let mixed = 20
    static let ngon = 22
    static let nface = 23

    struct Info {
        /// Nodes stored per element.
        let nodes: Int
        /// Corner nodes (the first ones): what's drawn.
        let corners: Int
        /// 0 node, 1 edge, 2 face, 3 cell.
        let dimension: Int
    }

    /// Fixed-size types by code; nil for NGON_n, NFACE_n, MIXED, user-defined and unknown codes.
    static func info(_ code: Int) -> Info? {
        guard code >= 0, code < table.count else { return nil }
        return table[code]
    }

    private static let table: [Info?] = {
        func bar(_ n: Int) -> Info { Info(nodes: n, corners: 2, dimension: 1) }
        func tri(_ n: Int) -> Info { Info(nodes: n, corners: 3, dimension: 2) }
        func quad(_ n: Int) -> Info { Info(nodes: n, corners: 4, dimension: 2) }
        func tetra(_ n: Int) -> Info { Info(nodes: n, corners: 4, dimension: 3) }
        func pyra(_ n: Int) -> Info { Info(nodes: n, corners: 5, dimension: 3) }
        func penta(_ n: Int) -> Info { Info(nodes: n, corners: 6, dimension: 3) }
        func hexa(_ n: Int) -> Info { Info(nodes: n, corners: 8, dimension: 3) }
        var t = [Info?](repeating: nil, count: 57)
        t[2] = Info(nodes: 1, corners: 1, dimension: 0)            // NODE
        t[3] = bar(2); t[4] = bar(3)                                // BAR_2, BAR_3
        t[5] = tri(3); t[6] = tri(6)                                // TRI_3, TRI_6
        t[7] = quad(4); t[8] = quad(8); t[9] = quad(9)              // QUAD_4, QUAD_8, QUAD_9
        t[10] = tetra(4); t[11] = tetra(10)                         // TETRA_4, TETRA_10
        t[12] = pyra(5); t[13] = pyra(14)                           // PYRA_5, PYRA_14
        t[14] = penta(6); t[15] = penta(15); t[16] = penta(18)      // PENTA_6, PENTA_15, PENTA_18
        t[17] = hexa(8); t[18] = hexa(20); t[19] = hexa(27)         // HEXA_8, HEXA_20, HEXA_27
        // 20 MIXED, 22 NGON_n, 23 NFACE_n: variable size.
        t[21] = pyra(13)                                            // PYRA_13
        t[24] = bar(4)                                              // BAR_4
        t[25] = tri(9); t[26] = tri(10)                             // TRI_9, TRI_10
        t[27] = quad(12); t[28] = quad(16)                          // QUAD_12, QUAD_16
        t[29] = tetra(16); t[30] = tetra(20)                        // TETRA_16, TETRA_20
        t[31] = pyra(21); t[32] = pyra(29); t[33] = pyra(30)        // PYRA_21, PYRA_29, PYRA_30
        t[34] = penta(24); t[35] = penta(38); t[36] = penta(40)     // PENTA_24, PENTA_38, PENTA_40
        t[37] = hexa(32); t[38] = hexa(56); t[39] = hexa(64)        // HEXA_32, HEXA_56, HEXA_64
        t[40] = bar(5)                                              // BAR_5
        t[41] = tri(12); t[42] = tri(15)                            // TRI_12, TRI_15
        t[43] = quad(16); t[44] = quad(25)                          // QUAD_P4_16, QUAD_25
        t[45] = tetra(22); t[46] = tetra(34); t[47] = tetra(35)     // TETRA_22, TETRA_34, TETRA_35
        t[48] = pyra(29); t[49] = pyra(50); t[50] = pyra(55)        // PYRA_P4_29, PYRA_50, PYRA_55
        t[51] = penta(33); t[52] = penta(66); t[53] = penta(75)     // PENTA_33, PENTA_66, PENTA_75
        t[54] = hexa(44); t[55] = hexa(98); t[56] = hexa(125)       // HEXA_44, HEXA_98, HEXA_125
        return t
    }()
}
