import MeshCore
import MeshPreview
import SwiftUI

/// The Quick Look preview's caption (DESIGN.md §6): the file's name, then its counts, its size
/// and unit, and for cases the steps and fields, on glass over the 3D view's bottom left.
struct PreviewCaption: View {
    let name: String
    let info: PreviewInfo
    /// A heavy STL drawn simplified.
    var isSimplified = false

    var body: some View {
        VStack(alignment: .leading, spacing: UIStandards.Spacing.facts) {
            Text(name)
                .font(UIStandards.Fonts.heading)
                .lineLimit(1)
                .truncationMode(.middle)
            ForEach(Self.lines(info, isSimplified: isSimplified), id: \.self) { line in
                Text(line)
                    .font(UIStandards.Fonts.caption)
                    .foregroundStyle(UIStandards.Colors.secondary)
                    .monospacedDigit()
            }
        }
        .padding(UIStandards.Spacing.panel)
        .overlayGlass(in: RoundedRectangle(cornerRadius: UIStandards.Spacing.panel, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    /// "STEP · 289 parts", "78,024 nodes · 88,478 cells", "1.2 × 0.4 × 0.4 m", "601 steps · 25 fields".
    static func lines(_ info: PreviewInfo, isSimplified: Bool) -> [String] {
        var lines: [String] = []
        var first = [info.formatName]
        if let parts = info.partCount { first.append(parts == 1 ? String(localized: "1 part") : String(localized: "\(parts) parts")) }
        if info.isLine { first.append(String(localized: "1D")) } else if info.isFlat { first.append(String(localized: "2D")) }
        if isSimplified { first.append(String(localized: "simplified")) }
        lines.append(first.joined(separator: " · "))
        let counts = [info.nodeCount.map { String(localized: "\($0.formatted()) nodes") },
                      info.cellCount.map { String(localized: "\($0.formatted()) cells") }].compactMap { $0 }
        if !counts.isEmpty { lines.append(counts.joined(separator: " · ")) }
        if let bounds = info.bounds {
            let size = bounds.size
            let sides = (info.isFlat ? [size.x, size.y, size.z].filter { $0 > 0 } : [size.x, size.y, size.z])
                .map(UIStandards.Numbers.short).joined(separator: " × ")
            lines.append(info.unit.map { "\(sides) \($0.symbol)" } ?? sides)
        }
        let results = [info.timeStepCount.flatMap { $0 > 1 ? String(localized: "\($0) steps") : nil },
                       info.fieldCount.flatMap { $0 > 0 ? String(localized: "\($0) fields") : nil }].compactMap { $0 }
        if !results.isEmpty { lines.append(results.joined(separator: " · ")) }
        return lines
    }
}
