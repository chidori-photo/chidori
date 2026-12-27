import AppKit
import SwiftUI

/// The menu for the collection folder that a smart collection is in.
///
/// AppKit's own, as in the rules below it: SwiftUI's takes the keyboard only while Keyboard
/// Navigation is on in System Settings.
struct CollectionPlaceMenu: NSViewRepresentable {
    let places: [CollectionPlace]
    @Binding var folderID: Int64?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = PlaceButton(frame: .zero, pullsDown: false)
        button.target = context.coordinator
        button.action = #selector(Coordinator.choose)
        button.setAccessibilityLabel("In")
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // The name is at the end of the path.
        button.cell?.lineBreakMode = .byTruncatingHead
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        let coordinator = context.coordinator
        coordinator.onChoose = { folderID = $0 }
        if coordinator.places != places {
            coordinator.places = places
            button.removeAllItems()
            // Not `addItem(withTitle:)`, which removes an item with the same title.
            places.forEach { button.menu?.addItem(NSMenuItem(title: $0.path, action: nil, keyEquivalent: "")) }
        }
        let chosen = places.firstIndex { $0.folderID == folderID }
        button.selectItem(at: chosen ?? -1)
        button.toolTip = chosen.map { places[$0].path }
    }

    @MainActor
    final class Coordinator: NSObject {
        var onChoose: (Int64?) -> Void = { _ in }
        var places: [CollectionPlace] = []

        @objc func choose(_ button: NSPopUpButton) {
            if places.indices.contains(button.indexOfSelectedItem) {
                onChoose(places[button.indexOfSelectedItem].folderID)
            }
        }
    }

    /// Tab reaches it whatever Keyboard Navigation is set to, and Space opens it.
    private final class PlaceButton: NSPopUpButton {
        override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }

        override func keyDown(with event: NSEvent) {
            if event.charactersIgnoringModifiers == " ", !event.isARepeat {
                performClick(nil)
            } else {
                super.keyDown(with: event)
            }
        }
    }
}

#if DEBUG
#Preview("The place of a smart collection") {
    @Previewable @State var folderID: Int64? = 1
    CollectionPlaceMenu(places: PreviewFixtures.makeCollectionsModel().collections.places, folderID: $folderID)
        .frame(width: 260)
        .padding()
}
#endif
