import AppKit
import SwiftUI

/// What the large view draws: a picture, stretched to a size in points.
struct LoupePicture {
    /// The photo it belongs to. Only the zoom of one and the same photo is animated.
    let itemID: Int64?
    let image: CGImage?
    let size: CGSize
    /// How it is shown. `size` follows from that.
    let level: ZoomLevel
    /// What the user chose, which this photo may not have in this room. Only another choice
    /// is animated, and not a window whose size changes what the photo has.
    let chosenLevel: ZoomLevel
    /// Whether `image` is the photo with all its pixels, and not a smaller picture of it.
    var hasEveryPixel = false
    /// Whether a click makes the photo smaller although it is shown whole, because it is
    /// enlarged.
    var clickShrinks = false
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

    /// As in `ThumbnailGridView`: once it is gone, nothing may find it in the window.
    static func dismantleNSView(_ view: LoupeFocusFrame, coordinator: ()) {
        view.removeFromSuperview()
    }
}

/// The scroll view with a frame around it while the large photo has the keyboard. The room
/// for the frame is always there, so it neither covers the photo nor moves it.
final class LoupeFocusFrame: KeyboardFrame {
    let scrollView: LoupeScrollView

    init(around scrollView: LoupeScrollView) {
        self.scrollView = scrollView
        super.init(frame: .zero)
        addSubview(scrollView)
        scrollView.photo.onFocusChange = { [weak self, weak photo = scrollView.photo] in
            self?.hasKeyboard = photo?.isFocused == true
        }
    }

    override func layout() {
        super.layout()
        scrollView.frame = bounds.insetBy(dx: Self.width, dy: Self.width)
    }
}

/// Scrolls and zooms the large photo.
///
/// Only the zoom moves by itself, and never with Reduce Motion. It is an animation of the
/// photo's layer alone: the view has its new size and place from the start, and Core
/// Animation draws the layer somewhere between the old and the new place for a moment. So
/// keys, clicks, the pointer and VoiceOver always deal with the end state, nothing waits,
/// and ending the zoom early means no more than removing the animation.
final class LoupeScrollView: NSScrollView {
    let photo: LoupePhotoView
    private let clip = CenteringClipView()
    var onLiveResize: ((Bool) -> Void)?
    /// The place of the last click, until the photo has its new size.
    private var clicked: Place?
    /// Where the photo was in the view when the running zoom began. Nil without one.
    private var zoomStart: CGRect?
    /// Sees the next key, click or scroll during a zoom, before anything else in the app
    /// does. Only there while the photo moves. Tests read it.
    private(set) var inputMonitor: Any?

    /// A place in the photo, from 0 to 1 each way, and where in the view it is.
    private struct Place {
        let inPhoto: CGPoint
        let inView: CGPoint
    }

