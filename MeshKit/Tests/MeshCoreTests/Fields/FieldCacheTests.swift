import Foundation
import MeshTestSupport
import Testing
@testable import MeshCore

/// The fields' cache (DESIGN.md §2.5): least recently used dropped past the budget, a lookup
/// counts as a use, a field bigger than the budget kept alone; steps' times.
struct FieldCacheTests {
    private func field(_ count: Int) -> FieldData {
        let values = SharedArray<Float>(count: count)
        values.pointer.update(repeating: 1, count: count)
        return FieldData(location: .nodes, values: values)
    }

    @Test func dropsTheLeastRecentlyUsed() {
        let cache = FieldCache<Int, FieldData>(budget: 3 * 400) // three fields of 100 Floats
        for k in 0..<3 { cache.insert(field(100), for: k) }
        #expect(cache.count == 3 && cache.byteCount == 1200)
        _ = cache[0] // 0 used: 1 is now the oldest
        cache.insert(field(100), for: 3)
        #expect(cache.contains(0) && !cache.contains(1) && cache.contains(2) && cache.contains(3))
        // Bigger than the budget: kept alone.
        cache.insert(field(1000), for: 4)
        #expect(cache.count == 1 && cache.contains(4))
        // The same key again replaces it.
        cache.insert(field(10), for: 4)
        #expect(cache.byteCount == 40)
    }

    @Test func budgetIsAShareOfMemory() {
        let budget = FieldCache<Int, FieldData>.budget(fraction: 0.5, minimum: 1, maximum: 1 << 20)
        #expect(budget == 1 << 20)
        #expect(FieldCache<Int, FieldData>.budget(fraction: 0, minimum: 4096, maximum: 1 << 20) == 4096)
    }

    /// OpenFOAM steps: the directories' times; the last step is the one shown.
    @Test func openFOAMStepTimes() throws {
        var o = TestOpenFOAMCases.Options()
        (o.nx, o.ny, o.nz, o.twoD, o.times) = (3, 2, 1, true, ["0", "0.5", "1.25"])
        let model = try MeshFileReader.read(try TestOpenFOAMCases.write("field-cache-times", o), contentType: .folder)
        let fields = try #require(model.fields)
        #expect(fields.stepCount == 3 && fields.lastStep == 2)
        #expect(fields.time(ofStep: 0) == 0 && fields.time(ofStep: 2) == 1.25)
        #expect(fields.time(ofStep: 3) == nil)
        // Every step reads its own values (p = cell + t), kept unless asked not to.
        let p = try #require(fields.variableNames.firstIndex(of: "p [m^2/s^2]") ?? fields.variableNames.firstIndex(of: "p"))
        let middle = try fields.data(variable: p, step: 1, model: model, keep: false)
        #expect(middle.min == 0.5 && middle.max == 5.5)
        #expect(fields.cachedData(variable: p, step: 1) == nil)
        let last = try fields.data(variable: p, step: 2, model: model)
        #expect(last.min == 1.25 && fields.cachedData(variable: p, step: 2) === last)
    }
}
