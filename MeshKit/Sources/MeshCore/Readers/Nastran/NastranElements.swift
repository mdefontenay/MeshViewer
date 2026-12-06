/// The element cards Mesh Viewer draws (DESIGN.md §5.15), by how: shells as faces, solids by
/// their outer faces (and volume cells), line elements as lines, rigid elements and MPCs as thin
/// lines from their first grid to the others, CONM2 as points. Higher-order elements keep their corners.
public enum NastranElementKind: UInt8, Sendable, CaseIterable {
    case ctria3, ctria6, cquad4, cquad8
    case ctetra, cpyram, cpenta, chexa
    case cbar, cbeam, crod, conrod, cbush, celas1, celas2
    case rbe2, rbe3, mpc
    case conm2

    enum Shape { case shell, solid, line, rigid, point }

    var shape: Shape {
        switch self {
        case .ctria3, .ctria6, .cquad4, .cquad8: .shell
        case .ctetra, .cpyram, .cpenta, .chexa: .solid
        case .cbar, .cbeam, .crod, .conrod, .cbush, .celas1, .celas2: .line
        case .rbe2, .rbe3, .mpc: .rigid
        case .conm2: .point
        }
    }

    public var cardName: String {
        switch self {
        case .ctria3: "CTRIA3"
        case .ctria6: "CTRIA6"
        case .cquad4: "CQUAD4"
        case .cquad8: "CQUAD8"
        case .ctetra: "CTETRA"
        case .cpyram: "CPYRAM"
        case .cpenta: "CPENTA"
        case .chexa: "CHEXA"
        case .cbar: "CBAR"
        case .cbeam: "CBEAM"
        case .crod: "CROD"
        case .conrod: "CONROD"
        case .cbush: "CBUSH"
        case .celas1: "CELAS1"
        case .celas2: "CELAS2"
        case .rbe2: "RBE2"
        case .rbe3: "RBE3"
        case .mpc: "MPC"
        case .conm2: "CONM2"
        }
    }

    /// Corners kept (fixed-size elements).
    var corners: Int {
        switch self {
        case .ctria3, .ctria6: 3
        case .cquad4, .cquad8, .ctetra: 4
        case .cpyram: 5
        case .cpenta: 6
        case .chexa: 8
        default: 0
        }
    }

    /// Elements without a property: one part per card type, after the property parts. Negative part keys.
    var ownPartKey: Int32? {
        switch self {
        case .conrod: -1
        case .celas2: -2
        case .rbe2: -3
        case .rbe3: -4
        case .mpc: -5
        case .conm2: -6
        default: nil
        }
    }

    /// The property card these elements usually refer to, for a part whose property isn't in the file.
    var propertyCard: String {
        switch self {
        case .ctria3, .ctria6, .cquad4, .cquad8: "PSHELL"
        case .ctetra, .cpyram, .cpenta, .chexa: "PSOLID"
        case .cbar: "PBAR"
        case .cbeam: "PBEAM"
        case .crod: "PROD"
        case .cbush: "PBUSH"
        case .celas1: "PELAS"
        default: cardName
        }
    }

    static func partName(ofKey key: Int32) -> String {
        allCases.first { $0.ownPartKey == key }?.cardName ?? ""
    }

    /// Cards that are elements too but aren't drawn: counted under the parts list. Element cards
    /// start with C (but coordinate systems and CEND), plus the other rigid elements and CONM1.
    static func isOtherElement(_ name: NastranName) -> Bool {
        let text = name.text
        if text.hasPrefix("CORD") || text == "CEND" || text.isEmpty { return false }
        if text.hasPrefix("C") { return true }
        return ["RBAR", "RBAR1", "RBE1", "RROD", "RSPLINE", "RTRPLT", "RTRPLT1", "RJOINT", "PLOTEL"].contains(text)
    }
}