    init(model: AppModel) {
        photo = LoupePhotoView(model: model)
        super.init(frame: .zero)
        // Replaced first, because the document belongs to the clip view.
        contentView = clip
        documentView = photo
        drawsBackground = false
        automaticallyAdjustsContentInsets = false
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        photo.onClick = { [weak self] point in
            self?.click(at: point)
        }
        // Observers added this way need no removal; they end with the view.
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(displayOptionsChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil
        )
        // The input monitor doesn't see the rest of a scroll gesture that began before.
        NotificationCenter.default.addObserver(
            self, selector: #selector(endZoom),
            name: NSScrollView.didLiveScrollNotification, object: self
        )
        // The view stays in a closed window, and a menu can close it without an event that
        // the input monitor sees.
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowWillClose),
            name: NSWindow.willCloseNotification, object: nil
        )
    }

    /// AppKit would keep the monitor for as long as the app runs. `isolated` lets this run
    /// on the main actor, where the monitor belongs.
    isolated deinit {
        inputMonitor.map(NSEvent.removeMonitor)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func show(_ picture: LoupePicture) {
        let isSamePhoto = picture.itemID == photo.itemID
        // Not if the photo is shown whole because it couldn't be loaded.
        let isZooming = isSamePhoto && picture.canZoom && photo.canZoom
            && picture.level != photo.level && picture.chosenLevel != photo.chosenLevel
        if !isSamePhoto || picture.level != photo.level {
            endZoom()
        }
        let start = frameInView
        photo.show(picture)
        let oldSize = photo.frame.size
        if oldSize != picture.size {
            let visible = contentView.bounds
            let kept = clicked ?? place(
                of: CGPoint(x: visible.midX, y: visible.midY), inPhotoOf: oldSize
            )
            photo.setFrameSize(picture.size)
            clip.go(to: CGPoint(
                x: kept.inPhoto.x * picture.size.width - kept.inView.x,
                y: kept.inPhoto.y * picture.size.height - kept.inView.y
            ))
            reflectScrolledClipView(clip)
            if isZooming {
                animateZoom(from: start)
            } else {
                changeEndOfZoom()
            }
        }
        clicked = nil
    }

    // MARK: - Animating the zoom

    private static let zoomKey = "zoom"

    /// The photo's place in the view, however far that is scrolled.
    private var frameInView: CGRect {
        photo.frame.offsetBy(dx: -contentView.bounds.minX, dy: -contentView.bounds.minY)
    }

    /// Lets the layer go from where the photo was to where the view is now.
    ///
    /// Size and place are in one matrix, so they can't get out of step. In between, each
    /// point of the photo is on a straight line between its two places. One whose places
    /// are the same, as the clicked one, doesn't move at all.
    private func animateZoom(from start: CGRect) {
        guard !Motion.isReduced(), !start.isEmpty, !frameInView.isEmpty else {
            return
        }
        let animation = CABasicAnimation(keyPath: "transform")
        animation.toValue = CATransform3DIdentity
        animation.duration = Motion.zoom
        animation.timingFunction = Motion.timingFunction
        zoomStart = start
        add(animation, from: start)
        inputMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .scrollWheel]
        ) { [weak self] event in
            // A finger that only rests on the trackpad sends events that scroll by nothing.
            if event.type != .scrollWheel || event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 {
                self?.endZoom()
            }
            // Handed on, so nothing is lost.
            return event
        }
    }

    /// Lets a running zoom go on to where the view is now, if that changed meanwhile: the
    /// whole photo arrived, whose size in whole pixels differs a little from the one worked
    /// out before, a rescan found another size, or macOS changed the scroll bars.
    ///
    /// The old animation says where the photo is compared to its end, so with another end
    /// it would draw the photo beside its way.
    private func changeEndOfZoom() {
        // An animation can't be changed once a layer has it. The copy also has the time at
        // which the first one began, so it goes on and doesn't begin again.
        guard let zoomStart,
              let animation = photo.layer?.animation(forKey: Self.zoomKey)?.copy() as? CABasicAnimation else {
            return
        }
        guard !frameInView.isEmpty else {
            endZoom()
            return
        }
        add(animation, from: zoomStart)
    }

    /// Gives the animation to the photo's layer, in place of the one before.
    private func add(_ animation: CABasicAnimation, from start: CGRect) {
        let end = frameInView
        // AppKit's layers are scaled around their origin.
        animation.fromValue = CATransform3DScale(
            CATransform3DMakeTranslation(start.minX - end.minX, start.minY - end.minY, 0),
            start.width / end.width, start.height / end.height, 1
        )
        // The block is called once the animations added before `commit` are gone: at their
        // end, or because the photo left the window when Loupe view closed.
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            // Not if another one took its place.
            if let self, photo.layer?.animation(forKey: Self.zoomKey) == nil {
                endZoom()
            }
        }
        photo.layer?.add(animation, forKey: Self.zoomKey)
        CATransaction.commit()
    }

    /// Shows the end state at once.
    @objc private func endZoom() {
        inputMonitor.map(NSEvent.removeMonitor)
        inputMonitor = nil
        zoomStart = nil
        photo.layer?.removeAnimation(forKey: Self.zoomKey)
    }

    @objc private func displayOptionsChanged() {
        if Motion.isReduced() {
            endZoom()
        }
    }

    @objc private func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === window {
            endZoom()
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size {
            endZoom()
        }
        super.setFrameSize(newSize)
    }

    // MARK: - Places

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

    /// Beside the photo too, as anywhere in a cell of the grid.
    override func menu(for event: NSEvent) -> NSMenu? {
        photo.menu(for: event)
    }

    /// AppKit calls this when the view or its scroll bars change size.
    override func tile() {
        super.tile()
        // `documentView` is still nil while the view is being made.
        if documentView != nil {
            clip.go(to: clip.exactOrigin)
            reflectScrolledClipView(clip)
            changeEndOfZoom()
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
/// it into a corner. Also keeps the photo on whole pixels of the display, wherever it is
/// scrolled or dragged: between two, it would be blurred, and at 50% it would flicker while it
/// moves, because four of its pixels are then no longer exactly one of the display.
///
/// AppKit scrolls by adding a step to the place that is shown. A slow wheel makes steps of less
/// than a pixel, which would all be lost, so this remembers what rounding took from the last one.
private final class CenteringClipView: NSClipView {
    /// How far the exact place is from the shown one, in points. Always less than a pixel.
    private var rest = CGPoint.zero
    /// The place that was worked out last, and the rest that it will have. AppKit also asks for
    /// places to which it then doesn't scroll.
    private var next: (origin: CGPoint, rest: CGPoint)?

    /// Where the view would be if the display had no pixels.
    var exactOrigin: CGPoint {
        CGPoint(x: bounds.minX + rest.x, y: bounds.minY + rest.y)
    }

    /// Goes to a place as near as pixels and edges allow, wherever the view was before.
    func go(to origin: CGPoint) {
        rest = .zero
        scroll(to: constrainBoundsRect(NSRect(origin: origin, size: bounds.size)).origin)
    }

    override func scroll(to newOrigin: NSPoint) {
        if let next, next.origin == newOrigin {
            rest = next.rest
        } else if newOrigin != bounds.origin {
            rest = .zero
        }
        next = nil
        super.scroll(to: newOrigin)
    }

    /// AppKit asks this before it scrolls, and doesn't scroll if the answer is where the view
    /// is already.
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var exact = super.constrainBoundsRect(proposedBounds.offsetBy(dx: rest.x, dy: rest.y))
        guard let size = documentView?.frame.size else {
            return exact
        }
        let scale = window?.backingScaleFactor ?? 1
        /// The nearest pixel, but none beyond the photo's end, which can be in the middle of one.
        func shown(_ place: CGFloat, end: CGFloat) -> CGFloat {
            // A thousandth, because a whole number can come out a little smaller.
            min((place * scale).rounded(), (end * scale + 0.001).rounded(.down)) / scale
        }
        var bounds = exact
        if size.width < bounds.width {
            exact.origin.x = -(bounds.width - size.width) / 2
            bounds.origin.x = (exact.minX * scale).rounded() / scale
        } else {
            bounds.origin.x = shown(exact.minX, end: size.width - bounds.width)
        }
        if size.height < bounds.height {
            exact.origin.y = -(bounds.height - size.height) / 2
            bounds.origin.y = (exact.minY * scale).rounded() / scale
        } else {
            bounds.origin.y = shown(exact.minY, end: size.height - bounds.height)
        }
        let left = CGPoint(x: exact.minX - bounds.minX, y: exact.minY - bounds.minY)
        if bounds.origin == self.bounds.origin {
            rest = left
            next = nil
        } else {
            next = (bounds.origin, left)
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
    private(set) var itemID: Int64?
    private(set) var level = ZoomLevel.fit
    private(set) var chosenLevel = ZoomLevel.fit
    private(set) var canZoom = false
    private var image: CGImage?
    private var clickShrinks = false
    /// Whether the pixels of the photo are drawn as squares with sharp edges.
    private var isCrisp = false
    /// What the user holds while the mouse button is pressed. The photo follows from the whole
    /// way since then: with each event's own way, pixels and edges would shorten every step.
    private struct Grip {
        /// Where the pointer was in the window, and which place the clip view showed.
        let pointer: CGPoint
        let origin: CGPoint
        /// Where the last event left them.
        var lastPointer: CGPoint
        var shownOrigin: CGPoint
        var hasDragged = false

        @MainActor
        init(pointer: CGPoint, clip: CenteringClipView) {
            self.pointer = pointer
            origin = clip.exactOrigin
            lastPointer = pointer
            shownOrigin = clip.bounds.origin
        }
    }
    private var grip: Grip?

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
        // Core Animation's `linear` blends neighboring pixels.
        layer?.magnificationFilter = isCrisp ? .nearest : .linear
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
        itemID = picture.itemID
        // Only above 100%, because there the user looks at pixels. Those of a thumbnail or of the
        // photo that fits into the view aren't the photo's.
        let isCrisp = picture.hasEveryPixel && (picture.level.factor ?? 0) > 1
        if image !== picture.image || isCrisp != self.isCrisp {
            image = picture.image
            self.isCrisp = isCrisp
            needsDisplay = true
        }
        setAccessibilityLabel(picture.description)
        setAccessibilityValue(picture.canZoom ? LoupeText.zoom(picture.level) : nil)
        chosenLevel = picture.chosenLevel
        if level != picture.level || clickShrinks != picture.clickShrinks || canZoom != picture.canZoom {
            canZoom = picture.canZoom
            level = picture.level
            clickShrinks = picture.clickShrinks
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
        return level != .fit ? .openHand : clickShrinks ? .zoomOut : .zoomIn
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        grip = (superview as? CenteringClipView).map { Grip(pointer: event.locationInWindow, clip: $0) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard var grip, let clip = superview as? CenteringClipView else {
            return
        }
        let now = event.locationInWindow
        // A hand that shakes a little still clicks.
        guard grip.hasDragged || hypot(now.x - grip.pointer.x, now.y - grip.pointer.y) > 3 else {
            return
        }
        if clip.bounds.origin != grip.shownOrigin {
            // A key or the wheel moved the photo meanwhile, so it goes on from there.
            grip = Grip(pointer: grip.lastPointer, clip: clip)
        }
        // The window counts from the bottom and the photo from the top.
        clip.go(to: CGPoint(
            x: grip.origin.x - (now.x - grip.pointer.x), y: grip.origin.y + (now.y - grip.pointer.y)
        ))
        enclosingScrollView?.reflectScrolledClipView(clip)
        grip.hasDragged = true
        grip.lastPointer = now
        grip.shownOrigin = clip.bounds.origin
        self.grip = grip
    }

    override func mouseUp(with event: NSEvent) {
        // After a double-click in the grid, the button is released over this view.
        if let grip, !grip.hasDragged {
            onClick?(convert(event.locationInWindow, from: nil))
        }
        grip = nil
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        model.selectedItemID.map { model.makePhotoMenu(for: $0, model.selectedItem) }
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

    override func accessibilityPerformShowMenu() -> Bool {
        openForVoiceOver(model.selectedItemID.map { model.makePhotoMenu(for: $0, model.selectedItem) })
    }

    override func accessibilityPerformPress() -> Bool {
        guard model.canZoomLoupe else {
            return false
        }
        model.toggleLoupeZoom()
        return true
    }
}
