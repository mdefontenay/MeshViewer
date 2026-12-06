import Foundation
import MeshCore
import Observation

/// What the parts list shows, for one window: the search field's text, the sort, the limits and
/// Isolate McMaster Parts or Isolate Material Parts (kept for every file, `ViewerSettings`). The list rebuilds its rows
/// when any of these change.
@MainActor @Observable
final class PartsListModel {
    var searchText = "" {
        didSet { query = PartQuery(parsing: searchText) }
    }
    /// The search text parsed: name and typed limits ("size > 20").
    private(set) var query = PartQuery()
    var options = PartListOptions(isolatesMcMaster: ViewerSettings.isolatesMcMasterParts,
                                  isolatesMaterial: ViewerSettings.isolatesMaterialParts,
                                  groupsByName: ViewerSettings.groupsPartsByName)

    var isolatesMcMaster: Bool {
        get { options.isolatesMcMaster }
        set { isolation = newValue ? .mcMaster : (isolation == .mcMaster ? .none : isolation) }
    }

    var isolatesMaterial: Bool {
        get { options.isolatesMaterial }
        set { isolation = newValue ? .material : (isolation == .material ? .none : isolation) }
    }

    /// McMaster parts or parts with a material: one choice, never both (kept for every file).
    var isolation: PartListOptions.Isolation {
        get { options.isolation }
        set {
            options.isolation = newValue
            ViewerSettings.isolatesMcMasterParts = newValue == .mcMaster
            ViewerSettings.isolatesMaterialParts = newValue == .material
        }
    }

    /// Parts in the file's colors, or in the palette's (as before files gave colors). Kept for every file.
    var usesFileColors = ViewerSettings.usesFileColors {
        didSet {
            ViewerSettings.usesFileColors = usesFileColors
            if usesFileColors != oldValue { onColorsChange?(usesFileColors) }
        }
    }
    /// The window applies the choice to the parts and the 3D view.
    @ObservationIgnored var onColorsChange: ((Bool) -> Void)?

    var groupsByName: Bool {
        get { options.groupsByName }
        set {
            options.groupsByName = newValue
            ViewerSettings.groupsPartsByName = newValue
        }
    }

    /// The limits in effect, from the menu and typed in the search field.
    var limits: PartLimits { options.limits.intersection(query.limits) }
}

extension ViewerSettings {
    /// On by default; one choice for every file.
    static var groupsPartsByName: Bool {
        get { store.object(forKey: "GroupsPartsByName") as? Bool ?? true }
        set { store.set(newValue, forKey: "GroupsPartsByName") }
    }

    /// On by default; one choice for every file.
    static var usesFileColors: Bool {
        get { store.object(forKey: "UsesFileColors") as? Bool ?? true }
        set { store.set(newValue, forKey: "UsesFileColors") }
    }

    /// Off by default; one choice for every file.
    static var isolatesMaterialParts: Bool {
        get { store.bool(forKey: "IsolatesMaterialParts") }
        set { store.set(newValue, forKey: "IsolatesMaterialParts") }
    }

    /// Off by default; one choice for every file.
    static var isolatesMcMasterParts: Bool {
        get { store.bool(forKey: "IsolatesMcMasterParts") }
        set { store.set(newValue, forKey: "IsolatesMcMasterParts") }
    }
}
