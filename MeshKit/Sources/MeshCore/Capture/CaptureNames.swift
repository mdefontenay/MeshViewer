import Foundation

/// Screenshots' file names (DESIGN.md §8.14): the file's or case's name, then the date and time
/// as macOS names its screenshots ("wing 2026-12-01 at 14.03.22.png"), and " 2", " 3"… when that
/// name is taken: an existing file is never replaced.
public enum CaptureNames {
    /// The name without its extension ("wing.stl" → "wing"; a case folder keeps its name).
    public static func baseName(ofFile path: String?, fallback: String) -> String {
        guard let path else { return fallback }
        let url = URL(filePath: path)
        let name = url.hasDirectoryPath || url.pathExtension.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        return name.isEmpty ? fallback : name
    }

    /// The date and time part, in the user's time zone, digits only (sorts in time order).
    public static func stamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d-%02d-%02d at %02d.%02d.%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0,
                      c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }

    /// The first free file in `folder`.
    public static func url(in folder: URL, base: String, date: Date, fileExtension: String,
                           exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        // A "/" or ":" in a part of the name would make a folder or be refused by Finder.
        let clean = base.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let stem = "\(clean) \(stamp(date))"
        var url = folder.appending(path: "\(stem).\(fileExtension)", directoryHint: .notDirectory)
        var number = 2
        while exists(url) {
            url = folder.appending(path: "\(stem) \(number).\(fileExtension)", directoryHint: .notDirectory)
            number += 1
        }
        return url
    }
}
