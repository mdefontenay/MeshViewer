import Foundation
import MeshTestSupport
import Testing
@testable import MeshCore

/// The frame list's tools (DESIGN.md §5.11): every sort, reverse, drag, remove, add, the times,
/// a solver's case opened again, and what's remembered.
struct FrameListTests {
    static let folder = URL(filePath: "/tmp/frames", directoryHint: .isDirectory)

    /// Frames named `names`, modified a second apart in reverse order, with file times.
    static func list(_ names: [String], times: [Double?]? = nil) -> FrameList {
        let base = Date(timeIntervalSince1970: 1_000_000)
        return FrameList(frames: names.enumerated().map { i, name in
            FrameList.Frame(id: i, url: folder.appending(path: name), fileTime: times?[i],
                            modified: base.addingTimeInterval(Double(names.count - i)))
        })
    }

    static func names(_ list: FrameList) -> [String] { list.frames.map(\.name) }

    /// Natural order: numbers compared as numbers, whatever their digits.
    @Test func sortByName() {
        var list = Self.list(["step10.dat", "step2.dat", "step1.dat", "Step3.dat", "step02b.dat"])
        list.sort(.name)
        #expect(Self.names(list) == ["step1.dat", "step2.dat", "step02b.dat", "Step3.dat", "step10.dat"])
    }

    @Test func sortByNumberInName() {
        // The last number counts ("case2_t0050"), decimals and exponents included; none: after, by name.
        var list = Self.list(["case2_t0050.dat", "case2_t0005.dat", "final.dat", "case1_t1.5e2.dat", "case9_t20.dat", "a.dat"])
        list.sort(.numberInName)
        #expect(Self.names(list) == ["case2_t0005.dat", "case9_t20.dat", "case2_t0050.dat", "case1_t1.5e2.dat", "a.dat", "final.dat"])
        #expect(FrameList.Frame.lastNumber(in: "flow_0120") == 120)
        #expect(FrameList.Frame.lastNumber(in: "t1.5e-3") == 0.0015)
        #expect(FrameList.Frame.lastNumber(in: "final") == nil)
    }

    @Test func sortByDateModified() {
        var list = Self.list(["a.dat", "b.dat", "c.dat"]) // modified c, b, a
        list.sort(.dateModified)
        #expect(Self.names(list) == ["c.dat", "b.dat", "a.dat"])
    }

    /// By time: the file's or the one typed; frames with neither go last, by name.
    @Test func sortByTime() {
        var list = Self.list(["a.dat", "b.dat", "c.dat", "d.dat"], times: [3, nil, 1, nil])
        list.setTypedTime(2, of: 1) // b
        list.sort(.time)
        #expect(Self.names(list) == ["c.dat", "b.dat", "a.dat", "d.dat"])
    }

    /// Reverse turns any order around, and twice is the same order.
    @Test(arguments: FrameList.Sort.allCases) func reverseAfterSort(_ order: FrameList.Sort) {
        var list = Self.list(["s3.dat", "s1.dat", "s20.dat", "s2.dat"], times: [3, 1, 20, 2])
        list.sort(order)
        let sorted = Self.names(list)
        list.reverse()
        #expect(Self.names(list) == sorted.reversed())
        list.reverse()
        #expect(Self.names(list) == sorted)
    }

    /// Drags as the list gives them (SwiftUI's offsets: before the moved rows are taken out).
    @Test func dragOrder() {
        var list = Self.list(["a", "b", "c", "d", "e"])
        list.move(fromOffsets: [0], toOffset: 3) // a below c
        #expect(Self.names(list) == ["b", "c", "a", "d", "e"])
        list.move(fromOffsets: [4], toOffset: 0) // e to the top
        #expect(Self.names(list) == ["e", "b", "c", "a", "d"])
        list.move(fromOffsets: [1, 3], toOffset: 5) // b and a to the end, in their order
        #expect(Self.names(list) == ["e", "c", "d", "b", "a"])
        list.move(fromOffsets: [2], toOffset: 2) // onto itself: nothing
        #expect(Self.names(list) == ["e", "c", "d", "b", "a"])
        // Every single drag of a 5-row list matches the array's own move.
        for from in 0..<5 {
            for to in 0...5 {
                var moved = Self.list(["a", "b", "c", "d", "e"])
                moved.move(fromOffsets: [from], toOffset: to)
                var expected = ["a", "b", "c", "d", "e"]
                let item = expected.remove(at: from)
                expected.insert(item, at: to > from ? to - 1 : to)
                #expect(Self.names(moved) == expected, "\(from) → \(to)")
            }
        }
    }

    /// Removed frames go; added ones get ids never used before (what was read is kept by id).
    @Test func removeAndAdd() {
        var list = Self.list(["a.dat", "b.dat", "c.dat"])
        list.remove(atOffsets: [2])
        #expect(Self.names(list) == ["a.dat", "b.dat"])
        let added = list.add([Self.folder.appending(path: "d.dat"), Self.folder.appending(path: "a.dat"), Self.folder.appending(path: "d.dat")])
        #expect(added.map(\.name) == ["d.dat"]) // a is already there, d once
        #expect(added[0].id == 3) // not c's 2
        #expect(list.removed.isEmpty) // only a solver's steps are remembered as removed
    }

    /// Times: typed, else the file's, else start + place × step; a typed one cleared goes back.
    @Test func frameTimes() {
        var list = Self.list(["a", "b", "c", "d"], times: [nil, 7, nil, nil])
        (list.start, list.step) = (100, 0.5)
        #expect((0..<4).map(list.time(at:)) == [100, 7, 101, 101.5])
        list.setTypedTime(42, of: 3)
        #expect(list.time(at: 3) == 42)
        list.move(fromOffsets: [3], toOffset: 0) // the typed time follows its frame, the others their place
        #expect((0..<4).map(list.time(at:)) == [42, 100.5, 7, 101.5])
        list.setTypedTime(nil, of: 3)
        #expect(list.time(at: 0) == 100)
        let steps = list.steps
        #expect(steps.map(\.id) == [3, 0, 1, 2])
        #expect(steps.map(\.time) == [100, 100.5, 7, 101.5])
        #expect(steps.map(\.location.lastPathComponent) == ["d", "a", "b", "c"])
    }

    /// A solver's case opened again: the remembered order and times, removed steps out, new ones after.
    @Test func reconciledWithSolverSteps() {
        let steps = (0..<4).map { TimeStep(id: $0, time: Double($0), location: Self.folder.appending(path: "\($0)", directoryHint: .isDirectory)) }
        var list = FrameList(steps: Array(steps.prefix(3)), solver: "OpenFOAM")
        list.reverse()
        list.remove(atOffsets: [1]) // step 1
        list.setTypedTime(9, of: 0)
        #expect(list.removed == [steps[1].location.standardizedFileURL.path])
        // The run went on: a step 3 now; the loader numbered its steps again.
        let again = list.reconciled(with: steps)
        #expect(again.frames.map(\.id) == [2, 0, 3])
        #expect(again.frames.map(\.typedTime) == [nil, 9, nil])
        #expect(again.steps.map(\.time) == [2, 9, 3])
        #expect(again.nextID == 4)
    }

    @Test func remembered() throws {
        var list = Self.list(["b.dat", "a.dat"], times: [1, nil])
        (list.start, list.step) = (5, 2)
        list.setTypedTime(3, of: 1)
        list.remove(atOffsets: [0])
        let back = try JSONDecoder().decode(FrameList.self, from: try JSONEncoder().encode(list))
        #expect(back == list)
        #expect(back.nextID == 2)
    }
}
