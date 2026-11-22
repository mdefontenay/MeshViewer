import MeshCore
import MeshShaderTypes
import QuartzCore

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
        hiddenParts = hidden
        selectedParts = selected
        self.hiddenFaces = hiddenFaces
        updatePartTable()
        // Drawn now, not at the next display pass: SwiftUI may spend a while updating the sidebar
        // first, and the 3D view shouldn't wait for it.
        drawNowIfPossible()
    }

    /// Selected items in a CAD drawing (linear RGB): orange, clear on both white and black.
    static let drawingHighlight = Background.linear(1, 0.6, 0)

    func updatePartTable() {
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
            rows[id].flags = flags
            // A CAD drawing ignores the file's colors: white, and orange when selected.
            if mesh.model.isDrawing {
                rows[id].color = SIMD4(selectedParts.contains(id) ? Self.drawingHighlight : SIMD3(repeating: 1), 1)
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
            if let last = spans.last, last.first + last.count == run.first {
                spans[spans.count - 1].count += run.count
            } else {
                spans.append(run)
            }
        }
        drawSpans = spans
        featureEdgeSpans = visibleSpans(featureEdges?.edges.partRanges ?? [])
        lineSpans = visibleSpans(mesh.model.lines?.partRanges ?? [])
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

    /// The visible part (and CAD face) under a point of the view (points, y up) in the last
    /// frame, or nil. Hidden parts and faces are never drawn, so they're never picked.
    public func pick(atViewPoint point: CGPoint, completion: @escaping @MainActor (Pick?) -> Void) {
        guard let view, view.bounds.width > 0, view.bounds.height > 0 else {
            completion(nil)
            return
        }
        let scaleX = Double(view.drawableSize.width) / Double(view.bounds.width)
        let scaleY = Double(view.drawableSize.height) / Double(view.bounds.height)
        let x = Int(Double(point.x) * scaleX)
        let y = Int((Double(view.bounds.height) - Double(point.y)) * scaleY) // textures start at the top
        let start = ContinuousClock.now
        partIDs.pick(x: x, y: y) { part in
            let ms = Self.milliseconds(since: start)
            Diagnostics.log.info("Pick: \(ms, format: .fixed(precision: 2)) ms")
            completion(part)
        }
    }

    /// Reads the part at a pixel of the last frame (texture coordinates, y down). For tests.
    public func pick(pixelX x: Int, y: Int, completion: @escaping @MainActor (Pick?) -> Void) {
        partIDs.pick(x: x, y: y, completion: completion)
    }

    /// Logs how long until the next frame is on screen (Select All, Hide All…, DESIGN.md §9).
    public func markInteraction(_ name: String) {
        pendingInteraction = (name, ContinuousClock.now)
    }
}
