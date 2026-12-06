import Foundation
import MeshCAD
import MeshCADTestSupport
import MeshCore
import MeshTestSupport
import Metal
import simd
import Testing
@testable import MeshRender

/// CAD models through the real render path: parts drawn as placed copies, faces picked and hidden.
@MainActor @Suite(.serialized)
struct CADRenderingTests {
    /// STEP files written once (OpenCASCADE's writer isn't thread-safe).
    static let files: [String: URL] = {
        let directory = FileManager.default.temporaryDirectory.appending(path: "MeshRenderCAD-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var files: [String: URL] = [:]
        for (name, write) in [("two-boxes.step", MCADTestWriteTwoBoxes), ("two-copies.step", MCADTestWriteTwoCopies)]
            as [(String, (UnsafePointer<CChar>) -> Bool)] {
            let url = directory.appending(path: name)
            if url.path.withCString(write) { files[name] = url }
        }
        return files
    }()

    static func setUp(_ name: String) async throws -> (MeshRenderer, Offscreen, MeshModel) {
        let url = try #require(files[name])
        let model = try await STEPReader.read(url, defaultName: name)
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        renderer.display = DisplayOptions(faces: true, featureEdges: true)
        let offscreen = try Offscreen(context: context, width: 240, height: 160)
        try offscreen.render(renderer)
        return (renderer, offscreen, model)
    }

    /// A contour on a CAD model: one value per part colors each part's own faces, and X, Y, Z are
    /// computed from the point drawn (two boxes side by side along X: blue to red across the model).
    @Test func contoursOnPlacedParts() async throws {
        let (renderer, offscreen, model) = try await Self.setUp("two-boxes.step")
        func rgb(_ part: Int) -> SIMD3<Int> {
            let at = offscreen.pixel(of: model.parts[part].bounds.center, renderer: renderer)
            let pixel = offscreen.pixels()[at.y * offscreen.width + at.x]
            return SIMD3(Int(pixel.z), Int(pixel.y), Int(pixel.x))
        }
        // Per part: part 0 at the low end, part 1 at the high end.
        let values = SharedArray<Float>(count: model.parts.count)
        for part in 0..<model.parts.count { values[part] = Float(part) }
        renderer.setContour(ContourDisplay(field: FieldData(location: .parts, values: values),
                                           scale: ContourScale(low: 0, high: Double(model.parts.count - 1), isLog: false),
                                           palette: .rainbow, bands: 0))
        try offscreen.render(renderer)
        let (first, last) = (rgb(0), rgb(model.parts.count - 1))
        #expect(first.z > first.x + 60, "part 0 \(first)")
        #expect(last.x > last.z + 60, "last part \(last)")

        // X: the model's range, colors across the model's width.
        let x = GeometryField.x.compute(model)
        #expect(x.min == model.bounds.min.x + model.origin.x && x.max == model.bounds.max.x + model.origin.x)
        renderer.setContour(ContourDisplay(field: x, scale: ContourScale(low: x.min!, high: x.max!, isLog: false),
                                           palette: .rainbow, bands: 0))
        try offscreen.render(renderer)
        let left = rgb(0), right = rgb(model.parts.count - 1)
        #expect(left.z > left.x, "left \(left)")
        #expect(right.x > right.z, "right \(right)")
    }

    @Test func hideFaceShowsWhatIsBehindItAtTheNextFrame() async throws {
        let (renderer, offscreen, model) = try await Self.setUp("two-boxes.step")
        let center = offscreen.pixel(of: model.parts[0].bounds.center, renderer: renderer)
        let front = try #require(await offscreen.pickWithFace(renderer, x: center.x, y: center.y))
        #expect(front.part == 0)
        let face = try #require(front.face)
        #expect(model.cad?.faces(ofPart: 0).contains(face) == true)

        let start = ContinuousClock.now
        renderer.setPartStates(hidden: [], selected: [], hiddenFaces: [0: [face]])
        let (commands, _) = try offscreen.render(renderer)
        let milliseconds = Double((ContinuousClock.now - start) / .microseconds(1)) / 1000
        print("Hide Face: part table + frame \(String(format: "%.2f", milliseconds)) ms (GPU \(String(format: "%.2f", (commands.gpuEndTime - commands.gpuStartTime) * 1000)) ms)")
        if SpeedPass.isOn { #expect(milliseconds < 8) } // timed only in the speed pass
        // Through the hole: the inside of the box's far face, still part 0.
        let behind = try #require(await offscreen.pickWithFace(renderer, x: center.x, y: center.y))
        #expect(behind.part == 0 && behind.face != face)

        renderer.setPartStates(hidden: [], selected: [])
        try offscreen.render(renderer)
        #expect(await offscreen.pickWithFace(renderer, x: center.x, y: center.y) == front)
    }

    @Test func aBorderGoesWhenNoFaceBesideItIsShown() async throws {
        let (renderer, _, model) = try await Self.setUp("two-boxes.step")
        let cad = try #require(model.cad)
        func segments(hiding faces: Set<Int>) -> Int {
            MeshRenderer.placedDraw(0, cad: cad, hiddenFaces: faces).borders.reduce(0) { $0 + $1.count }
        }
        let box = cad.shapes[cad.partShapes[0]]
        #expect(segments(hiding: []) == 12)
        let first = box.borders.lowerBound
        let (a, b) = (Int(cad.borderFaces[2 * first]), Int(cad.borderFaces[2 * first + 1]))
        #expect(segments(hiding: [a]) == 12) // each of its borders still has the face across
        #expect(segments(hiding: [a, b]) == 11) // their shared border goes
        #expect(segments(hiding: Set(box.faces)) == 0)
        #expect(MeshRenderer.placedDraw(0, cad: cad, hiddenFaces: Set(box.faces)).triangles.isEmpty)
        _ = renderer
    }

    @Test func copiesAreDrawnAndPickedSeparately() async throws {
        let (renderer, offscreen, model) = try await Self.setUp("two-copies.step")
        #expect(model.cad?.shapes.count == 1)
        // The middle of each copy's top face (its center is behind the near corner, on borders).
        func top(_ part: Int) -> (x: Int, y: Int) {
            let box = model.parts[part].bounds
            return offscreen.pixel(of: SIMD3(box.center.x, box.center.y, box.max.z), renderer: renderer)
        }
        for part in 0..<2 {
            let p = top(part)
            #expect(await offscreen.pick(renderer, x: p.x, y: p.y) == part)
        }
        // Hiding a face of one copy leaves the other copy whole.
        let p1 = top(1)
        let face = try #require(await offscreen.pickWithFace(renderer, x: p1.x, y: p1.y)?.face)
        renderer.setPartStates(hidden: [], selected: [], hiddenFaces: [0: [face]])
        try offscreen.render(renderer)
        #expect(await offscreen.pickWithFace(renderer, x: p1.x, y: p1.y) == Pick(part: 1, face: face))
    }

    /// The user's nose cone (`TestFiles/`, not committed): Hide Face and a frame with 289 parts
    /// drawn one by one.
    @Test(.speed, .testFiles("nose_cone_avbay.step"))
    func hideFaceOnTheNoseCone() async throws {
        let model = try await STEPReader.read(Self.noseCone, defaultName: "nose cone")
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        renderer.display = DisplayOptions(faces: true, featureEdges: true)
        let offscreen = try Offscreen(context: context, width: 2560, height: 1664)
        try offscreen.render(renderer)
        let center = offscreen.pixel(of: model.parts[0].bounds.center, renderer: renderer)
        let pick = await offscreen.pickWithFace(renderer, x: center.x, y: center.y)
        let (part, face) = (pick?.part ?? 0, pick?.face ?? model.cad!.faces(ofPart: 0).lowerBound)
        var total: [Double] = [], encode: [Double] = [], gpu: [Double] = []
        for i in 0..<10 {
            let start = ContinuousClock.now
            renderer.setPartStates(hidden: [], selected: [], hiddenFaces: i.isMultiple(of: 2) ? [part: [face]] : [:])
            let (commands, encodeMs) = try offscreen.render(renderer)
            total.append(Double((ContinuousClock.now - start) / .microseconds(1)) / 1000)
            encode.append(encodeMs)
            gpu.append((commands.gpuEndTime - commands.gpuStartTime) * 1000)
        }
        func median(_ values: [Double]) -> String { String(format: "%.2f", values.sorted()[values.count / 2]) }
        print("Hide Face, nose cone (\(model.parts.count) parts, 2560×1664): part table + frame \(median(total)) ms, CPU encode \(median(encode)) ms, GPU \(median(gpu)) ms (medians of 10)")
        #expect(total.sorted()[5] < 8)
    }

    nonisolated static let noseCone = TestFiles.url("nose_cone_avbay.step")
}
