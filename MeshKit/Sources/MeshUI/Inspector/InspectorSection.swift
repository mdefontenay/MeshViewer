import SwiftUI

/// The inspector's three sections, chosen by the toolbar icons. Each has tabs for its subsections.
enum InspectorSection: Int, CaseIterable, Identifiable {
    case display, measure, analyze

    var id: Int { rawValue }

    var title: LocalizedStringResource {
        switch self {
        case .display: "Display"
        case .measure: "Measure"
        case .analyze: "Analyze"
        }
    }

    var symbol: String {
        switch self {
        case .display: "paintbrush"
        case .measure: "pencil.and.ruler"
        case .analyze: "chart.stackedarea"
        }
    }

    /// Menu and help tag key (with ⌃⌘).
    var key: KeyEquivalent {
        switch self {
        case .display: "d"
        case .measure: "m"
        case .analyze: "a"
        }
    }

    /// For help tags: name and shortcut only.
    var help: String {
        switch self {
        case .display: String(localized: "Display (⌃⌘D)")
        case .measure: String(localized: "Measure (⌃⌘M)")
        case .analyze: String(localized: "Analyze (⌃⌘A)")
        }
    }

    var tabs: [InspectorTab] {
        switch self {
        case .display: [.section, .edit]
        case .measure: [.measure, .cellQuality, .probes]
        case .analyze: [.postProcessing, .inflation]
        }
    }
}

/// A subsection, shown as a tab under the section's icon.
enum InspectorTab: String, Hashable {
    case section, edit
    case measure, cellQuality, probes
    case postProcessing, inflation

    var title: LocalizedStringResource {
        switch self {
        case .section: "Section"
        case .edit: "Edit"
        case .measure: "Measure"
        case .cellQuality: "Cell Quality"
        case .probes: "Probes"
        case .postProcessing: "Post-processing"
        case .inflation: "Inflation"
        }
    }
}

extension InspectorTab {
    /// A tab remembered for a file: Contour and Plot (before 3.0b1's Post-processing) are Post-processing.
    init?(stored: String) {
        switch stored {
        case "contour", "plot": self = .postProcessing
        default: self.init(rawValue: stored)
        }
    }
}
