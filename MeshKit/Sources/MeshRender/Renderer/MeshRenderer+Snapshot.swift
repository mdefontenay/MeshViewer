import CoreGraphics
import Foundation
import MeshCore
import Metal

/// What an off-screen image changes from the view's own frame.
struct SnapshotStyle {
    var transparent: Bool
    var hidesIndicator: Bool
}

/// An off-screen image of the visible area (DESIGN.md §8.14): its size, sharpness and look.
public struct SnapshotOptions: Sendable, Equatable {
    /// The visible area between the panels, in points.
    public var size: CGSize
    /// Pixels per point (1×, 2×, 4×; a video's resolution over the area's height).
    public var pixelsPerPoint: Double
    /// No background: alpha 0 where nothing is drawn.
    public var transparent = false
    /// The axis indicator in the corner (when the window shows it).
    public var axisIndicator = true
    /// The axis indicator raised by this much (points): room for a player drawn over the image.
    public var indicatorLift = 0.0
    /// The camera to draw with; nil: the view's.
    public var camera: Camera?

    public init(size: CGSize, pixelsPerPoint: Double, transparent: Bool = false, axisIndicator: Bool = true,
                indicatorLift: Double = 0, camera: Camera? = nil) {
        self.indicatorLift = indicatorLift
        self.size = size
        self.pixelsPerPoint = pixelsPerPoint
        self.transparent = transparent
        self.axisIndicator = axisIndicator
        self.camera = camera
    }

    /// The largest side Metal draws (16 384 pixels).
    public static let maxPixels = 16_384

    /// The image's size in pixels (each side at least 1, at most `maxPixels`; the ratio kept).
    public var pixelSize: (width: Int, height: Int) {
        let w = max(Double(size.width), 1) * pixelsPerPoint, h = max(Double(size.height), 1) * pixelsPerPoint
        let shrink = min(1, Double(Self.maxPixels) / max(w, h))
        return (max(Int((w * shrink).rounded()), 1), max(Int((h * shrink).rounded()), 1))
    }
}

/// The textures an off-screen image is drawn into, kept for every frame of a video. The
/// multisampled color and depth stay in tile memory (memoryless): a 4× image costs only its
/// resolved pixels and its part ids.
@MainActor
public final class SnapshotTarget {
    public let width: Int, height: Int
    let color: any MTLTexture
    let resolved: any MTLTexture
    let depth: any MTLTexture
    let partIDs: PartIDBuffer
    /// The resolved pixels, read back (BGRA, premultiplied, sRGB).
    private let readback: any MTLBuffer

    public init?(context: RenderContext, width: Int, height: Int, sampleCount: Int = RenderContext.sampleCount) {
        func texture(_ format: MTLPixelFormat, samples: Int, usage: MTLTextureUsage, storage: MTLStorageMode) -> (any MTLTexture)? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            d.textureType = samples > 1 ? .type2DMultisample : .type2D
            d.sampleCount = samples
            d.usage = usage
            d.storageMode = storage
            return context.device.makeTexture(descriptor: d)
        }
        guard width > 0, height > 0,
              let color = texture(RenderContext.colorFormat, samples: sampleCount, usage: .renderTarget,
                                  storage: sampleCount > 1 ? .memoryless : .private),
              let resolved = texture(RenderContext.colorFormat, samples: 1, usage: [.renderTarget, .shaderRead], storage: .private),
              let depth = texture(RenderContext.depthFormat, samples: sampleCount, usage: .renderTarget, storage: .memoryless),
              let readback = context.device.makeBuffer(length: width * height * 4, options: .storageModeShared)
        else { return nil }
        self.width = width
        self.height = height
        self.color = sampleCount > 1 ? color : resolved
        self.resolved = resolved
        self.depth = depth
        self.readback = readback
        partIDs = PartIDBuffer(context: context)
    }

    func pass(transparent: Bool) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color
        if color !== resolved {
            pass.colorAttachments[0].resolveTexture = resolved
            pass.colorAttachments[0].storeAction = .multisampleResolve
        } else {
            pass.colorAttachments[0].storeAction = .store
        }
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: transparent ? 0 : 1)
        pass.depthAttachment.texture = depth
        pass.depthAttachment.clearDepth = 0 // reverse-Z
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.stencilAttachment.texture = depth // the Section fill's parity
        pass.stencilAttachment.clearStencil = 0
        pass.stencilAttachment.loadAction = .clear
        pass.stencilAttachment.storeAction = .dontCare
        return pass
    }

    func encodeReadback(_ commands: any MTLCommandBuffer) {
        guard let blit = commands.makeBlitCommandEncoder() else { return }
        blit.copy(from: resolved, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                  sourceSize: MTLSize(width: width, height: height, depth: 1), to: readback, destinationOffset: 0,
                  destinationBytesPerRow: width * 4, destinationBytesPerImage: width * height * 4)
        blit.endEncoding()
    }

    /// The last image drawn, as a bitmap (its own copy of the pixels: the target can draw the next).
    func image() -> CGImage? {
        let data = Data(bytes: readback.contents(), count: width * height * 4)
        guard let provider = CGDataProvider(data: data as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: false,
                       intent: .defaultIntent)
    }
}

