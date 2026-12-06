import simd

/// The normals of some render vertices, made again after their nodes moved (moving meshes §5.13,
/// deformations §5.17) the way `SurfaceBuilder` makes them: each face's normal weighted by its
/// corner's angle. Keeps, per vertex, the corners (`t × 3 + c`) around it (CSR).
struct VertexNormals: Sendable {
    /// Render vertices whose normal changes.
    let vertices: [UInt32]
    let cornerOffsets: [UInt32]
    let corners: [UInt32]

    /// The vertices of triangles with a moving node (nil: every node moves). O(triangles).
    init(model: MeshModel, moving: [Bool]?) {
        let indices = model.indices.pointer, vertexNodes = model.vertexNodes.pointer
        var place = [UInt32](repeating: UInt32.max, count: model.renderVertexCount)
        var vertices: [UInt32] = []
        for t in 0..<model.triangleCount {
            let a = Int(indices[t * 3]), b = Int(indices[t * 3 + 1]), c = Int(indices[t * 3 + 2])
            if let moving {
                guard moving[Int(vertexNodes[a])] || moving[Int(vertexNodes[b])] || moving[Int(vertexNodes[c])] else { continue }
            }
            for v in [a, b, c] where place[v] == UInt32.max {
                place[v] = UInt32(vertices.count)
                vertices.append(UInt32(v))
            }
        }
        // Corners per vertex by counting, then filling (no list per vertex).
        var offsets = [UInt32](repeating: 0, count: vertices.count + 1)
        for c in 0..<model.triangleCount * 3 where place[Int(indices[c])] != UInt32.max {
            offsets[Int(place[Int(indices[c])]) + 1] += 1
        }
        for i in 0..<vertices.count { offsets[i + 1] += offsets[i] }
        var next = offsets
        var corners = [UInt32](repeating: 0, count: Int(offsets.last ?? 0))
        for c in 0..<model.triangleCount * 3 where place[Int(indices[c])] != UInt32.max {
            let v = Int(place[Int(indices[c])])
            corners[Int(next[v])] = UInt32(c)
            next[v] += 1
        }
        self.vertices = vertices
        cornerOffsets = offsets
        self.corners = corners
    }

    var byteCount: Int { (vertices.count + cornerOffsets.count + corners.count) * 4 }

    /// Writes the normals of the vertices from the model's positions now. Parallel.
    func update(_ model: MeshModel) {
        guard !vertices.isEmpty else { return }
        let positions = SharedPointer(model.positions.pointer), normals = SharedPointer(model.normals.pointer)
        let indices = SharedPointer(model.indices.pointer), vertexNodes = SharedPointer(model.vertexNodes.pointer)
        let vertices = vertices, offsets = cornerOffsets, corners = corners
        func point(_ corner: Int) -> SIMD3<Float> {
            let n = Int(vertexNodes[Int(indices[corner])]) * 3
            return SIMD3(positions[n], positions[n + 1], positions[n + 2])
        }
        let ranges = Parallel.ranges(vertices.count, minimum: 8_192)
        Parallel.forEach(ranges.count) { range in
            for i in ranges[range] {
                var sum = SIMD3<Float>.zero
                for j in Int(offsets[i])..<Int(offsets[i + 1]) {
                    let corner = Int(corners[j]), t = corner / 3 * 3, k = corner - t
                    let a = point(t + k), b = point(t + (k + 1) % 3), c = point(t + (k + 2) % 3)
                    let cross = simd_cross(b - a, c - a)
                    let length = simd_length(cross)
                    guard length > 0 else { continue }
                    let angle = atan2f(length, simd_dot(b - a, c - a))
                    sum += cross / length * angle
                }
                let length = simd_length(sum)
                guard length > 0 else { continue }
                let n = Int(vertices[i]) * 3, unit = sum / length
                normals[n] = unit.x
                normals[n + 1] = unit.y
                normals[n + 2] = unit.z
            }
        }
        withExtendedLifetime(model) {}
    }
}
