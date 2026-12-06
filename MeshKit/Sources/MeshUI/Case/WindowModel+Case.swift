import MeshCore

/// Settings ▸ Case (DESIGN.md §5.11): the frames of the case in this window, changed live.
extension WindowModel {
    func setCaseFrames(_ list: FrameList, of document: MeshDocument) {
        guard document.frames != nil, list != document.frames, !list.isEmpty,
              let fields = document.loaded?.model.fields else { return }
        document.rememberCaseFrames(list)
        applyCaseFrames(list, to: fields)
    }

    /// The animation, the contour shown and the plots follow the new order at once; the steps
    /// already read stay read (they're kept by id).
    func applyCaseFrames(_ list: FrameList, to fields: SolutionFields) {
        guard !list.isEmpty else { return }
        fields.setSteps(list.steps)
        contour.timelineChanged()
    }
}
