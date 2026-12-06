import Foundation

/// What a loader found in a case folder (DESIGN.md §5.10, §5.11), shown in the sidebar's Case
/// group when the case opens: a few lines (mesh, steps, fields), warnings, the regions of a
/// multi-region case, and extra results it can open in their own window (VTK files).
public struct CaseSummary: Sendable, Equatable {
    /// Results next to the case's own, found by name ("postProcessing/surfaces", "VTK").
    public struct Extra: Sendable, Equatable, Identifiable {
        public enum Kind: Sendable, Equatable {
            /// Opens through the VTK loader, in its own window (the loader recognizes it).
            case vtk
            /// Listed only: tables (`forceCoeffs`' `.dat`), or results Mesh Viewer can't open.
            case listed
        }

        /// The folder relative to the case ("postProcessing/surfaces").
        public let title: String
        /// "4 steps · SYM_2D, WING_2D", "coefficient.dat".
        public let detail: String
        /// What opens: a folder, or its `.series` / `.pvd` file.
        public let url: URL
        public let kind: Kind
        public var id: String { title }

        public init(title: String, detail: String, url: URL, kind: Kind) {
            self.title = title
            self.detail = detail
            self.url = url
            self.kind = kind
        }
    }

    /// "Decomposed: 5 processors", "6 iterations (0 to 209)", "Ma: 4 of 6 steps".
    public var lines: [String]
    /// How the files are written: "Binary, 32-bit labels, 64-bit scalars · OpenFOAM 2606".
    public var format: String?
    /// Something the user should know: a processor count that doesn't match, results in collated form.
    public var warnings: [String]
    /// A multi-region case's regions (`constant/<region>/polyMesh`), by name; empty: one mesh.
    public var regions: [String]
    /// The region shown (one of `regions`); nil: the case has one mesh.
    public var region: String?
    public var extras: [Extra]

    public init(lines: [String] = [], format: String? = nil, warnings: [String] = [], regions: [String] = [], region: String? = nil,
                extras: [Extra] = []) {
        self.lines = lines
        self.format = format
        self.warnings = warnings
        self.regions = regions
        self.region = region
        self.extras = extras
    }
}
