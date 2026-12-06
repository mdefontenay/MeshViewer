import Foundation
import MeshCore
import Observation

/// Looks at the files of a frame list in the background (DESIGN.md §5.11): each one's time, mesh
/// and results (`FrameInfo`: its layout only, a few at once), for the list to show the times and
/// say which files are on another mesh or have no results.
@MainActor @Observable
final class FrameChecker {
    private(set) var infos: [URL: FrameInfo] = [:]
    /// Files being looked at; 0 when done.
    private(set) var pending = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var queued: [URL] = []

    /// Looks at the files not seen yet. Folders (a solver's steps) aren't looked at.
    func check(_ urls: [URL]) {
        let new = urls.filter { infos[$0] == nil && !queued.contains($0) && !$0.hasDirectoryPath }
        guard !new.isEmpty else { return }
        queued += new
        pending = queued.count
        guard task == nil else { return }
        task = Task { [weak self] in
            while let self, !Task.isCancelled, !queued.isEmpty {
                let batch = Array(queued.prefix(4))
                let read = await Self.read(batch)
                guard !Task.isCancelled else { return }
                for (url, info) in read { infos[url] = info }
                queued.removeFirst(min(batch.count, queued.count))
                pending = queued.count
            }
            self?.task = nil
        }
    }

    @concurrent
    private static func read(_ urls: [URL]) async -> [(URL, FrameInfo)] {
        await withTaskGroup(of: (URL, FrameInfo).self) { group in
            for url in urls { group.addTask { (url, FrameInfo.read(url)) } }
            return await group.reduce(into: []) { $0.append($1) }
        }
    }

    /// The list with the times its files give, where it doesn't know them yet.
    func withFileTimes(_ list: FrameList) -> FrameList {
        var out = list
        for i in out.frames.indices where out.frames[i].fileTime == nil {
            out.frames[i].fileTime = infos[out.frames[i].url]?.time
        }
        return out
    }

    /// Why a file can't be a frame of this list, as a sentence; nil if it can (or isn't known yet).
    func problem(of frame: FrameList.Frame, in list: FrameList) -> String? {
        guard let info = infos[frame.url] else { return nil }
        if let problem = info.problem { return problem }
        if !info.hasResults { return String(localized: "This file has no results to animate.") }
        if let reference = referenceSignature(list), let signature = info.meshSignature, signature != reference {
            return String(localized: "This file’s mesh isn’t the same as the first file’s: its frame shows no colors.")
        }
        return nil
    }

    /// The files on another mesh than the first file with results.
    func otherMeshes(_ list: FrameList) -> [FrameList.Frame] {
        guard let reference = referenceSignature(list) else { return [] }
        return list.frames.filter { frame in
            guard let info = infos[frame.url], info.hasResults, let signature = info.meshSignature else { return false }
            return signature != reference
        }
    }

    /// The files that can't be frames at all (no results, unreadable).
    func unusable(_ list: FrameList) -> [FrameList.Frame] {
        list.frames.filter { frame in infos[frame.url].map { !$0.hasResults || $0.problem != nil } ?? false }
    }

    /// The mesh of the first file with results: the case's.
    private func referenceSignature(_ list: FrameList) -> [Int]? {
        for frame in list.frames {
            guard let info = infos[frame.url] else { return nil } // not known yet: wait for it
            if info.hasResults, info.problem == nil { return info.meshSignature }
        }
        return nil
    }

    isolated deinit { task?.cancel() }
}
