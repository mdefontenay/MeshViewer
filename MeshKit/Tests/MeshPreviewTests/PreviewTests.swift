import CoreGraphics
import Foundation
import MeshCore
import simd
import MeshTestSupport
import Testing
@testable import MeshPreview

/// Previews of every format (DESIGN.md §6): drawn, in the budget, falling back rather than
/// going over it, and framed in 2D or 3D. Images 256 × 256 points at 1×.
@Suite struct PreviewTests {
    static let size = CGSize(width: 256, height: 256)
    /// The normal pass runs tests side by side: the footprint is the whole process's, so the
    /// memory watch gets room here; the speed pass checks the real budget, one test at a time.
    static let roomy = PreviewBudget(time: .seconds(10), memoryBytes: 4 << 30)

    @Test(arguments: try PreviewFixtures.all())
    func everyFormatIsDrawn(_ file: (name: String, url: URL)) async throws {
        let preview = await PreviewFixtures.render(file.url, size: Self.size, budget: Self.roomy, transparent: true)
        #expect(preview.kind == .surface, "\(file.name): \(String(describing: preview.fallback))")
        // Transparent around the model, but for a drawing's black.
        if let image = preview.image {
            let pixels = PreviewPixels(image)
            #expect(pixels.alpha(0, 0) == (file.name == "DXF" ? 255 : 0), "\(file.name)")
        }
        #expect((preview.image?.width ?? 0) == 256 && (preview.image?.height ?? 0) == 256)
        let drawn = try PreviewPixels(#require(preview.image)).drawn()
        #expect(drawn.count > 1000, "\(file.name): \(drawn.count) pixels drawn")
        #expect(preview.timings.total < 2000, "\(file.name): \(preview.timings.total) ms")
        #expect(preview.info.drawnTriangles > 0 || file.name == "DXF")
        #expect(preview.info.partCount ?? 0 > 0)
    }

    @Test func corruptFilesGetNoPreviewQuickly() async throws {
        var noise = Data(count: 4096)
        for i in noise.indices { noise[i] = UInt8(truncatingIfNeeded: i &* 2_654_435_761 >> 7) }
        for name in ["noise.stl", "noise.obj", "noise.ugrid", "noise.lb8.ugrid", "noise.msh", "noise.step", "noise.cgns",
                     "noise.dxf", "noise.dat", "noise.vtu", "noise.vtk", "empty.stl", "noise.foam", "noise.xyz"] {
            let url = try PreviewFixtures.write(name, name.hasPrefix("empty") ? Data() : noise)
            let preview = await PreviewFixtures.render(url, size: Self.size, budget: Self.roomy)
            #expect(preview.kind == .none, "\(name)")
            #expect(preview.timings.total < 500, "\(name): \(preview.timings.total) ms")
            #expect(preview.image == nil)
        }
    }

    @Test func aMissingFileGetsNoPreview() async {
        let preview = await PreviewFixtures.render(URL(filePath: "/nonexistent/wing.stl"), size: Self.size)
        #expect(preview.kind == .none)
    }

    /// A binary STL whose triangles would need more memory than the budget is planned for the
    /// simplified surface, not read (the image itself: `PreviewSpeedTests`, the footprint must be ours alone).
    @Test func aHeavySTLIsPlannedForDecimation() throws {
        let url = try TestMeshes.torusSTL(triangles: 2_000_000)
        let plan = try #require(PreviewPlan.estimate(url, format: .stl, fileBytes: 84 + 50 * 2_000_810))
        #expect(plan.overrun(.standard) == .wouldNeedTooMuchMemory)
        let model = try #require(try DecimatedSTL.read(url, name: "torus"))
        #expect(model.triangleCount > 100_000 && model.triangleCount <= DecimatedSTL.maxTriangles)
        // The snapped corners are shared again: about half as many nodes as triangles, as on a closed surface.
        #expect(Double(model.nodeCount) / Double(model.triangleCount) < 0.6)
    }

    /// Clustering keeps at most the cap whatever the grid starts at (coarser cells), and the bounds.
    @Test func decimationKeepsTheCapAndTheBounds() throws {
        let url = try TestMeshes.facetedTorusSTL(triangles: 1_500_000)
        let whole = try MeshFileReader.read(url)
        let model = try #require(try DecimatedSTL.read(url, name: "torus", maxTriangles: 50_000))
        #expect(model.triangleCount <= 50_000 && model.triangleCount > 10_000)
        let a = whole.fileBounds, b = model.fileBounds
        #expect(simd_length(a.min - b.min) < a.radius * 0.02 && simd_length(a.max - b.max) < a.radius * 0.02)
    }

    /// Any other format over the budget: no preview at once, with the header's counts.
    @Test func aHeavyVolumeMeshGetsNoPreview() async throws {
        let url = try TestMeshes.hexBoxUGRID(cellsPerSide: 60)
        let preview = await PreviewFixtures.render(url, size: Self.size,
                                                      budget: PreviewBudget(time: .seconds(10), memoryBytes: 1 << 20))
        #expect(preview.kind == .none)
        #expect(preview.fallback == .wouldNeedTooMuchMemory)
        #expect(preview.info.nodeCount == 61 * 61 * 61)
        #expect(preview.info.cellCount == 60 * 60 * 60)
        #expect(preview.timings.total < 100)
    }

    /// The watch during the read: past the deadline or the footprint, it returns at once.
    @Test func aReadOverItsDeadlineIsCancelled() async throws {
        let url = try TestMeshes.torusSTL(triangles: 1_000_000)
        let start = ContinuousClock.now
        let outcome = await PreviewRead.read(url, format: .stl, name: "torus", deadline: start + .milliseconds(1),
                                             memoryBytes: 4 << 30)
        guard case .failed(let reason) = outcome else { Issue.record("read anyway"); return }
        #expect(reason == .timedOut)
        #expect(ContinuousClock.now - start < .milliseconds(50))
    }

    /// A Nastran model with its `.op2` beside it: the preview is the model as written (DESIGN.md §5.16).
    @Test func aNastranPreviewStaysUndeformed() async throws {
        let bdf = try TestOP2Files.plate([.init(grids: (1...6).map { (id: $0, values: [1.0, 1, 1, 0, 0, 0]) })])
        let outcome = await PreviewRead.read(bdf, format: .nastran, name: "plate", deadline: .now + .seconds(10), memoryBytes: 1 << 30)
        guard case .done(let read) = outcome else { Issue.record("not read"); return }
        #expect(read.model.fields == nil)
        #expect(read.model.bounds.size.z == 0) // flat, as written
    }

    @Test func aReadOverItsMemoryIsCancelled() async throws {
        let url = try TestMeshes.torusSTL(triangles: 1_000_000)
        let outcome = await PreviewRead.read(url, format: .stl, name: "torus", deadline: .now + .seconds(10),
                                             memoryBytes: 1 << 20)
        guard case .failed(let reason) = outcome else { Issue.record("read anyway"); return }
        #expect(reason == .outOfMemory)
    }

    // MARK: - Framing

    /// 2D: straight at the plane, no background, so a flat square fills its box on screen, centered.
    @Test func aFlatMeshIsSeenStraightOnClear() async throws {
        let preview = await PreviewFixtures.render(try PreviewFixtures.flatGridOBJ(), size: Self.size, budget: Self.roomy,
                                                   transparent: true)
        #expect(preview.info.isFlat)
        let pixels = try PreviewPixels(#require(preview.image))
        #expect(pixels.alpha(0, 0) == 0)
        let d = pixels.drawn()
        let boxArea = (d.maxX - d.minX + 1) * (d.maxY - d.minY + 1)
        #expect(Double(d.count) / Double(boxArea) > 0.97, "a square seen straight on fills its box")
        #expect(abs(d.maxX - d.minX - (d.maxY - d.minY)) <= 2, "and stays square")
        #expect(abs((d.minX + d.maxX) / 2 - 128) <= 2 && abs((d.minY + d.maxY) / 2 - 128) <= 2)
        #expect(d.maxX - d.minX > 128, "framed to the image")
    }

    /// 3D: isometric on the neutral gray, so a cube shows as a hexagon (~3/4 of its box), centered.
    @Test func aSolidIsSeenIsometricOnGray() async throws {
        let preview = await PreviewFixtures.render(try PreviewFixtures.plyCube(), size: Self.size, budget: Self.roomy)
        #expect(!preview.info.isFlat)
        let pixels = try PreviewPixels(#require(preview.image))
        let corner = pixels.rgb(0, 0)
        #expect(corner.x > 120 && corner.x < 220 && abs(corner.x - corner.z) < 12, "neutral gray: \(corner)")
        let d = pixels.drawn()
        let fill = Double(d.count) / Double((d.maxX - d.minX + 1) * (d.maxY - d.minY + 1))
        #expect(fill > 0.65 && fill < 0.85, "a hexagon: \(fill)")
        #expect(abs((d.minX + d.maxX) / 2 - 128) <= 3 && abs((d.minY + d.maxY) / 2 - 128) <= 3)
    }

    @Test func aDrawingIsWhiteOnBlack() async throws {
        let preview = await PreviewFixtures.render(try PreviewFixtures.squareDXF(), size: Self.size, budget: Self.roomy)
        #expect(preview.kind == .surface)
        #expect(preview.info.isFlat)
        let pixels = try PreviewPixels(#require(preview.image))
        #expect(pixels.rgb(0, 0) == SIMD3(0, 0, 0))
        // The diagonal's middle (the image's center) is a bright line.
        let center = (0..<5).flatMap { dy in (0..<5).map { dx in pixels.rgb(126 + dx, 126 + dy) } }.max { $0.x < $1.x }
        #expect((center?.x ?? 0) > 180)
    }

    /// Previews leave ~1/5 more room around the model than the app's fit; a drawing doesn't.
    @Test func previewsLeaveRoomAroundTheModel() async throws {
        let preview = await PreviewFixtures.render(try PreviewFixtures.flatGridOBJ(), size: Self.size, budget: Self.roomy,
                                                   transparent: true)
        let d = try PreviewPixels(#require(preview.image)).drawn()
        let span = Double(d.maxY - d.minY + 1) / 256
        #expect(abs(span - 1 / (1.05 * 1.2)) < 0.03, "the square spans \(span) of the image")
    }

    /// A drawing keeps its black background even when the others are transparent.
    @Test func aDrawingKeepsItsBlackWhenTransparent() async throws {
        let preview = await PreviewFixtures.render(try PreviewFixtures.squareDXF(), size: Self.size, budget: Self.roomy,
                                                   transparent: true)
        let pixels = try PreviewPixels(#require(preview.image))
        #expect(pixels.alpha(0, 0) == 255 && pixels.rgb(0, 0) == SIMD3(0, 0, 0))
    }

    /// A coarse mesh shows its cells: darker lines between the faces of a flat 8 × 8 grid, at the
    /// grid's lines, than in the cells' middles.
    @Test func aCoarseMeshShowsItsMeshEdges() async throws {
        let preview = await PreviewFixtures.render(try PreviewFixtures.flatGridOBJ(), size: Self.size, budget: Self.roomy,
                                                   transparent: true)
        let pixels = try PreviewPixels(#require(preview.image))
        let d = pixels.drawn()
        let cell = Double(d.maxX - d.minX) / 8
        func brightness(_ x: Double) -> Int { let c = pixels.rgb(Int(x.rounded()), (d.minY + d.maxY) / 2); return c.x + c.y + c.z }
        let lines = (1..<8).map { brightness(Double(d.minX) + Double($0) * cell) }
        let middles = (0..<8).map { brightness(Double(d.minX) + (Double($0) + 0.5) * cell) }
        #expect(Double(lines.reduce(0, +)) / 7 < Double(middles.reduce(0, +)) / 8 * 0.9, "lines \(lines) middles \(middles)")
    }

    @Test func transparentLeavesTheBackgroundClear() async throws {
        let preview = await PreviewFixtures.render(try PreviewFixtures.plyCube(), size: Self.size, budget: Self.roomy,
                                                      transparent: true)
        #expect(preview.image?.alphaInfo != .none)
        let corner = try PreviewPixels(#require(preview.image)).rgb(0, 0)
        #expect(corner == SIMD3(0, 0, 0)) // premultiplied: no color where nothing is drawn
    }

    // MARK: - Info

    @Test func infoCountsComeWithTheImage() async throws {
        let ugrid = await PreviewFixtures.render(try TestMeshes.hexBoxUGRID(cellsPerSide: 6), size: Self.size, budget: Self.roomy)
        #expect(ugrid.info.formatName == "UGRID")
        #expect(ugrid.info.nodeCount == 7 * 7 * 7)
        #expect(ugrid.info.cellCount == 216)
        #expect(ugrid.info.partCount == 6)
        #expect(ugrid.info.bounds != nil)

        var options = TestOpenFOAMCases.Options()
        options.times = ["0", "0.5", "1"]
        let foam = await PreviewFixtures.render(try TestOpenFOAMCases.write("preview-info", options), size: Self.size,
                                                   budget: Self.roomy)
        #expect(foam.info.cellCount == 12)
        #expect(foam.info.timeStepCount == 3)
        #expect((foam.info.fieldCount ?? 0) >= 2)
    }

    @Test func noPreviewStillNamesTheFormat() async throws {
        let url = try PreviewFixtures.write("bad.cgns", Data("not hdf5".utf8))
        let preview = await PreviewFixtures.render(url, size: Self.size)
        #expect(preview.info.formatName == "CGNS")
        if case .unreadable = preview.fallback {} else { Issue.record("\(String(describing: preview.fallback))") }
    }
}

/// Quick Look's thumbnails: landscape 4:3 inside whatever the request allows, drawn over the
/// whole context (it's in pixels, with no scaling of its own).
@Suite struct QuickLookThumbnailTests {
    @Test(arguments: [CGSize(width: 64, height: 64), CGSize(width: 256, height: 256), CGSize(width: 512, height: 300),
                      CGSize(width: 1024, height: 1024)])
    func thumbnailsAreFourByThreeInsideTheMaximum(_ maximum: CGSize) {
        let size = QuickLookThumbnail.size(within: maximum)
        #expect(size.width <= maximum.width && size.height <= maximum.height)
        #expect(abs(size.width / size.height - 4.0 / 3) < 0.03)
        #expect(size.width == maximum.width || size.height == maximum.height.rounded())
    }

    @Test(arguments: [1, 2, 3])
    func theImageFillsTheWholeContext(_ scale: Int) throws {
        let w = 128 * scale, h = 96 * scale
        let context = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        #expect(QuickLookThumbnail.fullRect(of: context) == CGRect(x: 0, y: 0, width: w, height: h))
        context.scaleBy(x: CGFloat(scale), y: CGFloat(scale)) // a context with its own scaling: the same pixels
        let r = QuickLookThumbnail.fullRect(of: context)
        #expect(abs(r.width - 128) < 1e-9 && abs(r.height - 96) < 1e-9)
    }
}
