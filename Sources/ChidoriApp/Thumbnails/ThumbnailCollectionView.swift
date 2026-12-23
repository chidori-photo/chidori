import AppKit

/// Passes clicks, keys and context menus on to the coordinator.
///
/// `NSCollectionView` could select items by itself, but not as this app needs it:
///
/// - It keeps an `IndexPath` for each selected item. With a million of them, every
///   change blocks the window for about a second, in the grid and the filmstrip each.
/// - Shift-click adds only the clicked item instead of the range up to it.
/// - It forgets where a range started when the app sets the selection, which
///   happens whenever the other view or a refresh changes it.
///
/// So its own selection stays empty. `AppModel.selection` is the only one, and the
/// cells show it.
final class ThumbnailCollectionView: NSCollectionView, PhotoKeyView {
    weak var coordinator: ThumbnailGridView.Coordinator?
    /// Whether it gets the keyboard as soon as it is in the window.
    var takesKeyboard = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if takesKeyboard {
            window?.makeFirstResponder(self)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        coordinator?.makeContextMenu(for: indexPath(at: event))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let indexPath = indexPath(at: event)
        coordinator?.click(indexPath, modifiers: event.modifierFlags)
        if event.clickCount == 2, indexPath != nil,
           event.modifierFlags.isDisjoint(with: [.shift, .command]) {
            coordinator?.openLoupe()
        }
    }

    private func indexPath(at event: NSEvent) -> IndexPath? {
        indexPathForItem(at: convert(event.locationInWindow, from: nil))
    }

    // MARK: - Keys

    override func keyDown(with event: NSEvent) {
        if coordinator?.performPhotoKey(event) != true {
            super.keyDown(with: event)
        }
    }

    // AppKit turns keys and menu items into these messages to the focused view.

    override func moveLeft(_ sender: Any?) { coordinator?.move(.left, extending: false) }
    override func moveRight(_ sender: Any?) { coordinator?.move(.right, extending: false) }
    override func moveUp(_ sender: Any?) { coordinator?.move(.up, extending: false) }
    override func moveDown(_ sender: Any?) { coordinator?.move(.down, extending: false) }
    override func moveLeftAndModifySelection(_ sender: Any?) { coordinator?.move(.left, extending: true) }
    override func moveRightAndModifySelection(_ sender: Any?) { coordinator?.move(.right, extending: true) }
    override func moveUpAndModifySelection(_ sender: Any?) { coordinator?.move(.up, extending: true) }
    override func moveDownAndModifySelection(_ sender: Any?) { coordinator?.move(.down, extending: true) }

    override func selectAll(_ sender: Any?) {
        coordinator?.selectAll()
    }

    /// Escape.
    override func cancelOperation(_ sender: Any?) {
        if coordinator?.clearSelection() != true {
            // With nothing to clear, Escape can still leave full screen.
            nextResponder?.doCommand(by: #selector(cancelOperation(_:)))
        }
    }

    // MARK: - Accessibility

    override func accessibilitySelectedChildren() -> [Any]? {
        coordinator?.selectedCellViews
    }
}

/// Tells when macOS has arranged its parts, which it also does after the toolbars
/// began to cover more or less of the photos.
final class ThumbnailScrollView: NSScrollView {
    var onTile: (() -> Void)?

    override func tile() {
        super.tile()
        onTile?()
    }
}
