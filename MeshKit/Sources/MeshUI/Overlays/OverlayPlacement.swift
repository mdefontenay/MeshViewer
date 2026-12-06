import SwiftUI

/// Where the user dragged the 3D view's overlays to, as a distance from their default place
/// (zero = the default). Kept for the window while it is open.
@MainActor @Observable
final class OverlayPlacement {
    var colorBar = CGSize.zero
    var player = CGSize.zero
    var indicator = CGSize.zero
}

/// Makes an overlay draggable: a closed hand while dragging, a double click
/// puts it back in its default place. Its own controls (buttons, slider) keep working.
private struct DraggableOverlay: ViewModifier {
    @Binding var offset: CGSize
    /// The window's size: the overlay can't be dragged further than that from its place.
    let limit: CGSize
    @State private var start: CGSize?

    func body(content: Content) -> some View {
        content
            .contentShape(.rect)
            .pointerStyle(start == nil ? nil : .grabActive) // the hand only while dragging
            .onTapGesture(count: 2) { offset = .zero }
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { drag in
                        let from = start ?? offset
                        start = from
                        offset = CGSize(width: min(max(from.width + drag.translation.width, -limit.width), limit.width),
                                        height: min(max(from.height + drag.translation.height, -limit.height), limit.height))
                    }
                    .onEnded { _ in start = nil })
            .offset(offset)
    }
}

extension View {
    /// The user can drag this around the 3D view; a double click brings it back.
    func draggable(_ offset: Binding<CGSize>, within limit: CGSize) -> some View {
        modifier(DraggableOverlay(offset: offset, limit: limit))
    }
}
