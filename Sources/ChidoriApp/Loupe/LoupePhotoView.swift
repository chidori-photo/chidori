import AppKit
import SwiftUI

/// What the large view draws: a picture, stretched to a size in points.
struct LoupePicture {
    let image: CGImage?
    let size: CGSize
    let isZoomed: Bool
    /// Whether it is drawn larger than its own size, so that 100% makes it smaller.
    var isEnlarged = false
    /// Whether a click changes anything.
    var canZoom = false
    /// What VoiceOver reads.
    let description: String
}

/// Shows one picture in the middle, or lets the user scroll and drag it if it is
/// larger than the view.
///
/// This is AppKit, because SwiftUI's `ScrollView` can't zoom at the place that was
/// clicked, and because a view with the keyboard focus gets the keys without ⌘.
struct LoupePhotoArea: NSViewRepresentable {
    let model: AppModel
    let picture: LoupePicture
    /// Called with true when the user starts to resize the window, and with false at the end.
    let onLiveResize: (Bool) -> Void

    func makeNSView(context: Context) -> LoupeFocusFrame {
        let view = LoupeFocusFrame(around: LoupeScrollView(model: model))
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: LoupeFocusFrame, context: Context) {
        view.scrollView.onLiveResize = onLiveResize
        view.scrollView.show(picture)
    }
}

/// Draws a frame around the scroll view while the large photo has the keyboard. The room
/// for it is always there, so it neither covers the photo nor moves it.
///
/// AppKit's own focus ring would be drawn around the photo, over what is beside it, and
/// at 100% it would be out of view.
final class LoupeFocusFrame: NSView {
    let scrollView: LoupeScrollView

    init(around scrollView: LoupeScrollView) {
        self.scrollView = scrollView
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(scrollView)
        scrollView.photo.onFocusChange = { [weak self] in
            self?.showFocus()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func layout() {
        super.layout()
        scrollView.frame = bounds.insetBy(dx: LoupeLayout.frameWidth, dy: LoupeLayout.frameWidth)
    }

    override var wantsUpdateLayer: Bool { true }

    /// AppKit also calls this when the appearance changes, so the color fits it. The
    /// grid outlines selected photos with the same one.
    override func updateLayer() {
        layer?.borderColor = NSColor.controlAccentColor.cgColor
    }

    private func showFocus() {
        let hasKeyboard = scrollView.photo.isFocused && window?.isKeyWindow == true
        layer?.borderWidth = hasKeyboard ? LoupeLayout.frameWidth : 0
    }

    /// While another window is in front, that one has the keyboard.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            center.removeObserver(self, name: name, object: nil)
            if let newWindow {
                center.addObserver(self, selector: #selector(keyWindowDidChange), name: name, object: newWindow)
            }
        }
    }

    @objc private func keyWindowDidChange(_ notification: Notification) {
        showFocus()
    }
}

/// Scrolls the large photo. Nothing here moves by itself, so there is no motion that
/// Reduce Motion would have to stop.
final class LoupeScrollView: NSScrollView {
    let photo: LoupePhotoView
    var onLiveResize: ((Bool) -> Void)?
    /// The place of the last click, until the photo has its new size.
    private var clicked: Place?

    /// A place in the photo, from 0 to 1 each way, and where in the view it is.
    private struct Place {
        let inPhoto: CGPoint
        let inView: CGPoint
    }

