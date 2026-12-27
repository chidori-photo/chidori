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
    /// Where the key for context menus opens one: at the active photo. Zero at all other times.
    private var menuAnchor = NSRect.zero
    /// The photo whose badge the mouse button went down on.
    private var pressedBadge: Int64?
    /// A click on a badge, which can become a double-click.
    let badgeClick = WaitingClick()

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

    // AppKit calls these for every way to open a context menu and to close it.

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        coordinator?.menuWillOpen(menu)
    }

    override func didCloseMenu(_ menu: NSMenu, with event: NSEvent?) {
        super.didCloseMenu(menu, with: event)
        coordinator?.menuDidClose(menu)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let isPlainClick = event.clickCount == 1 && event.modifierFlags.isDisjoint(with: [.shift, .command, .control])
        pressedBadge = isPlainClick ? badge(at: event) : nil
        let indexPath = indexPath(at: event)
        coordinator?.click(indexPath, modifiers: event.modifierFlags)
        if event.clickCount == 2, indexPath != nil,
           event.modifierFlags.isDisjoint(with: [.shift, .command]) {
            coordinator?.openLoupe()
        }
    }

    /// Shows the keywords after a click on a badge, once it is clear that no second one comes. The
    /// panel makes the grid narrower, and the second click would be on another photo.
    override func mouseUp(with event: NSEvent) {
        guard let itemID = pressedBadge else {
            super.mouseUp(with: event)
            return
        }
        pressedBadge = nil
        // As with a button, going away from it with the mouse means nothing.
        guard badge(at: event) == itemID else {
            return
        }
        let place = coordinator?.placeOfClick
        badgeClick.wait { [weak self] in
            // A window that was closed, or has a sheet, isn't the one with the keyboard.
            self?.window?.isKeyWindow == true && self?.coordinator?.placeOfClick == place
        } then: { [weak self] in
            self?.coordinator?.showKeywords()
        }
    }

    /// The photo whose badge for keywords is there, or nil if none is.
    private func badge(at event: NSEvent) -> Int64? {
        let cell = indexPath(at: event).flatMap(item(at:)) as? ThumbnailCollectionItem
        return cell?.isOnKeywordBadge(event.locationInWindow) == true ? cell?.representedItemID : nil
    }

    private func indexPath(at event: NSEvent) -> IndexPath? {
        indexPathForItem(at: convert(event.locationInWindow, from: nil))
    }

    // MARK: - Keys

    /// The key for context menus. AppKit opens the menu where `selectionAnchorRect` is.
    override func showContextMenuForSelection(_ sender: Any?) {
        // Without an active photo, no photo is at this place, so no menu opens.
        menuAnchor = coordinator?.showActiveCell() ?? .zero
        super.showContextMenuForSelection(sender)
        menuAnchor = .zero
    }

    /// AppKit asks every view for it by this name, but only `NSViewContentSelectionInfo` declares
    /// it. The answer of `NSCollectionView` is about its own selection, which stays empty.
    @objc var selectionAnchorRect: NSRect { menuAnchor }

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

    // Page Up and Page Down. The scroll view doesn't react to them by itself.
    override func scrollPageUp(_ sender: Any?) { coordinator?.scrollByPage(down: false) }
    override func scrollPageDown(_ sender: Any?) { coordinator?.scrollByPage(down: true) }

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
    /// How far the grid may be scrolled if this view has the given height. Nil in the
    /// filmstrip, which nothing covers.
    var limits: ((_ height: CGFloat) -> ScrollLimits?)?

    /// The limits while the photos are where a bar has left a space, or beyond it. Everywhere
    /// else, macOS comes to the same result by itself.
    private func limitsInSpace(height: CGFloat) -> ScrollLimits? {
        limits?(height).flatMap { $0.range(from: bounds.minY) == $0.normal ? nil : $0 }
    }

    /// - Parameter proposedBounds: Also with another size, which the view is about to have.
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var allowed = super.constrainBoundsRect(proposedBounds)
        if let limits = limitsInSpace(height: proposedBounds.height) {
            allowed.origin.y = limits.nearest(to: proposedBounds.minY, from: bounds.minY)
        }
        return allowed
    }

    /// Where the content is. With a trackpad, macOS lets the photos bounce back to its edges
    /// and doesn't ask `constrainBoundsRect` about them, so the space belongs to it.
    override var documentRect: NSRect {
        var content = super.documentRect
        if let limits = limitsInSpace(height: bounds.height) {
            let range = limits.range(from: bounds.minY)
            let end = max(content.maxY, range.upperBound + bounds.height - contentInsets.bottom)
            content.origin.y = min(content.minY, range.lowerBound + contentInsets.top)
            content.size.height = end - content.minY
        }
        return content
    }
}

/// Shows whether the photos in it have the keyboard. Also tells when macOS has arranged
/// its parts, which it does after the toolbars began to cover more or less of the photos
/// too.
final class ThumbnailScrollView: NSScrollView {
    var onTile: (() -> Void)?
    /// Called when macOS has set `contentInsets` and is done with everything that follows.
    var onInsetsChange: (() -> Void)?
    let keyboardFrame: KeyboardFrame = PassiveFrame()

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(keyboardFrame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var contentInsets: NSEdgeInsets {
        didSet { onInsetsChange?() }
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
