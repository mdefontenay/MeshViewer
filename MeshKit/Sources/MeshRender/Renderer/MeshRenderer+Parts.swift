import MeshCore
import MeshShaderTypes
import simd

/// What one CAD part draws: its shape's triangles and border segments, minus hidden faces and
/// the borders that no shown face touches.
struct PlacedDraw: Equatable {
    let part: UInt32
    var triangles: [Range<Int>]
    var borders: [Range<Int>]
}

/// What's under a point of the view: a part, and on a CAD model, the face.
public struct Pick: Sendable, Equatable {
    public let part: Int
    public let face: Int?

    public init(part: Int, face: Int? = nil) {
        self.part = part
        self.face = face
    }
}

extension MeshRenderer {
    /// Shows, hides, selects parts, and hides faces of CAD parts. Writes the part table (32 bytes
    /// per part) and the lists of triangle runs to draw: geometry is never touched.
    public func setPartStates(hidden: Set<Int>, selected: Set<Int>, hiddenFaces: [Int: Set<Int>] = [:]) {
        let hiddenFaces = hiddenFaces.filter { !$0.value.isEmpty }
        guard hidden != hiddenParts || selected != selectedParts || hiddenFaces != self.hiddenFaces else { return }
        let visibilityChanged = hidden != hiddenParts
        hiddenParts = hidden
        selectedParts = selected
        self.hiddenFaces = hiddenFaces
        updatePartTable(visibilityChanged: visibilityChanged)
        // Drawn now, not at the next display pass: SwiftUI may spend a while updating the sidebar
        // first, and the 3D view shouldn't wait for it.
        drawNowIfPossible()
    }

    /// Colors the user chose for parts (sRGB), the others keep their own: the file's (with its
    /// opacity) when `usesFileColors`, else the palette's, opaque. Rewrites the part table's colors.
    public func setPartColors(_ colors: [Int: SIMD3<Float>], usesFileColors: Bool? = nil) {
        if let usesFileColors { self.usesFileColors = usesFileColors }
        guard let mesh else { return }
        let rows = mesh.parts.contents().bindMemory(to: MVPart.self, capacity: mesh.model.parts.count)
        for part in mesh.model.parts {
            let own = self.usesFileColors ? part.linearColor : PartPalette.linearColor(part.colorIndex)
            let color = colors[part.id].map(PartPalette.linear) ?? own
            rows[part.id].color = SIMD4(color, self.usesFileColors ? part.opacity : 1)
        }
        drawNowIfPossible()
    }

    /// Selected items in a CAD drawing (linear RGB): orange, clear on both white and black.
    static let drawingHighlight = Background.linear(1, 0.6, 0)

    func updatePartTable(visibilityChanged: Bool = true) {
        defer {
            updateDrawnSizes(visibilityChanged: visibilityChanged)
            if visibilityChanged { fillParts = nil } // made again by the next fill
        }
        guard let mesh else {
            drawSpans = []
            lineSpans = []
            return
        }
        let rows = mesh.parts.contents().bindMemory(to: MVPart.self, capacity: mesh.model.parts.count)
        for id in mesh.model.parts.indices {
            var flags: UInt32 = 0
            if !hiddenParts.contains(id) { flags |= UInt32(MVPartFlagVisible) }
            if selectedParts.contains(id) { flags |= UInt32(MVPartFlagSelected) }
            if hoveredPart == id { flags |= UInt32(MVPartFlagHovered) }
            rows[id].flags = flags
            // A CAD drawing ignores the file's colors: white, orange when selected, light orange
            // under the pointer.
            if mesh.model.isDrawing {
                let color = selectedParts.contains(id) ? Self.drawingHighlight
                    : hoveredPart == id ? simd_mix(SIMD3(repeating: 1), Self.drawingHighlight, SIMD3(repeating: 0.5))
                    : SIMD3(repeating: 1)
                rows[id].color = SIMD4(color, 1)
            }
        }
        if let cad = mesh.model.cad {
            placedDraws = mesh.model.parts.indices.compactMap { part in
                hiddenParts.contains(part) ? nil : Self.placedDraw(part, cad: cad, hiddenFaces: hiddenFaces[part] ?? [])
            }
            return
        }
        var spans: [TriangleRun] = []
        for run in mesh.model.triangleRuns where !hiddenParts.contains(run.part) {
            if let last = spans.last, last.first + last.count == run.first, sameTransform(last.part, run.part) {
                spans[spans.count - 1].count += run.count
            } else {
                spans.append(run)
            }
        }
        drawSpans = spans
        featureEdgeSpans = visibleSpans(featureEdges?.edges.partRanges ?? [])
        updateFillSpans()
        lineSpans = visibleSpans(mesh.model.lines?.partRanges ?? [])
    }

    /// What the visible parts draw (Auto edge hiding) and their size (edge widths).
    private func updateDrawnSizes(visibilityChanged: Bool) {
        if mesh?.model.cad != nil {
            drawnTriangles = placedDraws.reduce(0) { $0 + $1.triangles.reduce(0) { $0 + $1.count } }
            drawnFeatureEdges = placedDraws.reduce(0) { $0 + $1.borders.reduce(0) { $0 + $1.count } }
        } else {
            drawnTriangles = drawSpans.reduce(0) { $0 + $1.count }
            drawnFeatureEdges = featureEdgeSpans.reduce(0) { $0 + $1.count }
        }
        guard visibilityChanged else { return } // a selection change: same parts on screen
        let box = visibleBounds
        visibleDiagonal = max(simd_length(box.max - box.min), 1e-9)
    }

    /// The ranges of visible parts (segments by part), neighbors merged.
    private func visibleSpans(_ partRanges: [Range<Int>]) -> [Range<Int>] {
        var spans: [Range<Int>] = []
        for (part, range) in partRanges.enumerated() where !range.isEmpty && !hiddenParts.contains(part) {
            if let last = spans.last, last.upperBound == range.lowerBound {
                spans[spans.count - 1] = last.lowerBound..<range.upperBound
            } else {
                spans.append(range)
            }
        }
        return spans
    }

    static func placedDraw(_ part: Int, cad: CADStructure, hiddenFaces: Set<Int>) -> PlacedDraw {
        let shape = cad.shapes[cad.partShapes[part]]
        guard !hiddenFaces.isEmpty else {
            return PlacedDraw(part: UInt32(part), triangles: [shape.triangles], borders: [shape.borders])
        }
        func append(_ range: Range<Int>, to ranges: inout [Range<Int>]) {
            guard !range.isEmpty else { return }
            if let last = ranges.last, last.upperBound == range.lowerBound {
                ranges[ranges.count - 1] = last.lowerBound..<range.upperBound
            } else {
                ranges.append(range)
            }
        }
        var triangles: [Range<Int>] = []
        for face in shape.faces where !hiddenFaces.contains(face) {
            append(cad.triangles(ofFace: face), to: &triangles)
        }
        // A border stays while a face beside it is shown.
        var borders: [Range<Int>] = []
        let faces = cad.borderFaces.pointer
        for segment in shape.borders {
            let a = faces[2 * segment], b = faces[2 * segment + 1]
            if !hiddenFaces.contains(Int(a)) || (b != CADStructure.noFace && !hiddenFaces.contains(Int(b))) {
                append(segment..<(segment + 1), to: &borders)
            }
        }
        return PlacedDraw(part: UInt32(part), triangles: triangles, borders: borders)
    }

    /// Logs how long until the next frame is on screen (Select All, Hide All…, DESIGN.md §9).
    public func markInteraction(_ name: String, since start: ContinuousClock.Instant = .now) {
        pendingInteraction = (name, start)
    }
}
