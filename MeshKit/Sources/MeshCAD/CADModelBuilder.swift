import MeshCADBridge
import MeshCore
import simd

/// Turns the bridge's last mesh into a model (DESIGN.md §5.3). No welding: OpenCASCADE's
/// nodes are used as they are, one render vertex each, with the exact normals of the surface;
/// a face's border nodes are its own, so shading is per face as in CAD programs.
enum CADModelBuilder {
    static func model(_ document: OpaquePointer, defaultName: String) throws -> MeshModel {
        let counts = MCADGetCounts(document)
        let (nodeCount, triangleCount) = (counts.nodes, counts.triangles)
        guard nodeCount < Int(UInt32.max), triangleCount * 3 < Int(UInt32.max) else { throw MeshReadError.tooLarge }

        let filePositions = SharedArray<Double>(count: nodeCount * 3) // temporary
        let normals = SharedArray<Float>(count: nodeCount * 3)
        let indices = SharedArray<UInt32>(count: triangleCount * 3)
        let triangleFaces = SharedArray<UInt32>(count: triangleCount)
        let borderNodes = SharedArray<UInt32>(count: counts.borderSegments * 2)
        let borderFaces = SharedArray<UInt32>(count: counts.borderSegments * 2)
        var faceFirst = [UInt32](repeating: 0, count: counts.faces + 1)
        var shapeFirstFace = [UInt32](repeating: 0, count: counts.shapes + 1)
        var shapeFirstNode = shapeFirstFace, shapeFirstTriangle = shapeFirstFace, shapeFirstBorder = shapeFirstFace
        faceFirst.withUnsafeMutableBufferPointer { faceFirst in
            shapeFirstFace.withUnsafeMutableBufferPointer { firstFace in
                shapeFirstNode.withUnsafeMutableBufferPointer { firstNode in
                    shapeFirstTriangle.withUnsafeMutableBufferPointer { firstTriangle in
                        shapeFirstBorder.withUnsafeMutableBufferPointer { firstBorder in
                            MCADCopyMesh(document, MCADMeshArrays(
                                positions: filePositions.pointer, normals: normals.pointer,
                                corners: indices.pointer, triangleFaces: triangleFaces.pointer,
                                faceFirstTriangle: faceFirst.baseAddress!, shapeFirstFace: firstFace.baseAddress!,
                                shapeFirstNode: firstNode.baseAddress!, shapeFirstTriangle: firstTriangle.baseAddress!,
                                shapeFirstBorder: firstBorder.baseAddress!,
                                borderNodes: borderNodes.pointer, borderFaces: borderFaces.pointer))
                        }
                    }
                }
            }
        }
        let shapes = (0..<counts.shapes).map { s in
            CADStructure.Shape(nodes: Int(shapeFirstNode[s])..<Int(shapeFirstNode[s + 1]),
                               triangles: Int(shapeFirstTriangle[s])..<Int(shapeFirstTriangle[s + 1]),
                               faces: Int(shapeFirstFace[s])..<Int(shapeFirstFace[s + 1]),
                               borders: Int(shapeFirstBorder[s])..<Int(shapeFirstBorder[s + 1]))
        }

        // Each shape's positions relative to its own center, in Float (DESIGN.md §2.3).
        let positions = SharedArray<Float>(count: nodeCount * 3)
        let centers = Parallel.map(shapes.count) { s -> SIMD3<Double> in
            let shape = shapes[s]
            var box = BoundingBox.empty
            let p = filePositions.pointer
            for node in shape.nodes { box.formUnion(SIMD3(p[node * 3], p[node * 3 + 1], p[node * 3 + 2])) }
            let center = box.isEmpty ? .zero : box.center
            let out = positions.pointer
            for i in (shape.nodes.lowerBound * 3)..<(shape.nodes.upperBound * 3) {
                out[i] = Float(p[i] - center[i % 3])
            }
            return center
        }

        // Parts: placed copies. Their bounds come from their shape's nodes, placed.
        let partCount = counts.parts
        let partShapes = (0..<partCount).map { Int(MCADPartShape(document, $0)) }
        let placements = (0..<partCount).map { part -> simd_double4x4 in
            var m = [Double](repeating: 0, count: 12)
            MCADPartPlacement(document, part, &m)
            return simd_double4x4(rows: [SIMD4(m[0], m[1], m[2], m[3]), SIMD4(m[4], m[5], m[6], m[7]),
                                         SIMD4(m[8], m[9], m[10], m[11]), SIMD4(0, 0, 0, 1)])
        }
        let fileBounds = Parallel.map(partCount) { part -> BoundingBox in
            let m = placements[part]
            var box = BoundingBox.empty
            let p = filePositions.pointer
            for node in shapes[partShapes[part]].nodes {
                let q = m * SIMD4(p[node * 3], p[node * 3 + 1], p[node * 3 + 2], 1)
                box.formUnion(SIMD3(q.x, q.y, q.z))
            }
            return box
        }
        var all = BoundingBox.empty
        for box in fileBounds where !box.isEmpty { all.formUnion(box) }
        guard !all.isEmpty else { throw MeshReadError.noTriangles }
        let origin = all.center

        // Stored (shape-relative) positions → model positions (relative to the origin).
        let partTransforms = (0..<partCount).map { part in
            translation(-origin) * placements[part] * translation(centers[partShapes[part]])
        }
        let names = (0..<partCount).map { part in
            let name = String(cString: MCADPartName(document, part))
            return name.isEmpty ? defaultName : name
        }
        let extrasBuilder = CADExtrasBuilder(document, partCount: partCount)
        let parts = (0..<partCount).map { part in
            let box = fileBounds[part]
            let assembly = MCADPartAssembly(document, part)
            let look = extrasBuilder.look(ofPart: part)
            return MeshPart(id: part, name: names[part], triangleCount: shapes[partShapes[part]].triangles.count,
                            colorIndex: part,
                            bounds: box.isEmpty ? .empty : BoundingBox(min: box.min - origin, max: box.max - origin),
                            assembly: assembly == MCADNoAssembly ? nil : Int(assembly),
                            fileColor: look.color, startsHidden: look.hidden, opacity: look.opacity)
        }
        let assemblies = (0..<counts.assemblies).map { a in
            let parent = MCADAssemblyParent(document, a)
            let name = String(cString: MCADAssemblyName(document, a))
            return PartAssembly(name: name.isEmpty ? defaultName : name,
                                parent: parent == MCADNoAssembly ? nil : Int(parent))
        }

        let vertexNodes = SharedArray<UInt32>(count: nodeCount) // one render vertex per node
        let nodeRanges = Parallel.ranges(nodeCount)
        Parallel.forEach(nodeRanges.count) { r in
            let out = vertexNodes.pointer
            for i in nodeRanges[r] { out[i] = UInt32(i) }
        }
        let faceFirstTriangle = faceFirst.map(Int.init)
        let cad = CADStructure(shapes: shapes, partShapes: partShapes, partTransforms: partTransforms,
                               triangleFaces: triangleFaces, faceFirstTriangle: faceFirstTriangle,
                               borderNodes: borderNodes, borderFaces: borderFaces,
                               extras: extrasBuilder.extras(shapes: shapes))
        return MeshModel(
            origin: origin, bounds: BoundingBox(min: all.min - origin, max: all.max - origin),
            positions: positions, vertexNodes: vertexNodes, normals: normals, indices: indices,
            triangleParts: SharedArray<UInt32>(count: triangleCount), triangleRuns: [], parts: parts,
            assemblies: assemblies, cad: cad)
    }

    private static func translation(_ t: SIMD3<Double>) -> simd_double4x4 {
        var m = matrix_identity_double4x4
        m.columns.3 = SIMD4(t, 1)
        return m
    }
}