extension MeshRenderer {
    /// The visible area between the panels, in points (the camera frames it).
    public var visibleSize: CGSize {
        let g = geometry
        return CGSize(width: g.visibleWidth, height: g.visibleHeight)
    }

    /// Draws the visible area off-screen, through the view's own path (`encodeFrame`), at its own
    /// size: sharp at any scale, whatever the window's size. The view's state (its camera, part
    /// ids, last frame) is put back before this returns from encoding, so the view never shows the
    /// image's camera and picks still read the view's frame. The GPU is awaited, never waited on;
    /// mesh writes wait for the image like for the view's frames (`FrameGate`).
    public func snapshot(_ options: SnapshotOptions, into target: SnapshotTarget) async -> CGImage? {
        guard mesh != nil else { return nil }
        // One frame on the GPU, the view's or this one (moving meshes write between frames).
        await acquireFrameSlot()
        guard mesh != nil else {
            frameFinished()
            return nil
        }
        guard let commands = context.queue.makeCommandBuffer() else {
            frameFinished()
            return nil
        }
        let signpost = Diagnostics.render.beginInterval("Snapshot frame")
        let geometry = ViewportGeometry(size: options.size)
        let saved = (camera: camera, partIDs: partIDs, last: lastFrameGeometry, placement: axisPlacement,
                     moving: isMoving, lift: indicatorLift, hovered: hoveredHighlight, writer: cameraWriter)
        if let override = options.camera {
            cameraWriter = "snapshot"
            camera = override
        }
        partIDs = target.partIDs
        isMoving = false // edges as they show at rest
        indicatorLift = options.indicatorLift // the view's player isn't in the image
        let savedShift = indicatorShift
        indicatorShift = .zero // images keep the default places
        defer { indicatorShift = savedShift }
        hoveredHighlight = nil
        snapshotStyle = SnapshotStyle(transparent: options.transparent, hidesIndicator: !options.axisIndicator)
        encodeFrame(commands, pass: target.pass(transparent: options.transparent), target: target.resolved, geometry: geometry)
        snapshotStyle = nil
        if options.camera != nil {
            cameraWriter = "snapshot"
            camera = saved.camera
        }
        cameraWriter = saved.writer
        (partIDs, lastFrameGeometry, axisPlacement) = (saved.partIDs, saved.last, saved.placement)
        (isMoving, indicatorLift, hoveredHighlight) = (saved.moving, saved.lift, saved.hovered)
        target.encodeReadback(commands)
        let mesh = self.mesh
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            commands.addCompletedHandler { _ in
                withExtendedLifetime(mesh) {}
                done.resume()
            }
            commands.commit()
        }
        Diagnostics.render.endInterval("Snapshot frame", signpost)
        frameFinished()
        return target.image()
    }

    /// One image: a target of its size, drawn once.
    public func snapshot(_ options: SnapshotOptions) async -> CGImage? {
        let size = options.pixelSize
        guard let target = SnapshotTarget(context: context, width: size.width, height: size.height) else { return nil }
        return await snapshot(options, into: target)
    }
}
