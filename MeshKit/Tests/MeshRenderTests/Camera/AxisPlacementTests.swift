import Foundation
import Metal
import MeshCore
import MeshShaderTypes
import simd
import Testing
@testable import MeshRender

/// Where the Grid and the Axis helper go (DESIGN.md §8.3, `AxisPlacement`): the grid on the back
/// corner's walls, each axis on an outline edge, and a choice that changes only a few times per turn
/// of the camera, never back and forth within a few degrees, even for thin and flat boxes.
@MainActor
struct AxisPlacementTests {
    static let boxes: [(name: String, bounds: BoundingBox)] = [
        ("cube", BoundingBox(min: SIMD3(-1, -1, -1), max: SIMD3(1, 1, 1))),
        // The reported one: Z flipped right, left, right within a few degrees looking along X.
        ("long thin", BoundingBox(min: SIMD3(-0.5, 0, -25), max: SIMD3(0.5, 370, 25))),
        ("flat", BoundingBox(min: SIMD3(0, 0, 0), max: SIMD3(100, 60, 0.5))),
        ("long", BoundingBox(min: SIMD3(0, 0, 0), max: SIMD3(6000, 2000, 1000))),
    ]
    static let pitches = [-89.9, -60, -20, -3, 0, 3, 10, 30, 60, 85]
    static let step = 0.5 // degrees of yaw

    static func camera(yaw: Double, pitch: Double, projection: Camera.Projection, bounds: BoundingBox) -> Camera {
        var camera = Camera(yaw: yaw * .pi / 180, pitch: pitch * .pi / 180, projection: projection)
        camera.fit(bounds, aspect: 1.5)
        return camera
    }

    /// The reference: a wall faces the viewer when the eye is beyond its plane (perspective) or the
    /// view looks at its outside (parallel); > 0 toward, < 0 away.
    static func facing(_ axis: Int, _ side: Int, camera: Camera, bounds: BoundingBox) -> Double {
        let sign = side == 1 ? 1.0 : -1.0
        guard camera.projection == .perspective else { return sign * camera.direction[axis] }
        let eye = camera.eye(scene: bounds)
        var center = bounds.center
        center[axis] = side == 1 ? bounds.max[axis] : bounds.min[axis]
        return sign * simd_normalize(eye - center)[axis]
    }

    /// The axis's edges on the outline, a wall within `tolerance` of edge-on counting either way.
    static func outline(axis: Int, camera: Camera, bounds: BoundingBox, tolerance: Double) -> Set<Int> {
        let b = (axis + 1) % 3, c = (axis + 2) % 3
        return Set((0..<4).filter { e in
            let f1 = facing(b, e & 1, camera: camera, bounds: bounds), f2 = facing(c, e >> 1, camera: camera, bounds: bounds)
            return abs(f1) <= tolerance || abs(f2) <= tolerance || (f1 > 0) != (f2 > 0)
        })
    }

