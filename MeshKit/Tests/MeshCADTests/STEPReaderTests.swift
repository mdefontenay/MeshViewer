import Foundation
import MeshCADTestSupport
import MeshCore
import simd
import Synchronization
import Testing
@testable import MeshCAD

/// All CAD tests run one at a time: OpenCASCADE's STEP writer (used by the tests to make their
/// files) isn't thread-safe, and the reader's translation lock doesn't cover it.
@Suite(.serialized) struct CADTests {}

/// STEP files written once by OpenCASCADE's own writer through `MeshCADTestSupport`.
enum CADFixtures {
    static let directory: URL = {
        let url = FileManager.default.temporaryDirectory.appending(path: "MeshCADTests-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private static let files: [String: URL] = {
        var files: [String: URL] = [:]
        for (name, write) in [("two-boxes.step", MCADTestWriteTwoBoxes), ("cylinder.step", MCADTestWriteCylinder),
                              ("two-copies.step", MCADTestWriteTwoCopies), ("styled.step", MCADTestWriteStyled),
                              ("mass-parts.step", MCADTestWriteMassParts)] as [(String, (UnsafePointer<CChar>) -> Bool)] {
            let url = directory.appending(path: name)
            if url.path.withCString(write) { files[name] = url }
        }
        return files
    }()

    static func file(_ name: String) throws -> URL { try #require(files[name]) }
}

extension CADTests {
@Suite struct STEPReaderTests {
    static var directory: URL { CADFixtures.directory }
    static func twoBoxes() throws -> URL { try CADFixtures.file("two-boxes.step") }
    static func cylinder() throws -> URL { try CADFixtures.file("cylinder.step") }
    static func twoCopies() throws -> URL { try CADFixtures.file("two-copies.step") }

    @Test func twoBoxes() async throws {
        let model = try await STEPReader.read(Self.twoBoxes(), defaultName: "two-boxes")
        let cad = try #require(model.cad)
        #expect(model.parts.map(\.name) == ["Boîte A", "Box B"])
        // A box is 6 planar faces of 2 triangles, each face with its own 4 nodes.
        #expect(model.parts.map(\.triangleCount) == [12, 12])
        #expect(model.triangleCount == 24)
        #expect(model.nodeCount == 48)
        #expect(cad.faceCount == 12)
        #expect(model.fileBounds == BoundingBox(min: .zero, max: SIMD3(25, 20, 30)))
        #expect(model.parts[0].bounds == BoundingBox(min: SIMD3(-12.5, -10, -15), max: SIMD3(-2.5, 10, 15)))
        // Read in millimeters; the file's own unit (written in millimeters) shows at first.
        #expect(model.lengthUnit == .millimeter && model.madeInUnit == .millimeter)
    }

    @Test func eachTriangleKnowsItsFace() async throws {
        let model = try await STEPReader.read(Self.twoBoxes(), defaultName: "two-boxes")
        let cad = try #require(model.cad)
        for face in 0..<cad.faceCount {
            let triangles = cad.triangles(ofFace: face)
            #expect(triangles.count == 2)
            for t in triangles { #expect(cad.triangleFaces[t] == UInt32(face)) }
            // A box face is flat: its triangles' corners share one coordinate.
            let part = face < 6 ? 0 : 1
            let corners = triangles.flatMap { t in (0..<3).map { model.filePosition(ofNode: Int(model.indices[t * 3 + $0]), inPart: part) } }
            let flat = (0..<3).contains { axis in corners.allSatisfy { abs($0[axis] - corners[0][axis]) < 1e-9 } }
            #expect(flat, "face \(face)")
        }
    }

    @Test func trianglesAndNormalsFaceOutward() async throws {
        let model = try await STEPReader.read(Self.twoBoxes(), defaultName: "two-boxes")
        let cad = try #require(model.cad)
        for part in model.parts.indices {
            let partCenter = model.parts[part].bounds.center + model.origin
            let transform = cad.partTransforms[part]
            for t in cad.shapes[cad.partShapes[part]].triangles {
                let nodes = (0..<3).map { Int(model.indices[t * 3 + $0]) }
                let p = nodes.map { model.filePosition(ofNode: $0, inPart: part) }
                let outward = (p[0] + p[1] + p[2]) / 3 - partCenter
                #expect(dot(cross(p[1] - p[0], p[2] - p[0]), outward) > 0, "triangle \(t)")
                let n = SIMD3(Double(model.normals[nodes[0] * 3]), Double(model.normals[nodes[0] * 3 + 1]), Double(model.normals[nodes[0] * 3 + 2]))
                let placed = transform * SIMD4(n, 0)
                #expect(dot(SIMD3(placed.x, placed.y, placed.z), outward) > 0, "normal of triangle \(t)")
            }
        }
    }

    @Test func aBoxHasTwelveBorders() async throws {
        let model = try await STEPReader.read(Self.twoBoxes(), defaultName: "two-boxes")
        let cad = try #require(model.cad)
        let box = cad.shapes[cad.partShapes[0]]
        // Straight edges are one segment each; every one borders two faces of the box.
        #expect(box.borders.count == 12)
        for s in box.borders {
            let (a, b) = (cad.borderFaces[2 * s], cad.borderFaces[2 * s + 1])
            #expect(box.faces.contains(Int(a)) && box.faces.contains(Int(b)) && a != b)
        }
    }

    @Test func aCylindersSeamIsNotABorder() async throws {
        let model = try await STEPReader.read(Self.cylinder(), defaultName: "cylinder")
        let cad = try #require(model.cad)
        #expect(cad.faceCount == 3) // side, top, bottom
        #expect(cad.borderCount > 8) // the two circles, in segments
        // Every border segment lies on the top or the bottom circle: none runs up the seam.
        for s in 0..<cad.borderCount {
            let a = model.filePosition(ofNode: Int(cad.borderNodes[2 * s]))
            let b = model.filePosition(ofNode: Int(cad.borderNodes[2 * s + 1]))
            #expect(abs(a.z - b.z) < 1e-9, "segment \(s) runs along the side")
            #expect(abs(a.z) < 1e-9 || abs(a.z - 10) < 1e-9)
            #expect(cad.borderFaces[2 * s + 1] != CADStructure.noFace) // side and a cap
        }
    }

    /// The side is a full band, meshed from the caps' circle points (Lessons §3): the same
    /// triangles as OpenCASCADE's at every level, within the deflection, no gap.
    @Test(arguments: MeshingLevel.allCases)
    func cylinderSideIsAStripLikeOpenCASCADEs(_ level: MeshingLevel) async throws {
        let (strips, _) = try await CADFile.open(Self.cylinder(), defaultName: "cylinder", level: level)
        let (plain, _) = try await CADFile.open(Self.cylinder(), defaultName: "cylinder", level: .veryCoarse)
        plain.setCylinderStrips(false)
        let reference = try await plain.mesh(level)
        let model = try await strips.mesh(level)
        let check = strips.meshCheck
        #expect(check.cylinderStrips == 1)
        #expect(model.triangleCount == reference.triangleCount)
        #expect(check.maxStripGap == 0)
        #expect(check.maxDeviation <= check.deflection)
        #expect(check.shareOverDeflection == 0)
        // Normals: along z on the caps, radial on the side.
        for t in 0..<model.triangleCount {
            for k in 0..<3 {
                let v = Int(model.indices[3 * t + k]), node = Int(model.vertexNodes[v])
                let n = SIMD3<Double>(Double(model.normals[3 * v]), Double(model.normals[3 * v + 1]), Double(model.normals[3 * v + 2]))
                let p = model.filePosition(ofNode: node)
                if abs(n.z) < 0.5 {
                    #expect(abs(simd_dot(simd_normalize(n), simd_normalize(SIMD3(p.x, p.y, 0)))) > 1 - 1e-6)
                }
            }
        }
    }

    @Test func copiesShareOneShape() async throws {
        let model = try await STEPReader.read(Self.twoCopies(), defaultName: "two-copies")
        let cad = try #require(model.cad)
        #expect(model.parts.map(\.name) == ["Block", "Block"])
        #expect(cad.shapes.count == 1)
        #expect(cad.partShapes == [0, 0])
        #expect(model.triangleCount == 12)       // stored once…
        #expect(model.drawnTriangleCount == 24)  // …drawn twice
        #expect(model.fileBounds == BoundingBox(min: .zero, max: SIMD3(110, 10, 10)))
        #expect(model.parts[1].bounds.min.x - model.parts[0].bounds.min.x == 100)
    }

    @Test func assembliesComeFromTheFile() async throws {
        let model = try await STEPReader.read(Self.twoCopies(), defaultName: "two-copies")
        #expect(model.assemblies.count == 1)
        #expect(model.assemblies.first?.parent == nil)
        #expect(model.parts.map(\.assembly) == [0, 0])
        let flat = try await STEPReader.read(Self.twoBoxes(), defaultName: "two-boxes")
        #expect(flat.parts.allSatisfy { $0.assembly == flat.parts[0].assembly })
    }

    @Test func solidsHaveTheirExactVolume() async throws {
        let boxes = try await CADFile.open(Self.twoBoxes(), defaultName: "two-boxes")
        let boxVolumes = try await boxes.file.partVolumes(boxes.model)
        #expect(boxVolumes.count == 2)
        #expect(abs((boxVolumes[0] ?? 0) - 6000) < 1e-6)
        #expect(abs((boxVolumes[1] ?? 0) - 125) < 1e-6)
        let cylinder = try await CADFile.open(Self.cylinder(), defaultName: "cylinder")
        let volume = try #require(try await cylinder.file.partVolumes(cylinder.model).first ?? nil)
        #expect(abs(volume - Double.pi * 25 * 10) < 1e-6) // exact, not the triangles' volume
        let copies = try await CADFile.open(Self.twoCopies(), defaultName: "two-copies")
        let copyVolumes = try await copies.file.partVolumes(copies.model)
        #expect(copyVolumes.map { abs(($0 ?? 0) - 1000) < 1e-6 } == [true, true])
    }

    /// Contour's Surface Area (and the parts list's) on STEP: each part its shape's triangles,
    /// a placed copy as much as the original (CAD models have no triangle runs).
    @Test func partSurfaceAreas() async throws {
        let boxes = try await STEPReader.read(Self.twoBoxes(), defaultName: "two-boxes")
        let field = GeometryField.partSize.compute(boxes)
        #expect(field.location == .parts)
        #expect(abs(Double(field.value(at: 0) ?? 0) - 2200) < 1e-3) // 10 × 20 × 30
        #expect(abs(Double(field.value(at: 1) ?? 0) - 150) < 1e-3)  // 5 × 5 × 5
        let copies = try await STEPReader.read(Self.twoCopies(), defaultName: "two-copies")
        #expect(GeometryField.partAreas(copies).map { abs($0 - 600) < 1e-3 } == [true, true])
    }

    /// The Measure tool's face areas on STEP: exact, from the surfaces, not from the triangles;
    /// a moved copy measures the same.
    @Test func exactFaceAreas() async throws {
        let (file, model) = try await CADFile.open(Self.cylinder(), defaultName: "cylinder")
        let cad = try #require(model.cad)
        let areas = try cad.faces(ofPart: 0).map { try #require(try file.faceArea($0, ofPart: 0, model: model)) }.sorted()
        let expected = [25 * Double.pi, 25 * Double.pi, 100 * Double.pi] // the two ends, the side
        #expect(zip(areas, expected).allSatisfy { abs($0 - $1) < 1e-6 * $1 })
        var side: Int?
        for face in cad.faces(ofPart: 0) where abs((try file.faceArea(face, ofPart: 0, model: model) ?? 0) - 100 * .pi) < 1e-3 {
            side = face
        }
        let sideFace = try #require(side)
        let meshed = try #require(ElementDetails.measure(.featureFace(part: 0, face: sideFace), model: model).area)
        #expect(meshed < 100 * .pi - 1e-3) // the triangles cut the curve short
        #expect(try file.faceArea(cad.faceCount + 5, ofPart: 0, model: model) == nil)
        let (copies, copiesModel) = try await CADFile.open(Self.twoCopies(), defaultName: "two-copies")
        let copyCad = try #require(copiesModel.cad)
        for part in 0..<2 {
            let total = try copyCad.faces(ofPart: part).reduce(0.0) { $0 + (try copies.faceArea($1, ofPart: part, model: copiesModel) ?? 0) }
            #expect(abs(total - 600) < 1e-6) // a 10 mm cube
        }
    }

    @Test func meshingAgainKeepsPartsAndFaces() async throws {
        let (file, medium) = try await CADFile.open(Self.cylinder(), defaultName: "cylinder")
        let fine = try await file.mesh(.veryFine)
        let coarse = try await file.mesh(.veryCoarse)
        #expect(fine.triangleCount > medium.triangleCount)
        #expect(coarse.triangleCount < medium.triangleCount)
        for model in [fine, coarse] {
            #expect(model.parts.map(\.name) == medium.parts.map(\.name))
            #expect(model.cad?.faceCount == medium.cad?.faceCount)
            #expect(model.fileBounds.min.z == 0 && model.fileBounds.max.z == 10)
        }
    }

    /// Files of solids are repaired in parallel after translation (DESIGN.md §5.3), and that
    /// gives exactly the model OpenCASCADE's own repairs during translation give.
    @Test(arguments: ["two-boxes.step", "cylinder.step", "two-copies.step"])
    func parallelRepairGivesTheSameModel(_ name: String) async throws {
        let url = try CADFixtures.file(name)
        let (file, parallel) = try await CADFile.open(url, defaultName: name, level: .medium, parallelRepair: true) { _ in }
        #expect(file.repairedInParallel)
        let (serialFile, serial) = try await CADFile.open(url, defaultName: name, level: .medium, parallelRepair: false) { _ in }
        #expect(!serialFile.repairedInParallel)
        expectSameModel(parallel, serial)
    }

    @Test func progressRisesToOne() async throws {
        let fractions = Mutex<[Double]>([])
        _ = try await STEPReader.read(Self.twoBoxes(), defaultName: "two-boxes") { fraction in
            fractions.withLock { $0.append(fraction) }
        }
        let reported = fractions.withLock { $0 }
        #expect(reported == reported.sorted())
        #expect(reported.last == 1)
    }

    @Test func brokenFile() async throws {
        let url = Self.directory.appending(path: "broken.step")
        try Data("ISO-10303-21;\nHEADER;\nthis is not STEP\n".utf8).write(to: url)
        await #expect(throws: MeshReadError.invalidCADFile) {
            try await STEPReader.read(url, defaultName: "broken")
        }
    }

    @Test func missingFile() async throws {
        let url = Self.directory.appending(path: "missing.step")
        await #expect(throws: MeshReadError.cannotOpen(errno: ENOENT)) {
            try await STEPReader.read(url, defaultName: "missing")
        }
    }

    @Test func stepFormatFromExtension() {
        #expect(MeshFormat(fileExtension: "STEP") == .step)
        #expect(MeshFormat(fileExtension: "stp") == .step)
    }

    /// Two windows opening files at once: translations wait for each other, meshing overlaps.
    @Test func filesOpenConcurrently() async throws {
        let (boxes, cylinder) = (try Self.twoBoxes(), try Self.cylinder())
        try await withThrowingTaskGroup(of: Int.self) { group in
            for i in 0..<8 {
                group.addTask {
                    try await STEPReader.read(i.isMultiple(of: 2) ? boxes : cylinder, defaultName: "file").cad?.faceCount ?? 0
                }
            }
            for try await faces in group { #expect(faces == 12 || faces == 3) }
        }
    }
}
}
