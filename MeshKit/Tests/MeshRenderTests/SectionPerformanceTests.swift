import Foundation
import MeshCAD
import MeshCGNS
import MeshCore
import MeshTestSupport
import Testing
@testable import MeshRender

/// The Section tool on big meshes (DESIGN.md §8.6, §9): the cost of turning it on the first time
/// (cells read, clusters, GPU buffers, pipelines), then frames while the plane is dragged (each
/// one cuts again on the GPU) and while the camera orbits (no cut), at 2560 × 1664, 4× MSAA.
@MainActor @Suite(.serialized, .speed)
struct SectionPerformanceTests {
    @Test func sixMillionTetrahedra() throws {
        try measure("Gmsh 6 M tetrahedra", MeshFileReader.read(TestMeshes.tetBoxGmsh(cellsPerSide: 100)))
    }

    @Test func tenMillionHexahedra() throws {
        try measure("UGRID 10 M hexahedra", MeshFileReader.read(TestMeshes.hexBoxUGRID(cellsPerSide: 216, cells: true)))
    }

    @Test func oneraM6Full() throws {
        let url = URL(filePath: #filePath).appending(path: "../../../../TestFiles/onera_m6_full.cgns").standardized
        guard FileManager.default.fileExists(atPath: url.path) else {
            Issue.record("TestFiles/onera_m6_full.cgns is missing: not measured.")
            return
        }
        try measure("onera_m6_full.cgns (10 M cells)", CGNSReader.read(url))
    }

    /// A surface model: clipped and filled (stencil parity), no cells (10 M triangles).
    @Test func tenMillionTriangleSurface() throws {
        try measure("STL 10 M triangles (fill)", MeshFileReader.read(TestMeshes.torusSTL(triangles: 10_000_000)))
    }

    /// A STEP assembly (`TestFiles/nose_cone_avbay.step`, 289 parts) cut along its avionics bay,
    /// feature edges on: the fill colored by the part cut and its outline (DESIGN.md §8.6).
    @Test(.enabled(if: FileManager.default.fileExists(atPath: CADRenderingTests.noseCone.path)))
    func noseConeFillAndOutline() async throws {
        let (file, model) = try await CADFile.open(CADRenderingTests.noseCone, defaultName: "nose cone")
        let volumes = try await file.partVolumes(model)
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        renderer.display = DisplayOptions(faces: true, featureEdges: true)
        renderer.setFillGroups(FillGroups.assign(bounds: model.parts.map(\.bounds), closed: volumes.map { $0 != nil }))
        let offscreen = try Offscreen(context: context, width: 2560, height: 1664, readable: false)
        try context.prepareSection()
        renderer.look(.x)
        func frames(_ fills: Bool) throws -> (gpu: Double, cpu: Double) {
            var gpu: [Double] = [], cpu: [Double] = []
            for frame in 0..<23 {
                let offset = -2 + 4 * Double(frame) / 22 // across the middle of the bay
                renderer.setSections([SectionState(plane: SectionPlane(normal: SIMD3(1, 0, 0), offset: offset), fillsCut: fills,
                                                 showsPlane: false)])
                let (commands, encode) = try offscreen.render(renderer)
                if frame >= 3 {
                    gpu.append((commands.gpuEndTime - commands.gpuStartTime) * 1000)
                    cpu.append(encode)
                }
            }
            return (Self.median(gpu), Self.median(cpu))
        }
        let filled = try frames(true), clipped = try frames(false)
        print("""
            Section, nose cone (289 parts, 2560×1664, feature edges): dragging with Fill Cut GPU median \(Self.format(filled.gpu)) ms, \
            CPU \(Self.format(filled.cpu)) ms; without Fill Cut GPU \(Self.format(clipped.gpu)) ms
            """)
        #expect(filled.gpu < 1000.0 / 60)
    }

    private func measure(_ name: String, _ model: MeshModel) throws {
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        let offscreen = try Offscreen(context: context, width: 2560, height: 1664, readable: false)
        try offscreen.render(renderer)

        // Turning it on the first time: what `SectionController` does in the background.
        let start = ContinuousClock.now
        var phases = ""
        if let loader = model.volumeCells {
            let cells = try loader.cells()
            let read = ContinuousClock.now
            let clusters = CellClusters.build(cells)
            let grouped = ContinuousClock.now
            renderer.setSectionCutter(try SectionCutter(cells: cells, clusters: clusters, context: context))
            phases = "cells \(Self.ms(start, read)), clusters \(Self.ms(read, grouped)) (\(clusters.count)), GPU "
                + "\(Self.ms(grouped, .now)) ms"
        }
        try context.prepareSection()
        let ready = ContinuousClock.now
        let range = SectionPlane(normal: SIMD3(1, 0, 0), offset: 0).range(in: model.bounds)
        func plane(_ t: Double) -> SectionPlane {
            SectionPlane(normal: SIMD3(1, 0, 0), offset: range.lowerBound + (range.upperBound - range.lowerBound) * t)
        }
        renderer.setSections([SectionState(plane: plane(0.5))])
        let (firstCommands, _) = try offscreen.render(renderer)
        let firstFrame = (firstCommands.gpuEndTime - firstCommands.gpuStartTime) * 1000

        // Dragging the plane: every frame cuts again.
        var drag: [Double] = [], dragCPU: [Double] = []
        for frame in 0..<40 {
            renderer.setSections([SectionState(plane: plane(0.3 + 0.4 * Double(frame) / 39))])
            let (commands, encode) = try offscreen.render(renderer)
            if frame >= 3 {
                drag.append((commands.gpuEndTime - commands.gpuStartTime) * 1000)
                dragCPU.append(encode)
            }
        }
        // Tilted, dragged: more cells per cut.
        var tilted: [Double] = []
        for frame in 0..<20 {
            let p = SectionPlane(normal: SIMD3(1, 0.7, 0.4), offset: 0)
            let r = p.range(in: model.bounds)
            var moved = p
            moved.offset = r.lowerBound + (r.upperBound - r.lowerBound) * (0.4 + 0.2 * Double(frame) / 19)
            renderer.setSections([SectionState(plane: moved)])
            let (commands, _) = try offscreen.render(renderer)
            if frame >= 3 { tilted.append((commands.gpuEndTime - commands.gpuStartTime) * 1000) }
        }
        // Orbiting with the section shown: no cut, only drawing.
        var orbit: [Double] = []
        for frame in 0..<20 {
            var camera = renderer.camera
            camera.orbit(dx: 6, dy: 1)
            renderer.setCamera(camera)
            let (commands, _) = try offscreen.render(renderer)
            if frame >= 3 { orbit.append((commands.gpuEndTime - commands.gpuStartTime) * 1000) }
        }
        let triangles = renderer.sectionCutter?.lastTriangleCount ?? 0
        // Three sections, the X one dragged, the other two still: all seen from their hidden side
        // (one parity count), and one seen from its kept side (the parity counted again).
        func threePlanes(yNormal: Double) throws -> [Double] {
            renderer.setCamera(Camera(target: renderer.camera.target, yaw: Camera.isometricYaw, pitch: Camera.isometricPitch,
                                      halfHeight: renderer.camera.halfHeight))
            let center = model.bounds.center
            let y = SectionState(plane: SectionPlane(normal: SIMD3(0, yNormal, 0), offset: yNormal * center.y), slot: 1)
            let z = SectionState(plane: SectionPlane(normal: SIMD3(0, 0, 1), offset: center.z), slot: 2)
            var times: [Double] = []
            for frame in 0..<40 {
                renderer.setSections([SectionState(plane: plane(0.3 + 0.4 * Double(frame) / 39)), y, z])
                let (commands, _) = try offscreen.render(renderer)
                if frame >= 3 { times.append((commands.gpuEndTime - commands.gpuStartTime) * 1000) }
            }
            return times
        }
        let facing = try threePlanes(yNormal: -1), mixed = try threePlanes(yNormal: 1)
        print("""
            Section, \(name): turning on \(Self.ms(start, ready)) ms (\(phases)), first frame GPU \(Self.format(firstFrame)) ms; \
            dragging GPU median \(Self.format(Self.median(drag))) ms, worst \(Self.format(drag.max() ?? 0)) ms, \
            CPU encode median \(Self.format(Self.median(dragCPU))) ms; tilted median \(Self.format(Self.median(tilted))) ms; \
            orbit median \(Self.format(Self.median(orbit))) ms; \(triangles) cut triangles; \
            3 sections dragging GPU median \(Self.format(Self.median(facing))) ms, worst \(Self.format(facing.max() ?? 0)) ms; \
            one seen from its kept side median \(Self.format(Self.median(mixed))) ms, worst \(Self.format(mixed.max() ?? 0)) ms
            """)
        #expect(Self.median(mixed) < 1000.0 / 60)
        #expect(Self.median(drag) < 1000.0 / 60)
        #expect(Self.median(dragCPU) < 1)
    }

    static func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
    static func format(_ value: Double) -> String { String(format: "%.2f", value) }
    static func ms(_ a: ContinuousClock.Instant, _ b: ContinuousClock.Instant) -> Int {
        Int((b - a) / .milliseconds(1))
    }
}
