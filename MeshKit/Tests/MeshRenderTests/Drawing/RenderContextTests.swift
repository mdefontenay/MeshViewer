import Foundation
import Metal
import MeshCore
import MeshShaderTypes
import simd
import Testing
@testable import MeshRender

struct RenderContextTests {
    @Test func loadsPrecompiledShaders() throws {
        let context = try RenderContext()
        for name in ["surface_vertex", "surface_fragment", "background_vertex", "background_fragment",
                     "part_id_resolve", "outline_fragment"] {
            #expect(context.library.makeFunction(name: name) != nil, "\(name)")
        }
    }

    @Test func gpuSharesMemoryWithCPU() throws {
        // DESIGN.md relies on unified memory: .storageModeShared buffers, no copies.
        let context = try RenderContext()
        #expect(context.device.hasUnifiedMemory)
    }
}

@MainActor
struct GPUMeshTests {
    /// A unit cube as a binary STL, read through MeshCore.
    static func cube() throws -> MeshModel {
        let corners: [SIMD3<Float>] = [[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0], [0, 0, 1], [1, 0, 1], [1, 1, 1], [0, 1, 1]]
        let quads = [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [2, 3, 7, 6], [1, 2, 6, 5], [3, 0, 4, 7]]
        var data = Data(count: 80)
        let triangles = quads.flatMap { q in [[q[0], q[1], q[2]], [q[0], q[2], q[3]]] }
        withUnsafeBytes(of: UInt32(triangles.count).littleEndian) { data.append(contentsOf: $0) }
        for t in triangles {
            data.append(Data(count: 12))
            for i in t { for c in 0..<3 { withUnsafeBytes(of: corners[i][c]) { data.append(contentsOf: $0) } } }
            data.append(Data(count: 2))
        }
        let url = FileManager.default.temporaryDirectory.appending(path: "render-cube-\(UUID()).stl")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try MeshFileReader.read(url)
    }

    @Test func buffersWrapTheArraysWithoutCopying() throws {
        let context = try #require(RenderContext.shared)
        let model = try Self.cube()
        let mesh = try GPUMesh(model: model, context: context)
        #expect(mesh.positions.contents() == model.positions.rawPointer)
        #expect(mesh.indices.contents() == model.indices.rawPointer)
        #expect(mesh.parts.length >= model.parts.count * MemoryLayout<MVPart>.stride)
    }
}
