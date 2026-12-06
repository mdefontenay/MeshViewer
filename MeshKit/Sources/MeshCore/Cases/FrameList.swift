import Foundation

/// A case's frames in the animation's order, as the Choose Files sheet and Settings ▸ Case edit
/// them (DESIGN.md §5.11), remembered per folder. For files chosen by hand it is the case; for a
/// solver's case it reorders, removes and retimes the loader's steps (`reconciled(with:)`).
public struct FrameList: Sendable, Equatable, Codable {
    public struct Frame: Sendable, Equatable, Codable, Identifiable {
        /// The step's id (`TimeStep.id`): never reused within a list, so what was read stays right.
        public let id: Int
        public let url: URL
        /// The time the file gives (Tecplot's SOLUTIONTIME, OpenFOAM's folder name); nil if none.
        public var fileTime: Double?
        /// Typed in the list: wins over the file's.
        public var typedTime: Double?
        public var modified: Date?

        public init(id: Int, url: URL, fileTime: Double? = nil, typedTime: Double? = nil, modified: Date? = nil) {
            self.id = id
            self.url = url
            self.fileTime = fileTime
            self.typedTime = typedTime
            self.modified = modified
        }

        public var name: String { url.lastPathComponent }

        /// The last number in the name ("flow_0120.dat": 120, "t1.5e-3.dat": 0.0015); nil without one.
        public var numberInName: Double? { Self.lastNumber(in: url.deletingPathExtension().lastPathComponent) }

        static func lastNumber(in name: String) -> Double? {
            guard let match = name.matches(of: /\d+(?:\.\d+)?(?:[eE][-+]?\d+)?/).last else { return nil }
            return Double(name[match.range])
        }
    }

    /// How the list can sort itself (then Reverse turns any of them around).
    public enum Sort: String, CaseIterable, Sendable {
        /// By name, numbers in it compared as numbers: "step2" before "step10".
        case name
        /// By the last number in the name.
        case numberInName
        case dateModified
        /// By the time each frame has (the file's or typed).
        case time
    }

    public var frames: [Frame]
    /// Frames without a time of their own (the file's or typed) are at `start + place × step`.
    public var start: Double = 0
    public var step: Double = 1
    /// The solver whose steps these are; nil: files chosen by hand.
    public var solver: String?
    /// A solver's steps taken out (their locations' paths): they stay out when the case opens again.
    public var removed: [String] = []
    /// The next frame's id.
    public private(set) var nextID: Int

    public init(frames: [Frame] = [], solver: String? = nil) {
        self.frames = frames
        self.solver = solver
        nextID = (frames.map(\.id).max() ?? -1) + 1
    }

    /// A solver's steps as they open, in the loader's order.
    public init(steps: [TimeStep], solver: String) {
        self.init(frames: steps.map { Frame(id: $0.id, url: $0.location, fileTime: $0.time) }, solver: solver)
    }

    public var isEmpty: Bool { frames.isEmpty }

    /// A frame's time: typed, else the file's, else `start + place × step`.
    public func time(at index: Int) -> Double {
        frames[index].typedTime ?? frames[index].fileTime ?? start + Double(index) * step
    }

    /// The frames as a case's time steps, in this order.
    public var steps: [TimeStep] {
        frames.indices.map { i in
            let number = frames[i].numberInName.flatMap { $0 == $0.rounded() && abs($0) < 1e15 ? Int($0) : nil }
            return TimeStep(id: frames[i].id, time: time(at: i), number: number, location: frames[i].url)
        }
    }

    // MARK: - Editing

    public mutating func sort(_ order: Sort) {
        func byName(_ a: Frame, _ b: Frame) -> Bool { a.name.localizedStandardCompare(b.name) == .orderedAscending }
        // Frames without the key go after the others, by name.
        func by<K: Comparable>(_ key: @escaping (Frame) -> K?) -> (Frame, Frame) -> Bool {
            { a, b in
                switch (key(a), key(b)) {
                case let (x?, y?): x != y ? x < y : byName(a, b)
                case (.some, nil): true
                case (nil, .some): false
                case (nil, nil): byName(a, b)
                }
            }
        }
        switch order {
        case .name: frames.sort(by: byName)
        case .numberInName: frames.sort(by: by(\.numberInName))
        case .dateModified: frames.sort(by: by(\.modified))
        case .time: frames.sort(by: by { $0.typedTime ?? $0.fileTime })
        }
    }

    public mutating func reverse() { frames.reverse() }

    /// A drag in the list (SwiftUI's `onMove` offsets).
    public mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let moving = source.map { frames[$0] }
        let before = source.count { $0 < destination }
        for i in source.reversed() { frames.remove(at: i) }
        frames.insert(contentsOf: moving, at: min(max(destination - before, 0), frames.count))
    }

    public mutating func remove(atOffsets offsets: IndexSet) {
        if solver != nil { removed += offsets.map { frames[$0].url.standardizedFileURL.path } }
        for i in offsets.reversed() { frames.remove(at: i) }
    }

    /// Files added at the end, those already in the list left out; their dates read from the disk.
    /// Returns the frames added.
    @discardableResult
    public mutating func add(_ urls: [URL], times: [URL: Double] = [:]) -> [Frame] {
        let known = Set(frames.map { $0.url.standardizedFileURL.path })
        var added: [Frame] = []
        for url in urls where !known.contains(url.standardizedFileURL.path) && !added.contains(where: { $0.url == url }) {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            added.append(Frame(id: nextID, url: url, fileTime: times[url], modified: modified))
            nextID += 1
        }
        frames += added
        return added
    }

    /// A frame's time typed in the list; nil goes back to the file's (or the start and step).
    public mutating func setTypedTime(_ time: Double?, of id: Int) {
        guard let i = frames.firstIndex(where: { $0.id == id }) else { return }
        frames[i].typedTime = time
    }

    /// A solver's case opened again: the loader's steps in the remembered order, with their typed
    /// times; steps removed stay out, new steps (a run still going) come after, in the loader's order.
    public func reconciled(with steps: [TimeStep]) -> FrameList {
        let byPath = Dictionary(steps.map { ($0.location.standardizedFileURL.path, $0) }, uniquingKeysWith: { a, _ in a })
        var out = self
        out.frames = frames.compactMap { frame in
            byPath[frame.url.standardizedFileURL.path].map {
                Frame(id: $0.id, url: $0.location, fileTime: $0.time, typedTime: frame.typedTime, modified: frame.modified)
            }
        }
        let known = Set(frames.map { $0.url.standardizedFileURL.path } + removed)
        out.frames += steps.filter { !known.contains($0.location.standardizedFileURL.path) }
            .map { Frame(id: $0.id, url: $0.location, fileTime: $0.time) }
        out.nextID = max(nextID, (steps.map(\.id).max() ?? -1) + 1)
        return out
    }
}
