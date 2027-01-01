import SwiftUI

/// A button for the keywords of the selected photos. What it does is only for those that were selected
/// when the press began.
///
/// SwiftUI's `Button` only says when a click is over. While the mouse button is down, the app goes on: keys,
/// checks and changes that end can select other photos. The gesture beside the button says when the mouse
/// button went down, also if the pointer leaves the button and comes back. A press without the mouse, by
/// Space or VoiceOver, ends where it begins.
///
/// What turns the button off waits until the mouse button is up. SwiftUI would otherwise forget the
/// gesture, but not the click if the button is on again by then, and nobody would know anymore which
/// photos that was for. The action says itself why it can't change them.
struct PhotoButton<Content: View>: View {
    let model: AppModel
    /// Says that the button went away during a press, because others are selected by then. Nil if that
    /// belongs to the message about keywords.
    var refuse: ((PhotosMeant) -> Void)?
    let action: (PhotosMeant) -> Void
    @ViewBuilder let label: Content

    /// An object, because the gesture and the button can end in either order, and because changing it
    /// must not draw the button again.
    private final class Press {
        let photos: PhotosMeant
        var isOver = false
        /// Whether the button ran its action, which says itself if others are selected.
        var hasActed = false

        init(_ photos: PhotosMeant) { self.photos = photos }
    }

    /// The press with the mouse that is under way.
    @State private var press: Press?
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button {
            press?.hasActed = true
            action(press?.photos ?? model.photosNow)
        } label: {
            label
        }
        .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in begin() }.onEnded { _ in end() })
        .environment(\.isEnabled, isEnabled || press != nil)
        // Then the gesture never ends.
        .onDisappear { sayIfOthersAreSelected(press) }
    }

    /// Called again whenever the pointer moves.
    private func begin() {
        if press?.isOver != false {
            press = Press(model.photosNow)
        }
    }

    private func end() {
        press?.isOver = true
        // Not at once, because the button may still need it. By then, the next press can have begun.
        Task { [ended = press] in
            // Another selection can have moved the button away from the pointer.
            sayIfOthersAreSelected(ended)
            if press === ended {
                press = nil
            }
        }
    }

    private func sayIfOthersAreSelected(_ press: Press?) {
        if let press, !press.hasActed, !model.areStillMeant(press.photos) {
            if let refuse {
                refuse(press.photos)
            } else {
                model.setKeywordError(.selectionChanged)
            }
        }
    }
}