    @Test(arguments: [Camera.Projection.parallel, .perspective])
    func axesSwitchOnlyAtCrossings(projection: Camera.Projection) {
        var failures: [String] = []
        for (name, bounds) in Self.boxes {
            for pitch in Self.pitches {
                let view = "\(name), \(projection), pitch \(pitch)°"
                var previous: AxisPlacement?
                var changes: [[(yaw: Double, from: Int32, to: Int32)]] = [[], [], []]
                var shown: [Int32?] = [nil, nil, nil]
                // Two turns: the first settles the state a window would have, the second is checked.
                for turn in 0..<2 {
                    for yaw in stride(from: 0.0, to: 360, by: Self.step) {
                        let camera = Self.camera(yaw: yaw, pitch: pitch, projection: projection, bounds: bounds)
                        let placement = AxisPlacement(bounds: bounds, eye: camera.eye(scene: bounds), toward: camera.direction,
                                                      perspective: projection == .perspective, previous: previous)
                        defer { previous = placement }
                        guard turn == 1 else { continue }
                        for axis in 0..<3 {
                            // Changes while the axis shows (the shader fades it out from 0.2 to 0.05 as it turns
                            // toward the viewer; below 0.1 it is a faint stub a few pixels long).
                            var unit = SIMD3<Double>.zero
                            unit[axis] = 1
                            let toward = projection == .perspective ? simd_normalize(camera.eye(scene: bounds) - bounds.center) : camera.direction
                            if simd_length(simd_cross(unit, toward)) > 0.1 {
                                if let last = shown[axis], last != placement.edges[axis] {
                                    changes[axis].append((yaw, last, placement.edges[axis]))
                                }
                                shown[axis] = placement.edges[axis]
                            } else {
                                shown[axis] = nil // it may come back on another edge
                            }
                            // The grid's walls face away.
                            let back = Int(placement.back[axis])
                            if Self.facing(axis, back, camera: camera, bounds: bounds) > AxisPlacement.edgeOn {
                                failures.append("\(view), yaw \(yaw)°: the grid wall \(axis) \(back) faces the viewer")
                            }
                            // On the outline, when the axis has outline edges (in perspective it may not); a wall
                            // within about 1° of edge-on counts either way (the edge lingers there).
                            let outline = Self.outline(axis: axis, camera: camera, bounds: bounds, tolerance: AxisPlacement.lingering)
                            if !outline.isEmpty, !outline.contains(Int(placement.edges[axis])) {
                                failures.append("\(view), yaw \(yaw)°: axis \(axis) on edge \(placement.edges[axis]), outline \(outline.sorted())")
                            }
                        }
                    }
                }
                for axis in 0..<3 where bounds.size[axis] > 0 {
                    let list = changes[axis]
                    // A cube's vertical axis: each face plane and each 45° plane, once.
                    if list.count > 8 { failures.append("\(view): axis \(axis) switches \(list.count) times per turn") }
                    for (a, b) in zip(list, list.dropFirst()) {
                        if b.yaw - a.yaw < 2 {
                            failures.append("\(view): axis \(axis) switches at \(a.yaw)° and again at \(b.yaw)°")
                        }
                        if b.to == a.from, b.yaw - a.yaw < 10 {
                            failures.append("\(view): axis \(axis) goes \(a.from) → \(a.to) → \(b.to) between \(a.yaw)° and \(b.yaw)°")
                        }
                    }
                }
            }
        }
        #expect(failures.isEmpty, "\(failures.prefix(20).joined(separator: "\n"))")
    }

    /// Small steps back and forth across a switching angle don't flip it back each time.
    @Test func smallStepsBackAndForthKeepTheEdge() {
        let bounds = Self.boxes[1].bounds
        for projection in [Camera.Projection.parallel, .perspective] {
            var previous: AxisPlacement?
            var placements: [AxisPlacement] = []
            for yaw in [80.0, 85, 88, 89, 89.5, 90, 90.5, 91, 90.5, 90, 89.5, 90, 90.5, 90, 89.5] {
                let camera = Self.camera(yaw: yaw, pitch: 20, projection: projection, bounds: bounds)
                let placement = AxisPlacement(bounds: bounds, eye: camera.eye(scene: bounds), toward: camera.direction,
                                              perspective: projection == .perspective, previous: previous)
                placements.append(placement)
                previous = placement
            }
            // After crossing once (yaw 90°, a face plane in parallel), steps of 0.5° around it change nothing.
            let settled = placements[7...]
            for axis in 0..<3 {
                #expect(Set(settled.map { $0.edges[axis] }).count == 1, "\(projection): axis \(axis)")
            }
        }
    }

