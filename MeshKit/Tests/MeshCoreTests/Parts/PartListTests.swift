import Foundation
import MeshTestSupport
import Testing
@testable import MeshCore

/// The parts list's rules: base names, McMaster numbers, search, sort, limits (DESIGN.md §8.2).
struct PartListTests {
    /// A part of the given size (bounding-box diagonal) in an assembly.
    static func part(_ id: Int, _ name: String, size: Double = 1, assembly: Int? = nil) -> MeshPart {
        MeshPart(id: id, name: name, triangleCount: 1, colorIndex: id,
                 bounds: BoundingBox(min: .zero, max: SIMD3(size, 0, 0)), assembly: assembly)
    }

    static func catalog(_ parts: [(String, Double, Int?)], assemblies: [PartAssembly] = [],
                        volumes: [Double?] = []) -> PartCatalog {
        var catalog = PartCatalog(parts: parts.enumerated().map { part($0, $1.0, size: $1.1, assembly: $1.2) },
                                  assemblies: assemblies)
        catalog.setVolumes(volumes)
        return catalog
    }

    /// The rows as text: "Name", "Group (n)", children indented by two spaces.
    static func outline(_ nodes: [PartNode], _ depth: Int = 0) -> [String] {
        nodes.flatMap { node -> [String] in
            let pad = String(repeating: "  ", count: depth)
            let title = switch node.kind {
            case .group, .custom, .mcMaster, .material: "\(node.name) (\(node.parts.count))"
            default: node.name
            }
            return [pad + title] + outline(node.children, depth + 1)
        }
    }

    // MARK: - Base names

    @Test(arguments: [
        ("Screw_12", "Screw"), ("Screw-3", "Screw"), ("Screw 4", "Screw"), ("Screw.5", "Screw"),
        ("Screw:6", "Screw"), ("Screw<7>", "Screw"), ("Screw (8)", "Screw"), ("Screw[9]", "Screw"),
        ("Screw", "Screw"), ("M6x20", "M6x20"), ("Rib10", "Rib10"), ("123", "123"), ("_1", "_1"),
        ("(2)", "(2)"), ("91251A540_2", "91251A540"), ("Bracket 1 ", "Bracket"),
    ])
    func baseName(name: String, base: String) {
        #expect(PartNames.baseName(name) == base)
    }

    // MARK: - McMaster-Carr numbers

    @Test(arguments: ["91251A540", "Screw 91251A540", "91251A540_2", "5236K11", "Spacer-92510A750-1",
                      "47065T101", "shcs_91290A115", "6100K132 bearing", "(98164A030)"])
    func mcMasterNumbers(name: String) {
        #expect(PartNames.hasMcMasterNumber(name))
    }

    @Test(arguments: ["100x200", "100X200", "Plate 100X200X5", "6061T6", "6061T651 bar", "7075T6", "5052H32",
                      "2024T3 skin", "M6x20", "Screw", "1/4-20", "A91251A540", "91251A540B", "91251a540",
                      "91251A", "12A3", "Part123456A1", "2X100"])
    func notMcMasterNumbers(name: String) {
        #expect(!PartNames.hasMcMasterNumber(name))
    }

    // MARK: - Search field

