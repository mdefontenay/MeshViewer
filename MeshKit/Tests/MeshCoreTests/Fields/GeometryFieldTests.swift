import Foundation
import MeshTestSupport
import Testing
import simd
@testable import MeshCore

/// Fields of the mesh itself (DESIGN.md §8.12): coordinates per node, the Cell Quality measures
/// of each triangle's face.
struct GeometryFieldTests {
    private func grid(n: Int = 3) throws -> MeshModel { try MeshFileReader.read(try TestContourFiles.writeGrid(n: n)) }

    /// X, Y, Z at every node are the node's file coordinates.
    @Test(arguments: GeometryField.coordinates)
    func coordinates(_ field: GeometryField) throws {
        let model = try grid()
        let data = field.compute(model)
        let axis = GeometryField.coordinates.firstIndex(of: field) ?? 0
        #expect(data.location == .nodes && data.values.count == model.positions.count / 3)
        for node in 0..<data.values.count {
            let expected = model.filePosition(ofNode: node)[axis]
            #expect(abs((data.value(at: node) ?? .nan) - expected) < 1e-5)
        }
    }

    /// Every triangle has its face's measures, the same as Cell Quality's on the CPU; unit
    /// squares are ideal: skewness 0, aspect ratio 1, scaled Jacobian 1, area 1.
    @Test(arguments: GeometryField.quality)
    func qualityPerTriangle(_ field: GeometryField) throws {
        let model = try grid()
        let data = field.compute(model)
        let metric = try #require(field.metric)
        let cells = SurfaceCells.build(model)
        #expect(data.location == .triangles && data.values.count == model.triangleCount)
        for t in 0..<model.triangleCount {
            let cell = Int(cells.triangleCells[t])
            let reference = try #require(CellQuality.values(of: cell, in: cells, positions: model.positions))[metric]
            let value = try #require(data.value(at: t))
            #expect(abs(value - reference) < 1e-5)
            let ideal: Double = switch metric {
            case .skewness: 0
            case .aspectRatio, .scaledJacobian, .size: 1
            }
            #expect(abs(abs(value) - ideal) < 1e-5)
        }
    }

    /// Coordinates are lengths in the file's unit when it has one; measures have no unit.
    @Test func units() {
        #expect(GeometryField.x.identity(lengthUnit: .millimeter).unit?.symbol == "mm")
        #expect(GeometryField.x.identity(lengthUnit: .millimeter).units.count > 1)
        #expect(GeometryField.x.identity(lengthUnit: nil).unit == nil)
        #expect(GeometryField.area.identity(lengthUnit: .meter).unit == nil)
        #expect(GeometryField.skewness.identity(lengthUnit: .meter).name == "Skewness")
    }

    /// A volume mesh's faces take their volume cell's measures: all hexahedra of the box are ideal
    /// (a face no cell claims would be NaN).
    @Test func volumeQuality() throws {
        let model = try MeshFileReader.read(try TestMeshes.hexBoxUGRID(cellsPerSide: 3, cells: true))
        let cells = try #require(model.volumeCells).cells()
        for field in GeometryField.quality {
            let data = field.compute(model, cells: cells)
            let metric = try #require(field.metric)
            #expect(data.location == .triangles && data.values.count == model.triangleCount)
            let reference = Double(CellQuality.values(metric, of: cells)[0])
            for t in 0..<model.triangleCount {
                let value = try #require(data.value(at: t))
                #expect(abs(value - reference) < 1e-5)
            }
        }
        #expect(GeometryField.area.identity(lengthUnit: nil, volumeCells: true).name == "Volume")
    }

    /// Every drawn face of a volume mesh finds its cell, whatever the reader (positions are compared).
    @Test func volumeFacesFindTheirCells() throws {
        let urls = [try TestMeshes.tetBoxGmsh(cellsPerSide: 3), try TestMeshes.hexBoxFluent(cellsPerSide: 3)]
        for url in urls {
            let model = try MeshFileReader.read(url)
            let cells = try #require(model.volumeCells).cells()
            let data = GeometryField.skewness.compute(model, cells: cells)
            let missing = (0..<model.triangleCount).filter { data.value(at: $0) == nil }.count
            #expect(missing == 0, "\(url.lastPathComponent): \(missing) of \(model.triangleCount) faces have no cell")
        }
    }

    /// The user's real volume meshes: every drawn face finds its cell.
    @Test(.testFiles("fin.lb8.ugrid", "blunt_cone.msh"))
    func realFiles() throws {
        for name in ["fin.lb8.ugrid", "blunt_cone.msh"] {
            guard let url = TestFiles.require(name) else { continue }
            let model = try MeshFileReader.read(url)
            guard let loader = model.volumeCells else { print("REAL \(name): no volume cells"); continue }
            let cells = try loader.cells()
            let data = GeometryField.skewness.compute(model, cells: cells)
            let missing = (0..<model.triangleCount).filter { data.value(at: $0) == nil }.count
            print("REAL \(name): \(missing) of \(model.triangleCount) faces without value, \(cells.typeCounts)")
        }
    }

    /// Part fields have one value per part (a part without volume is NaN); coordinates of CAD models
    /// are computed by the GPU, the data only holds the model's range.
    @Test func partFields() throws {
        let model = try TestBoxes.read(try TestBoxes.stl(TestBoxes.row(2)))
        let size = GeometryField.partSize.compute(model)
        let volume = GeometryField.partVolume.compute(model, partVolumes: [8, nil])
        #expect(size.location == .parts && size.values.count == model.parts.count)
        // Two unit cubes: 6 each, over however many parts they make.
        let total = model.parts.indices.reduce(0.0) { $0 + Double(size.value(at: $1) ?? .nan) }
        #expect(abs(total - 12) < 1e-4)
        // Units: area and volume in the file's length unit, squared and cubed.
        let mm = FieldUnit.named("mm")
        #expect(GeometryField.partSize.identity(length: mm).unit?.symbol == "mm²")
        #expect(GeometryField.partVolume.identity(length: mm).unit?.symbol == "mm³")
        #expect(GeometryField.partVolume.identity(length: mm).units.first { $0.symbol == "m³" }?.scale == 1)
        let custom = FieldUnit.custom("kft", factor: 1000, of: FieldUnit.named("ft")!)
        #expect(GeometryField.partSize.identity(length: custom).unit?.symbol == "kft²")
        #expect(volume.value(at: 0) == 8 && volume.value(at: 1) == nil)
    }

    /// A large mesh's coordinates and skewness, for the timing.
    @Test(.speed) func bigMesh() throws {
        let model = try grid(n: 700) // about 2 million triangles
        let clock = ContinuousClock()
        var x: FieldData?, skew: FieldData?
        let tx = clock.measure { x = GeometryField.x.compute(model) }
        let ts = clock.measure { skew = GeometryField.skewness.compute(model) }
        print("Geometry X: \(tx), skewness: \(ts), \(model.triangleCount) triangles")
        #expect(x?.values.count == model.positions.count / 3)
        #expect(skew?.values.count == model.triangleCount)
    }
}
