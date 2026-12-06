import Foundation
import MeshCore

/// One line per Quick Look request in the system log, for measuring inside the extension's own
/// process: `log show --predicate 'subsystem == "MeshViewer" AND eventMessage CONTAINS "Quick Look"'`.
public enum QuickLookLog {
    public static func request(_ what: String, url: URL, kind: PreviewRenderer.Preview.Kind, fallback: PreviewFallback?,
                               settings: PreviewSettings, start: ContinuousClock.Instant) {
        let ms = (ContinuousClock.now - start) / .milliseconds(1)
        let (now, peak) = Footprint.nowAndPeak()
        Diagnostics.log.info("""
            Quick Look \(what, privacy: .public) \(url.lastPathComponent, privacy: .public): \(String(describing: kind), privacy: .public)\
            \(fallback.map { " (\($0))" } ?? "", privacy: .public), settings: previews \(settings.showsPreviews ? "on" : "off", privacy: .public), \
            heavy \(settings.allowsHeavyPreviews ? "on" : "off", privacy: .public), \
            \(ms, format: .fixed(precision: 1)) ms, footprint \(Double(now) / 1_048_576, format: .fixed(precision: 1)) MB, \
            peak \(Double(peak) / 1_048_576, format: .fixed(precision: 1)) MB
            """)
    }
}