    /// The shader draws each axis on the edge chosen on the CPU (`helper_axis_edges` reads `MVHelperFrame`).
    @Test func shaderReadsThePlacement() throws {
        let context = try #require(RenderContext.shared)
        let model = try TestModels.read("long-box.obj", "v 0 0 0\nv 6000 0 0\nv 6000 2000 0\nv 0 2000 0\nv 0 0 1000\nv 6000 0 1000\n"
            + "v 6000 2000 1000\nv 0 2000 1000\nf 1 4 3 2\nf 5 6 7 8\nf 1 2 6 5\nf 3 4 8 7\nf 2 3 7 6\nf 4 1 5 8\n")
        let renderer = MeshRenderer(context: context)
        let mesh = try GPUMesh(model: model, context: context)
        renderer.show(mesh)
        let geometry = ViewportGeometry(size: CGSize(width: 1200, height: 800))
        var frames: [MVHelperFrame] = [], expected: [SIMD3<Int32>] = []
        for projection in [Camera.Projection.parallel, .perspective] {
            for yaw in stride(from: 0.0, to: 360, by: 10) {
                let camera = Self.camera(yaw: yaw, pitch: 25, projection: projection, bounds: model.bounds)
                renderer.setCamera(camera)
                let viewProjection = geometry.clipTransform * camera.viewProjection(aspect: geometry.aspect, scene: renderer.sceneBounds)
                frames.append(renderer.helperFrame(geometry, viewProjection: viewProjection, pixelsPerPoint: 2,
                                                   drawableSize: SIMD2(2400, 1600), ink: .zero))
                expected.append(try #require(renderer.axisPlacement).edges)
            }
        }
        var uniforms = renderer.helperBuffers(for: mesh).uniforms
        let function = try #require(context.library.makeFunction(name: "helper_axis_edges"))
        let pipeline = try context.device.makeComputePipelineState(function: function)
        let frameBuffer = try #require(context.device.makeBuffer(bytes: frames, length: frames.count * MemoryLayout<MVHelperFrame>.stride,
                                                                 options: .storageModeShared))
        let output = try #require(context.device.makeBuffer(length: frames.count * 3 * 4, options: .storageModeShared))
        let commands = try #require(context.queue.makeCommandBuffer())
        let encoder = try #require(commands.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        encoder.setBytes(&uniforms, length: MemoryLayout<MVHelperModel>.stride, index: Int(MVHelperBufferModel))
        encoder.setBuffer(frameBuffer, offset: 0, index: Int(MVHelperBufferFrame))
        encoder.setBuffer(output, offset: 0, index: Int(MVHelperBufferSegments))
        encoder.dispatchThreads(MTLSize(width: frames.count, height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        let chosen = output.contents().bindMemory(to: UInt32.self, capacity: frames.count * 3)
        var drawn = 0
        for i in frames.indices {
            for axis in 0..<3 where chosen[i * 3 + axis] < 4 {
                drawn += 1
                #expect(chosen[i * 3 + axis] == UInt32(expected[i][axis]), "frame \(i), axis \(axis)")
            }
        }
        #expect(drawn > frames.count * 2)
    }
}

/// 2D: with the picture turned or flipped, the screen's horizontal axis stays on the bottom edge and
/// the vertical one on the left edge.
@MainActor
struct FlatAxisPlacementTests {
    @Test func axesStayBottomAndLeftWhateverTheTurn() {
        let bounds = BoundingBox(min: SIMD3(0, 0, 0), max: SIMD3(100, 60, 0))
        for flip in [false, true] {
            var camera = Camera(yaw: 0, pitch: 0, projection: .parallel)
            camera.face(SIMD3(0, 0, 1))
            if flip { camera.flip() }
            for _ in 0..<4 {
                let placement = AxisPlacement(bounds: bounds, eye: camera.eye(scene: bounds), toward: camera.direction,
                                              perspective: false, previous: nil,
                                              flat: .init(axis: 2, right: camera.right, up: camera.up))
                // Edge of axis a: bit 0 is the side of axis (a + 1) % 3, bit 1 the side of (a + 2) % 3.
                for axis in 0..<2 {
                    let other = 1 - axis
                    let bit = other == (axis + 1) % 3 ? 0 : 1
                    let high = (placement.edges[axis] >> Int32(bit)) & 1 == 1
                    let horizontal = abs(camera.right[axis]) >= abs(camera.up[axis])
                    // Screen position of the chosen edge along the other axis: must be lowest (bottom) or leftmost.
                    let direction = horizontal ? camera.up[other] : camera.right[other]
                    #expect((direction > 0) != high, "axis \(axis) flip \(flip)")
                }
                camera.rotateLeft()
            }
        }
    }
}
