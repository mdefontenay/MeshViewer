import Foundation
import MeshPreview
import Testing
@testable import MeshUI

/// Settings ▸ General ▸ Previews: stored where the renderer (and the Quick Look extensions) read them.
@MainActor
struct PreviewSettingsUITests {
    @Test func bothTogglesPersistAndAreReadByTheRenderer() throws {
        try ViewerSettingsTests.withStore { store in
            let preferences = ViewerPreferences(store: store, previewStore: store)
            #expect(preferences.showsPreviews && !preferences.allowsHeavyPreviews)
            #expect(PreviewSettings.current(in: store) == PreviewSettings())
            preferences.allowsHeavyPreviews = true
            #expect(PreviewSettings.current(in: store).budget.memoryBytes == 300 << 20)
            preferences.showsPreviews = false
            #expect(!PreviewSettings.current(in: store).showsPreviews)
            let again = ViewerPreferences(store: store, previewStore: store)
            #expect(!again.showsPreviews && again.allowsHeavyPreviews)
        }
    }

    /// They're General's: Restore Defaults puts both back, and changes count as not default.
    @Test func restoreDefaultsTurnsPreviewsBackOnAndNotHeavy() throws {
        try ViewerSettingsTests.withStore { store in
            let preferences = ViewerPreferences(store: store, previewStore: store)
            #expect(preferences.isGeneralDefault)
            preferences.showsPreviews = false
            #expect(!preferences.isGeneralDefault)
            preferences.showsPreviews = true
            preferences.previewsUseFileColors = true
            #expect(!preferences.isGeneralDefault)
            #expect(PreviewSettings.current(in: store).usesFileColors)
            preferences.allowsHeavyPreviews = true
            #expect(!preferences.isGeneralDefault)
            preferences.restoreGeneral()
            #expect(preferences.isGeneralDefault)
            #expect(PreviewSettings.current(in: store) == PreviewSettings())
        }
    }

    /// The app's own settings and the previews' go to different stores: the shared one is the App Group's.
    @Test func previewsGoToTheAppGroup() {
        #expect(PreviewSettings.appGroup.hasPrefix("AKYJ9924PB."))
        #expect(ViewerSettings.previewStore === PreviewSettings.sharedStore)
    }
}


/// Settings ▸ Camera reaches the Quick Look preview through the App Group.
@MainActor
struct PreviewCameraSettingsTests {
    @Test func cameraSettingsAreCopiedToThePreviews() throws {
        try ViewerSettingsTests.withStore { store in
            let preferences = ViewerPreferences(store: store, previewStore: store)
            #expect(PreviewSettings.current(in: store).turntable == false)
            preferences.orbitStyle = .turntable
            preferences.scrollZoomDirection = .forwardZoomsIn
            preferences.opensInPerspective = true
            let previews = PreviewSettings.current(in: store)
            #expect(previews.turntable && previews.scrollForwardZoomsIn && previews.perspective)
            preferences.restoreCamera()
            #expect(!PreviewSettings.current(in: store).turntable && !PreviewSettings.current(in: store).scrollForwardZoomsIn)
        }
    }
}
