import MeshCore
import MeshShaderTypes
import Foundation
import Metal

/// Each pixel's part and CAD face (id + 1 each, 0 = nothing) from the last frame, for picking and outlines
/// (DESIGN.md §3). The surface pass writes it to a multisampled attachment that stays in tile
/// memory (memoryless); a tile shader copies one sample per pixel to `resolved`. A pick reads one
/// pixel of `resolved`: no extra geometry pass.
@MainActor
final class PartIDBuffer {
    private let context: RenderContext
    private(set) var multisample: (any MTLTexture)?
    private(set) var resolved: (any MTLTexture)?

    init(context: RenderContext) {
        self.context = context
    }

    /// Makes the textures match the render target's size and the pass's sample count.
    func prepare(width: Int, height: Int, sampleCount: Int) {
        guard resolved?.width != width || resolved?.height != height || multisample?.sampleCount != sampleCount,
              width > 0, height > 0 else { return }
        let ms = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderContext.partIDFormat,
                                                          width: width, height: height, mipmapped: false)
        ms.textureType = sampleCount > 1 ? .type2DMultisample : .type2D
        ms.sampleCount = sampleCount
        ms.usage = .renderTarget
        ms.storageMode = .memoryless
        multisample = context.device.makeTexture(descriptor: ms)
        multisample?.label = "Part ids (tile memory)"

        let one = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderContext.partIDFormat,
                                                           width: width, height: height, mipmapped: false)
        one.usage = [.shaderRead, .shaderWrite]
        one.storageMode = .private
        resolved = context.device.makeTexture(descriptor: one)
        resolved?.label = "Part ids"
    }

    /// Reads the pixels within `radius` of a pixel (texture coordinates, y down) of the last
    /// frame: the GPU copies that patch (41 × 41 pixels at most for a 10 pt radius on Retina);
    /// `completion` runs on the main actor when it's done (never waits on the main thread).
    func pick(x: Int, y: Int, radius: Int = 0, completion: @escaping @MainActor (PickRegion?) -> Void) {
        guard let resolved, x >= 0, y >= 0, x < resolved.width, y < resolved.height else {
            completion(nil)
            return
        }
        let x0 = max(x - radius, 0), y0 = max(y - radius, 0)
        let width = min(x + radius + 1, resolved.width) - x0, height = min(y + radius + 1, resolved.height) - y0
        guard let buffer = context.device.makeBuffer(length: width * height * 8, options: .storageModeShared),
              let commands = context.queue.makeCommandBuffer(),
              let blit = commands.makeBlitCommandEncoder()
        else {
            completion(nil)
            return
        }
        blit.copy(from: resolved, sourceSlice: 0, sourceLevel: 0,
                  sourceOrigin: MTLOrigin(x: x0, y: y0, z: 0), sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: buffer, destinationOffset: 0, destinationBytesPerRow: width * 8,
                  destinationBytesPerImage: width * height * 8)
        blit.endEncoding()
        nonisolated(unsafe) let result = buffer // read only after the GPU is done with it
        commands.addCompletedHandler { _ in
            let words = result.contents().bindMemory(to: SIMD2<UInt32>.self, capacity: width * height)
            let values = (0..<(width * height)).map { i in
                SIMD2(words[i].x & ~MVPartIDSelectedBit, words[i].y)
            }
            let region = PickRegion(values: values, x: x0, y: y0, width: width, height: height, centerX: x, centerY: y)
            Task { @MainActor in completion(region) }
        }
        commands.commit()
    }
}

/// Pixels of the pick image around the pointer: (part + 1, item) each (MVPick…), 0 = nothing.
struct PickRegion: Sendable {
    let values: [SIMD2<UInt32>]
    /// The patch's first pixel and size, and the pointer's pixel (texture coordinates, y down).
    let x: Int, y: Int, width: Int, height: Int
    let centerX: Int, centerY: Int

    /// The value at a pixel of the texture (inside the patch).
    func value(x px: Int, y py: Int) -> SIMD2<UInt32> { values[(py - y) * width + (px - x)] }

    var center: SIMD2<UInt32> { value(x: centerX, y: centerY) }

    /// Every pixel with something on it, nearest to the pointer first. The Section tool's cut has
    /// no part (0) but an item (MVPickSectionBit).
    func pixelsByDistance() -> [(value: SIMD2<UInt32>, distance: Double)] {
        var found: [(value: SIMD2<UInt32>, distance: Double)] = []
        for row in 0..<height {
            for column in 0..<width {
                let value = values[row * width + column]
                guard value.x != 0 || value.y != 0 else { continue }
                found.append((value, Double(hypot(Double(x + column - centerX), Double(y + row - centerY)))))
            }
        }
        return found.sorted { $0.distance < $1.distance }
    }
}
