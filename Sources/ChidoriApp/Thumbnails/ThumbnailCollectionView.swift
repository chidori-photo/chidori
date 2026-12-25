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

    override func becomeFirstResponder() -> Bool {
        let hasKeyboard = super.becomeFirstResponder()
        showKeyboard(hasKeyboard)
        return hasKeyboard
    }

    override func resignFirstResponder() -> Bool {
        let gaveUp = super.resignFirstResponder()
        showKeyboard(!gaveUp)
        return gaveUp
    }

    private func showKeyboard(_ hasKeyboard: Bool) {
        (enclosingScrollView as? ThumbnailScrollView)?.keyboardFrame.hasKeyboard = hasKeyboard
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

/// Lets the photos stay where they are when a bar over them comes or goes.
///
/// Its scroll view would otherwise move them as soon as they are scrolled farther than the
/// bars that are left allow: at the start, once a message is gone, and in a folder with few
/// photos also when one comes.
final class ThumbnailClipView: NSClipView {
    /// How far the photos were scrolled when the bars changed. Until the user scrolls back
    /// to where the photos normally end, they may stay there.
    private var held: CGFloat?

    func hold() {
        held = bounds.minY
    }

    /// Call it after scrolling.
    func releaseIfPossible() {
        if let held, held != bounds.minY, super.constrainBoundsRect(bounds).minY == bounds.minY {
            self.held = nil
        }
    }

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var allowed = super.constrainBoundsRect(proposedBounds)
        if let held {
            allowed.origin.y = min(max(proposedBounds.minY, min(allowed.minY, held)), max(allowed.minY, held))
        }
        return allowed
    }
}

/// Shows whether the photos in it have the keyboard. Also tells when macOS has arranged
/// its parts, which it does after the toolbars began to cover more or less of the photos
/// too.
final class ThumbnailScrollView: NSScrollView {
    var onTile: (() -> Void)?
    let keyboardFrame: KeyboardFrame = PassiveFrame()

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(keyboardFrame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func tile() {
        super.tile()
        // Between the toolbars, where the whole frame can be seen. The photos have more
        // space around them than it takes, so it only touches those that are cut off
        // there while scrolling. Asking for `safeAreaRect` instead would change the insets
        // meanwhile, and the grid would lose its place after Loupe view.
        keyboardFrame.frame = NSRect(
            x: contentInsets.left,
            y: contentInsets.top,
            width: max(0, bounds.width - contentInsets.left - contentInsets.right),
            height: max(0, bounds.height - contentInsets.top - contentInsets.bottom))
        onTile?()
    }

    /// Lies over the photos and leaves clicks to them.
    private final class PassiveFrame: KeyboardFrame {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
