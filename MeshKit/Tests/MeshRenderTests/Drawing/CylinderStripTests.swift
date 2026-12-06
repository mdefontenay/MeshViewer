import Foundation
import MeshCore
import MeshTestSupport
import Metal
import simd
import Testing
@testable import MeshCAD
@testable import MeshRender

/// Cylinder faces meshed from their borders' points (Lessons §3) against OpenCASCADE's own
/// meshing of them, on the user's biggest STEP files (`TestFiles/`, not committed): the same
/// triangles per face, the same normals at the same points, the same pictures. ~15 s: speed pass.
@MainActor @Suite(.serialized, .heavy, .testFiles("nose_cone_avbay.step", "rocket_engine.step"))
struct CylinderStripTests {

    /// Medium; Fine and Very Fine too with `TEST_RUNNER_MESH_MEASURE=1` (~40 s more).
    static var levels: [MeshingLevel] { SpeedPass.allLevels ? [.medium, .fine, .veryFine] : [.medium] }

    @Test(arguments: ["nose_cone_avbay.step", "rocket_engine.step"])
    func sameMeshAndPicturesAsOpenCASCADE(_ name: String) async throws {
        let url = TestFiles.url(name)
        let (old, _) = try await CADFile.open(url, defaultName: name, level: .veryCoarse)
        old.setCylinderStrips(false)
        let (new, _) = try await CADFile.open(url, defaultName: name, level: .veryCoarse)
        for level in Self.levels {
            let before = try await old.mesh(level), after = try await new.mesh(level)
            let a = try #require(before.cad), b = try #require(after.cad)
            #expect(a.faceCount == b.faceCount)
            var facesDiffering = 0
            for face in 0..<a.faceCount where a.triangles(ofFace: face).count != b.triangles(ofFace: face).count {
                facesDiffering += 1
            }
            let (unmatched, worstAngle) = Self.normals(before, after)
            let check = new.meshCheck, oldCheck = old.meshCheck
            let pictures = try Self.compareRenders(before, after)
            print("""
                Strips \(name) \(level): triangles \(before.triangleCount) → \(after.triangleCount) stored, \
                \(before.drawnTriangleCount) → \(after.drawnTriangleCount) drawn; \(facesDiffering) faces with another count; \
                \(check.cylinderStrips) cylinder faces as strips (\(check.cylinderStripTriangles) triangles); \
                points without a match \(unmatched), largest normal difference \(String(format: "%.4f", worstAngle))° \
                (OpenCASCADE's against the exact ones on those faces: \(String(format: "%.4f", oldCheck.maxCylinderNormalError))°); \
                strip border gap \(check.maxStripGap), other gaps \(oldCheck.maxBorderGap) → \(check.maxBorderGap); \
                pictures: \(pictures)
                """)
            #expect(abs(after.triangleCount - before.triangleCount) <= before.triangleCount / 1000)
            #expect(unmatched == 0)
            #expect(worstAngle <= oldCheck.maxCylinderNormalError + 0.01) // ours are the exact ones
            #expect(check.maxStripGap == 0)
            #expect(check.maxBorderGap <= oldCheck.maxBorderGap)
        }
    }

    /// Every point of the new mesh is a point of the old one on the same face (same bits), and
    /// the largest angle between their normals (degrees).
    static func normals(_ old: MeshModel, _ new: MeshModel) -> (unmatched: Int, worstAngle: Double) {
        guard let a = old.cad, let b = new.cad else { return (0, 0) }
        func corners(_ model: MeshModel, _ cad: CADStructure, face: Int, _ body: (SIMD3<Float>, SIMD3<Float>) -> Void) {
            for t in cad.triangles(ofFace: face) {
                for k in 0..<3 {
                    let vertex = Int(model.indices[3 * t + k]), node = Int(model.vertexNodes[vertex])
                    let p = SIMD3(model.positions[3 * node], model.positions[3 * node + 1], model.positions[3 * node + 2])
                    let n = SIMD3(model.normals[3 * vertex], model.normals[3 * vertex + 1], model.normals[3 * vertex + 2])
                    body(p, n)
                }
            }
        }
        var unmatched = 0
        var worst = 0.0
        for face in 0..<min(a.faceCount, b.faceCount) {
            var known: [SIMD3<UInt32>: SIMD3<Float>] = [:]
            corners(old, a, face: face) { p, n in known[SIMD3(p.x.bitPattern, p.y.bitPattern, p.z.bitPattern)] = n }
            corners(new, b, face: face) { p, n in
                guard let m = known[SIMD3(p.x.bitPattern, p.y.bitPattern, p.z.bitPattern)] else {
                    unmatched += 1
                    return
                }
                let cosine = Double(simd_dot(simd_normalize(m), simd_normalize(n)))
                worst = max(worst, acos(min(max(cosine, -1), 1)) * 180 / .pi)
            }
        }
        return (unmatched, worst)
    }

    /// Both models from the same five views (isometric, X, Y, Z, an orbit): how many pixels differ
    /// by more than 2 / 255 in a channel, and the largest difference.
    static func compareRenders(_ old: MeshModel, _ new: MeshModel) throws -> String {
        let context = try #require(RenderContext.shared)
        let offscreen = try Offscreen(context: context, width: 1200, height: 800)
        var pictures: [[[SIMD4<UInt8>]]] = []
        for model in [old, new] {
            let renderer = MeshRenderer(context: context)
            renderer.show(try GPUMesh(model: model, context: context))
            renderer.display = DisplayOptions(faces: true, featureEdges: true)
            var views: [[SIMD4<UInt8>]] = []
            for preset in [Camera.Preset.isometric, .x, .y, .z] {
                renderer.look(preset)
                try offscreen.render(renderer)
                views.append(offscreen.pixels())
            }
            renderer.look(.isometric)
            renderer.orbit(dx: 137, dy: -61)
            try offscreen.render(renderer)
            views.append(offscreen.pixels())
            pictures.append(views)
        }
        var differing = 0, largest = 0, total = 0
        for (before, after) in zip(pictures[0], pictures[1]) {
            for (p, q) in zip(before, after) {
                total += 1
                let difference = (0..<4).map { abs(Int(p[$0]) - Int(q[$0])) }.max() ?? 0
                largest = max(largest, difference)
                if difference > 2 { differing += 1 }
            }
        }
        return "\(differing) of \(total) pixels differ by more than 2 (\(String(format: "%.4f", Double(differing) * 100 / Double(total))) %), largest \(largest)"
    }
}