    @Test func groupsFoldIntoGroupsOfGroups() {
        let catalog = Self.catalog([("Part 1_1", 1, nil), ("Part 1_2", 1, nil), ("Part 2_1", 1, nil),
                                    ("Part 2_2", 1, nil), ("Plate", 1, nil)])
        #expect(Self.outline(catalog.tree()) == [
            "Part (4)", "  Part 1 (2)", "    Part 1_1", "    Part 1_2", "  Part 2 (2)", "    Part 2_1", "    Part 2_2", "Plate",
        ])
    }

    @Test func groupingByNameCanBeOff() {
        let catalog = Self.catalog([("Screw_1", 1, nil), ("Screw_2", 1, nil)])
        #expect(Self.outline(catalog.tree(options: PartListOptions(groupsByName: false))) == ["Screw_1", "Screw_2"])
    }

    @Test func customGroupHoldsItsPartsAndLeavesTheRest() {
        var catalog = Self.catalog([("Plate", 1, nil), ("Rib", 1, nil), ("Screw_1", 1, nil), ("Screw_2", 1, nil)])
        catalog.setCustomGroups([CustomPartGroup(id: 0, name: "Frame", parts: [0, 1])])
        #expect(Self.outline(catalog.tree()) == ["Frame (2)", "  Plate", "  Rib", "Screw (2)", "  Screw_1", "  Screw_2"])
        // Search leaves out members that don't match; an empty group disappears.
        #expect(Self.outline(catalog.tree(query: PartQuery(parsing: "rib"))) == ["Frame (1)", "  Rib"])
        #expect(Self.outline(catalog.tree(query: PartQuery(parsing: "screw_1"))) == ["Screw_1"])
    }

    @Test func queryParsesTypedLimits() {
        let query = PartQuery(parsing: "Screw size > 20 volume<1000")
        #expect(query.text == Array("screw".utf8))
        #expect(query.limits == PartLimits(sizeAbove: 20, volumeBelow: 1000))
        #expect(PartQuery(parsing: "SIZE >= 2.5").limits == PartLimits(sizeAbove: 2.5))
        #expect(PartQuery(parsing: "size ≤ 3").limits == PartLimits(sizeBelow: 3))
        #expect(PartQuery(parsing: "size").limits.isEmpty)        // not a limit yet: a name
        #expect(PartQuery(parsing: "size").text == Array("size".utf8))
    }

    @Test func searchIgnoresCaseAndAccents() {
        let catalog = Self.catalog([("Boîte A", 1, nil), ("Box B", 1, nil), ("Nose", 1, nil)])
        #expect(Self.outline(catalog.tree(query: PartQuery(parsing: "BOITE"))) == ["Boîte A"])
        #expect(Self.outline(catalog.tree(query: PartQuery(parsing: "o"))) == ["Boîte A", "Box B", "Nose"])
    }

    // MARK: - Grouping

    @Test func assembliesThenBaseNames() {
        let assemblies = [PartAssembly(name: "Car", parent: nil), PartAssembly(name: "Wheel", parent: 0),
                          PartAssembly(name: "Empty", parent: 0)]
        let catalog = Self.catalog([
            ("Body", 1, 0), ("Screw_1", 1, 0), ("Screw_2", 1, 0), ("Rim", 1, 1), ("Screw_3", 1, 1),
            ("Nut", 1, 1), ("Nut", 1, 1), ("Loose", 1, nil),
        ], assemblies: assemblies)
        #expect(Self.outline(catalog.tree()) == [
            "Car",
            "  Body",
            "  Screw (2)",          // Screw_3 is in another level: not in this group
            "    Screw_1",
            "    Screw_2",
            "  Wheel",
            "    Nut (2)",          // same names fold too
            "      Nut",
            "      Nut",
            "    Rim",
            "    Screw_3",
            "Loose",                // "Empty" has no parts: no row
        ])
        let car = catalog.tree()[0]
        #expect(Set(car.parts) == [0, 1, 2, 3, 4, 5, 6]) // a row's parts: everything inside it
    }

    @Test func groupsFormAmongListedParts() {
        let catalog = Self.catalog([("Screw_1", 1, nil), ("Screw_2", 1, nil), ("Screw_10", 1, nil), ("Nut_1", 1, nil)])
        #expect(Self.outline(catalog.tree(query: PartQuery(parsing: "screw_1"))) == ["Screw (2)", "  Screw_1", "  Screw_10"])
        #expect(Self.outline(catalog.tree(query: PartQuery(parsing: "screw_2"))) == ["Screw_2"])
    }

    // MARK: - Sorting

    @Test func sortByNameAsFinderDoes() {
        let catalog = Self.catalog([("Rib 10", 1, nil), ("rib 2", 1, nil), ("Alpha", 1, nil), ("Rib 1", 1, nil)])
        // "Rib 1", "rib 2", "Rib 10" share the base "Rib": one group, sorted inside too.
        #expect(Self.outline(catalog.tree()) == ["Alpha", "Rib (3)", "  Rib 1", "  rib 2", "  Rib 10"])
        #expect(Self.outline(catalog.tree(options: PartListOptions(reversed: true)))
                == ["Rib (3)", "  Rib 10", "  rib 2", "  Rib 1", "Alpha"])
    }

    @Test func sortBySizeAndVolumeWithoutVolumesLast() {
        let catalog = Self.catalog([("Small", 1, nil), ("Large", 30, nil), ("Open", 20, nil), ("Medium", 5, nil)],
                                   volumes: [1, 900, nil, 100])
        #expect(Self.outline(catalog.tree(options: PartListOptions(sortKey: .size))) == ["Small", "Medium", "Open", "Large"])
        #expect(Self.outline(catalog.tree(options: PartListOptions(sortKey: .size, reversed: true)))
                == ["Large", "Open", "Medium", "Small"])
        #expect(Self.outline(catalog.tree(options: PartListOptions(sortKey: .volume))) == ["Small", "Medium", "Large", "Open"])
        #expect(Self.outline(catalog.tree(options: PartListOptions(sortKey: .volume, reversed: true)))
                == ["Large", "Medium", "Small", "Open"])
    }

    @Test func groupsSortByTheirLargestPart() {
        let catalog = Self.catalog([("Screw_1", 2, nil), ("Screw_2", 9, nil), ("Plate", 5, nil)])
        #expect(Self.outline(catalog.tree(options: PartListOptions(sortKey: .size)))
                == ["Plate", "Screw (2)", "  Screw_1", "  Screw_2"])
    }

    // MARK: - Limits

    @Test func limitsFromTheMenuAndTheSearchField() {
        let catalog = Self.catalog([("A", 1, nil), ("B", 10, nil), ("C", 30, nil), ("D", 50, nil)],
                                   volumes: [1, 100, 2000, nil])
        let menu = PartListOptions(limits: PartLimits(sizeAbove: 5))
        #expect(Self.outline(catalog.tree(options: menu)) == ["B", "C", "D"])
        #expect(Self.outline(catalog.tree(query: PartQuery(parsing: "size < 40"), options: menu)) == ["B", "C"])
        // A part without a volume fails volume limits.
        #expect(Self.outline(catalog.tree(query: PartQuery(parsing: "volume > 10"))) == ["B", "C"])
        #expect(Self.outline(catalog.tree(query: PartQuery(parsing: "volume < 1000"))) == ["A", "B"])
    }

    // MARK: - McMaster Parts

    @Test func mcMasterPartsGoToTheTopAcrossAssemblies() {
        let assemblies = [PartAssembly(name: "Frame", parent: nil), PartAssembly(name: "Motor", parent: 0)]
        let catalog = Self.catalog([
            ("Rail", 50, 0), ("91251A540_1", 1, 0), ("91251A540_2", 1, 1), ("5236K11 Bearing", 1, 1),
            ("Plate 100x200", 40, 1), ("6061T6 Bar", 30, nil),
        ], assemblies: assemblies)
        var options = PartListOptions(isolatesMcMaster: true)
        #expect(Self.outline(catalog.tree(options: options)) == [
            "McMaster Parts (3)",
            "  5236K11 Bearing",
            "  91251A540 (2)",
            "    91251A540_1",
            "    91251A540_2",
            "6061T6 Bar",
            "Frame",
            "  Motor",
            "    Plate 100x200",
            "  Rail",
        ])
        // Limits don't hide them; the search does.
        options.limits = PartLimits(sizeAbove: 35)
        #expect(Self.outline(catalog.tree(options: options)) == [
            "McMaster Parts (3)", "  5236K11 Bearing", "  91251A540 (2)", "    91251A540_1", "    91251A540_2",
            "Frame", "  Motor", "    Plate 100x200", "  Rail",
        ])
        #expect(Self.outline(catalog.tree(query: PartQuery(parsing: "bearing"), options: options))
                == ["McMaster Parts (1)", "  5236K11 Bearing"])
        // Off: they stay in their assemblies.
        #expect(!Self.outline(catalog.tree()).contains { $0.contains("McMaster") })
    }

    // MARK: - Renaming

    @Test func renamingRegroups() {
        var catalog = Self.catalog([("Screw_1", 1, nil), ("Screw_2", 1, nil), ("Bolt_1", 1, nil)])
        catalog.rename(part: 0, to: "Bolt_2")
        #expect(Self.outline(catalog.tree()) == ["Bolt (2)", "  Bolt_1", "  Bolt_2", "Screw_2"])
        #expect(catalog.partNames(excluding: [0]) == ["Screw_2", "Bolt_1"])
    }

    // MARK: - Speed

    /// 10 000 parts in 40 assemblies, with copies, McMaster parts and sizes, as in a large STEP file.
    static func large() -> PartCatalog {
        let assemblies = (0..<40).map { PartAssembly(name: "Assembly \($0)", parent: $0 < 8 ? nil : $0 % 8) }
        let kinds = ["Screw", "Washer", "Nut", "Bracket", "Plate", "91251A540", "Spacer 92510A750", "Rib", "Skin panel"]
        var generator = SystemRandomNumberGenerator()
        let parts = (0..<10_000).map { i -> (String, Double, Int?) in
            let name = i % 7 == 0 ? "Part \(i)" : "\(kinds[i % kinds.count])_\(i / kinds.count)"
            return (name, Double.random(in: 0.1...500, using: &generator), i % 40)
        }
        return catalog(parts, assemblies: assemblies, volumes: parts.indices.map { $0 % 5 == 0 ? nil : Double($0) })
    }

    static func milliseconds(_ body: () -> Void) -> Double {
        let start = ContinuousClock.now
        body()
        return Double((ContinuousClock.now - start) / .microseconds(1)) / 1000
    }

    @Test(.speed) func tenThousandParts() {
        var catalog: PartCatalog?
        let build = (0..<5).map { _ in Self.milliseconds { catalog = Self.large() } }.sorted()[2]
        guard let catalog else { return }
        var nodes: [PartNode] = []
        let tree = (0..<5).map { _ in Self.milliseconds { nodes = catalog.tree() } }.sorted()[2]
        let search = (0..<5).map { _ in Self.milliseconds { _ = catalog.tree(query: PartQuery(parsing: "screw_1")) } }.sorted()[2]
        let sort = (0..<5).map { _ in Self.milliseconds { _ = catalog.tree(options: PartListOptions(sortKey: .volume, isolatesMcMaster: true)) } }.sorted()[2]
        let limits = (0..<5).map { _ in Self.milliseconds { _ = catalog.tree(query: PartQuery(parsing: "size > 20")) } }.sorted()[2]
        print("10 000 parts: catalog \(build) ms, tree \(tree) ms, search \(search) ms, sort by volume + McMaster \(sort) ms, limits \(limits) ms")
        #expect(nodes.reduce(0) { $0 + $1.parts.count } == 10_000)
        #expect(build + tree < 50)
        #expect(search < 16 && sort < 16 && limits < 16)
    }
}
