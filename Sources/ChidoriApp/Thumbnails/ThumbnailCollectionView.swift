import AppKit

/// NSCollectionView subclass that asks the coordinator for a context menu
/// for the item under the pointer.
final class ThumbnailCollectionView: NSCollectionView {
    weak var coordinator: ThumbnailGridView.Coordinator?
    var menuProvider: ((IndexPath?) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        return menuProvider?(indexPathForItem(at: point))
    }

    override func mouseDown(with event: NSEvent) {
        coordinator?.click(
            indexPathForItem(at: convert(event.locationInWindow, from: nil)), modifiers: event.modifierFlags)
    }
}
