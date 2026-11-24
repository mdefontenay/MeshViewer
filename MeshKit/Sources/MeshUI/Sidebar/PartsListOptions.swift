import Foundation
import MeshCore
import Observation

/// What the parts list shows, for one window: the search field's text, the sort, the limits and
/// Isolate McMaster Parts (kept for every file, `ViewerSettings`). The list rebuilds its rows
/// when any of these change.
@MainActor @Observable
final class PartsListModel {
    var searchText = "" {
        didSet { query = PartQuery(parsing: searchText) }
    }
    /// The search text parsed: name and typed limits ("size > 20").
    private(set) var query = PartQuery()
    var options = PartListOptions(isolatesMcMaster: ViewerSettings.isolatesMcMasterParts,
                                  groupsByName: ViewerSettings.groupsPartsByName)

    var isolatesMcMaster: Bool {
        get { options.isolatesMcMaster }
        set {
            options.isolatesMcMaster = newValue
            ViewerSettings.isolatesMcMasterParts = newValue
        }
    }

    var groupsByName: Bool {
        get { options.groupsByName }
        set {
            options.groupsByName = newValue
            ViewerSettings.groupsPartsByName = newValue
        }
    }

    /// Whether the list leaves parts out: search text or limits.
    var isFiltering: Bool { !query.text.isEmpty || !query.limits.isEmpty || !options.limits.isEmpty }

    /// The limits in effect, from the menu and typed in the search field.
    var limits: PartLimits { options.limits.intersection(query.limits) }
}

extension ViewerSettings {
    /// On by default; one choice for every file.
    static var groupsPartsByName: Bool {
        get { store.object(forKey: "GroupsPartsByName") as? Bool ?? true }
        set { store.set(newValue, forKey: "GroupsPartsByName") }
    }

    /// Off by default; one choice for every file.
    static var isolatesMcMasterParts: Bool {
        get { store.bool(forKey: "IsolatesMcMasterParts") }
        set { store.set(newValue, forKey: "IsolatesMcMasterParts") }
    }
}
