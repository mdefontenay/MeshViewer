import Observation

/// The document window last in front, for Settings ▸ File. The Settings window is itself the key
/// window, so it can't ask for the focused window: each document window registers here when it
/// becomes key and leaves when it closes. Settings reads it only while it is open.
@MainActor @Observable
final class ActiveDocument {
    static let shared = ActiveDocument()

    private(set) var document: MeshDocument?
    private(set) var model: WindowModel?

    func activate(_ document: MeshDocument, _ model: WindowModel) {
        guard self.document !== document || self.model !== model else { return }
        self.document = document
        self.model = model
    }

    /// A closing window stops being the active document, unless another has taken over.
    func deactivate(_ document: MeshDocument) {
        guard self.document === document else { return }
        self.document = nil
        model = nil
    }
}
