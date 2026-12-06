import Testing
@testable import MeshCore

/// The parts list's Material filter, and its exclusivity with McMaster (DESIGN.md §8.2).
struct PartMaterialFilterTests {
    /// Five parts; the 2nd and 4th have a material in the file, the 3rd is a McMaster number.
    static func catalog() -> PartCatalog {
        var catalog = PartListTests.catalog([("Plate", 5, nil), ("Bracket", 4, nil), ("91251A540", 1, nil),
                                             ("Skin", 9, nil), ("Rib", 2, nil)])
        let none = CADExtras.PartInfo()
        catalog.setExtras(CADExtras(parts: [none, CADExtras.PartInfo(material: 0), none, CADExtras.PartInfo(material: 0), none],
                                    materials: [CADExtras.Material(name: "Steel", description: "", density: 7850)]))
        return catalog
    }

    @Test func materialPartsGoToTheTop() {
        let outline = PartListTests.outline(Self.catalog().tree(options: PartListOptions(isolatesMaterial: true)))
        #expect(outline == ["Material Parts (2)", "  Bracket", "  Skin", "91251A540", "Plate", "Rib"])
    }

    @Test func limitsDontHideThem() {
        let options = PartListOptions(limits: PartLimits(sizeAbove: 4.5), isolatesMaterial: true)
        // Bracket (size 4) is under the limit but has a material: still listed.
        #expect(PartListTests.outline(Self.catalog().tree(options: options)) == ["Material Parts (2)", "  Bracket", "  Skin", "Plate"])
    }

    @Test func mcMasterAndMaterialAreOneChoice() {
        var options = PartListOptions()
        options.isolatesMcMaster = true
        options.isolatesMaterial = true
        #expect(options.isolation == .material && !options.isolatesMcMaster)
        options.isolatesMcMaster = true
        #expect(options.isolation == .mcMaster && !options.isolatesMaterial)
        // Turning the other one off leaves the choice alone.
        options.isolatesMaterial = false
        #expect(options.isolation == .mcMaster)
        options.isolatesMcMaster = false
        #expect(options.isolation == .none)
        // Asked for both at once: McMaster wins.
        #expect(PartListOptions(isolatesMcMaster: true, isolatesMaterial: true).isolation == .mcMaster)
    }

    @Test func mcMasterStillIsolatesWithoutMaterials() {
        let outline = PartListTests.outline(Self.catalog().tree(options: PartListOptions(isolatesMcMaster: true)))
        #expect(outline == ["McMaster Parts (1)", "  91251A540", "Bracket", "Plate", "Rib", "Skin"])
    }

    @Test func aFileWithoutMaterialsHasNothingToIsolate() {
        let catalog = PartListTests.catalog([("A", 1, nil), ("B", 2, nil)])
        #expect(!catalog.hasMaterialParts)
        #expect(PartListTests.outline(catalog.tree(options: PartListOptions(isolatesMaterial: true))) == ["A", "B"])
        #expect(Self.catalog().hasMaterialParts)
    }

    @Test func repeatsAreKept() {
        var catalog = Self.catalog()
        catalog.setExtras(CADExtras(parts: [CADExtras.PartInfo(repeats: 3)] + Array(repeating: CADExtras.PartInfo(), count: 4)))
        #expect(catalog.repeats(ofPart: 0) == 3 && catalog.repeats(ofPart: 1) == 1)
        catalog.rename(part: 0, to: "Renamed")
        #expect(catalog.repeats(ofPart: 0) == 3)
    }
}