    init(model: AppModel) {
        photo = LoupePhotoView(model: model)
        super.init(frame: .zero)
        // Replaced first, because the document belongs to the clip view.
        contentView = CenteringClipView()
        documentView = photo
        drawsBackground = false
        automaticallyAdjustsContentInsets = false
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        photo.onClick = { [weak self] point in
            self?.click(at: point)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func show(_ picture: LoupePicture) {
        photo.show(picture)
        let oldSize = photo.frame.size
        if oldSize != picture.size {
            let visible = contentView.bounds
            let kept = clicked ?? place(
                of: CGPoint(x: visible.midX, y: visible.midY), inPhotoOf: oldSize
            )
            photo.setFrameSize(picture.size)
            scroll(to: CGPoint(
                x: kept.inPhoto.x * picture.size.width - kept.inView.x,
                y: kept.inPhoto.y * picture.size.height - kept.inView.y
            ))
        }
        clicked = nil
    }

    private func click(at point: CGPoint) {
        clicked = place(of: point, inPhotoOf: photo.frame.size)
        photo.model.toggleLoupeZoom()
    }

    private func place(of point: CGPoint, inPhotoOf size: CGSize) -> Place {
        let visible = contentView.bounds
        return Place(
            inPhoto: CGPoint(
                x: size.width > 0 ? min(max(point.x / size.width, 0), 1) : 0.5,
                y: size.height > 0 ? min(max(point.y / size.height, 0), 1) : 0.5
            ),
            inView: CGPoint(x: point.x - visible.minX, y: point.y - visible.minY)
        )
    }

    private func scroll(to origin: CGPoint) {
        let bounds = contentView.constrainBoundsRect(NSRect(origin: origin, size: contentView.bounds.size))
        contentView.scroll(to: bounds.origin)
        reflectScrolledClipView(contentView)
    }

    /// Beside the photo too, as anywhere in a cell of the grid.
    override func menu(for event: NSEvent) -> NSMenu? {
        photo.menu(for: event)
    }

    /// AppKit calls this when the view or its scroll bars change size.
    override func tile() {
        super.tile()
        // `documentView` is still nil while the view is being made.
        if documentView != nil {
            scroll(to: contentView.bounds.origin)
        }
    }

    override func viewWillStartLiveResize() {
        super.viewWillStartLiveResize()
        onLiveResize?(true)
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        onLiveResize?(false)
    }
}

/// Keeps a photo that is smaller than the view in its middle. A plain clip view puts
/// it into a corner.
private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var bounds = super.constrainBoundsRect(proposedBounds)
        guard let size = documentView?.frame.size else {
            return bounds
        }
        // On whole pixels, or the photo would be blurred.
        let scale = window?.backingScaleFactor ?? 1
        if size.width < bounds.width {
            bounds.origin.x = -((bounds.width - size.width) / 2 * scale).rounded() / scale
        }
        if size.height < bounds.height {
            bounds.origin.y = -((bounds.height - size.height) / 2 * scale).rounded() / scale
        }
        return bounds
    }
}

/// The large photo itself. It has the keyboard while Loupe view is open, unless the
/// user clicks something else.
final class LoupePhotoView: NSView, PhotoKeyView {
    let model: AppModel
    /// A click that didn't drag, in this view's coordinates.
    var onClick: ((CGPoint) -> Void)?
    var onFocusChange: (() -> Void)?
    /// Whether keys go to this view while its window is in front.
    private(set) var isFocused = false {
        didSet { onFocusChange?() }
    }
    private var image: CGImage?
    private var isZoomed = false
    private var isEnlarged = false
    private var canZoom = false
    private var dragStart: CGPoint?
    private var hasDragged = false

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        // The picture gets the size of the view, and isn't made anew when that changes.
        layerContentsPlacement = .scaleAxesIndependently
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Counts from the top, as photos do.
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        isFocused = super.becomeFirstResponder()
        return isFocused
    }

    override func resignFirstResponder() -> Bool {
        isFocused = !super.resignFirstResponder()
        return !isFocused
    }

    /// With this, AppKit asks `updateLayer` for a picture instead of drawing one. A
    /// photo that was only put into the layer could be drawn over at any time.
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.contents = image
    }

    /// What the layer has now, for tests.
    var drawnImage: CGImage? {
        // `contents` can be anything, so its type has to be checked.
        guard let contents = layer?.contents, CFGetTypeID(contents as CFTypeRef) == CGImage.typeID else {
            return nil
        }
        return (contents as! CGImage)
    }

    func show(_ picture: LoupePicture) {
        if image !== picture.image {
            image = picture.image
            needsDisplay = true
        }
        setAccessibilityLabel(picture.description)
        if isZoomed != picture.isZoomed || isEnlarged != picture.isEnlarged || canZoom != picture.canZoom {
            canZoom = picture.canZoom
            isZoomed = picture.isZoomed
            isEnlarged = picture.isEnlarged
            window?.invalidateCursorRects(for: self)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }

    override func resetCursorRects() {
        addCursorRect(visibleRect, cursor: cursor)
    }

    /// Says what a click or a drag does.
    var cursor: NSCursor {
        guard canZoom else {
            return .arrow
        }
        return isZoomed ? .openHand : isEnlarged ? .zoomOut : .zoomIn
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        dragStart = event.locationInWindow
        hasDragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart, let clip = superview as? NSClipView else {
            return
        }
        let now = event.locationInWindow
        // A hand that shakes a little still clicks.
        guard hasDragged || hypot(now.x - start.x, now.y - start.y) > 3 else {
            return
        }
        hasDragged = true
        dragStart = now
        // The window counts from the bottom and the photo from the top.
        let origin = CGPoint(
            x: clip.bounds.minX - (now.x - start.x), y: clip.bounds.minY + (now.y - start.y)
        )
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
        enclosingScrollView?.reflectScrolledClipView(clip)
    }

    override func mouseUp(with event: NSEvent) {
        // After a double-click in the grid, the button is released over this view.
        if dragStart != nil, !hasDragged {
            onClick?(convert(event.locationInWindow, from: nil))
        }
        dragStart = nil
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard model.selectedItemID != nil else {
            return nil
        }
        return NSHostingMenu(rootView: MediaItemMenuItems(model: model, item: model.selectedItem))
    }

    // MARK: - Keys

    override func keyDown(with event: NSEvent) {
        if !model.performPhotoKey(event) {
            super.keyDown(with: event)
        }
    }

    /// Select All in the Edit menu.
    override func selectAll(_ sender: Any?) {
        model.selectAllItems(activating: nil)
    }

    // MARK: - Accessibility

    override func accessibilityPerformPress() -> Bool {
        guard model.canZoomLoupe else {
            return false
        }
        model.toggleLoupeZoom()
        return true
    }
}
