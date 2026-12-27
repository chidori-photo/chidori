import AppKit
import SwiftUI

/// The height of a part of the window whose upper edge the user can drag, such as the filmstrip.
///
/// `AnyObject` says that only classes can be one: the edge changes the same object that the
/// rest of the window reads.
@MainActor
protocol PaneHeight: AnyObject {
    /// What is drawn now, in points.
    var drawn: Double { get }
    /// What has room now, or nil while the edge isn't shown.
    var limits: ClosedRange<Double>? { get }
    /// Makes it taller (1) or shorter (-1), starting from what the user sees.
    func step(_ step: Int)
    func beginDrag()
    /// - Parameter distance: How far above the place where the drag began the pointer is.
    func drag(by distance: Double)
    func endDrag()
    /// Whether a double-click on the edge does something. Otherwise the second press begins a drag
    /// like any other.
    var canReset: Bool { get }
    /// What a double-click on the edge does.
    func reset()
}

extension PaneHeight {
    var canReset: Bool { false }
    func reset() {}

    /// Whether it can get taller (1) or shorter (-1).
    func canStep(_ step: Int) -> Bool {
        guard let limits else {
            return false
        }
        return step > 0 ? drawn < limits.upperBound : drawn > limits.lowerBound
    }
}

/// The edge as a view, to lie over the hairline between two parts of the window.
///
/// AppKit, because SwiftUI's drag gesture starts only after a few points, and because a
/// SwiftUI view can't be a splitter for VoiceOver.
struct PaneEdge: NSViewRepresentable {
    let height: any PaneHeight
    /// What VoiceOver calls it.
    let label: String

    func makeNSView(context: Context) -> PaneEdgeView {
        PaneEdgeView(height: height, label: label)
    }

    func updateNSView(_ view: PaneEdgeView, context: Context) {}
}

/// The part of the window that the user can drag. It draws nothing: the hairline in it is
/// SwiftUI's.
final class PaneEdgeView: NSView {
    private let height: any PaneHeight
    /// Where in the window the mouse button was pressed.
    private var dragStart: CGFloat?
    /// While it looks for the view under it, it isn't in its own way.
    private var isScrollingOther = false

    init(height: any PaneHeight, label: String) {
        self.height = height
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel(label)
        // It is the line that lies horizontally, not the direction it moves in.
        setAccessibilityOrientation(.horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    // MARK: - Mouse

    /// The arrows show only the directions that are left, as at other edges of the Mac.
    var cursor: NSCursor {
        switch (height.canStep(1), height.canStep(-1)) {
        case (true, false): .rowResize(directions: .up)
        case (false, true): .rowResize(directions: .down)
        case (true, true): .rowResize
        case (false, false): .arrow
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor)
    }

    override func mouseDown(with event: NSEvent) {
        guard event.clickCount < 2 || !height.canReset else {
            height.reset()
            window?.invalidateCursorRects(for: self)
            return
        }
        dragStart = event.locationInWindow.y
        height.beginDrag()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragStart else {
            return
        }
        // The lower edge stays, so the upper one follows the pointer.
        height.drag(by: event.locationInWindow.y - dragStart)
        // At a limit, the pointer leaves the edge behind and would become an arrow.
        cursor.set()
    }

    override func mouseUp(with event: NSEvent) {
        endDrag()
    }

    /// Scrolls what is under it, as if it weren't there.
    override func scrollWheel(with event: NSEvent) {
        isScrollingOther = true
        // `hitTest` takes a place in the view around the one it is called on.
        let content = window?.contentView
        let point = event.locationInWindow
        let other = content?.hitTest(content?.superview?.convert(point, from: nil) ?? point)
        isScrollingOther = false
        other?.scrollWheel(with: event)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isScrollingOther ? nil : super.hitTest(point)
    }

    /// The edge can also go away during a drag, such as with F6. And if another window or
    /// a sheet takes the keyboard, that can also get the release of the mouse button.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if let newWindow {
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowLostKeyboard),
                name: NSWindow.didResignKeyNotification, object: newWindow)
        } else {
            endDrag()
        }
    }

    @objc private func windowLostKeyboard(_ notification: Notification) {
        endDrag()
    }

    private func endDrag() {
        if dragStart != nil {
            dragStart = nil
            height.endDrag()
            window?.invalidateCursorRects(for: self)
        }
    }

    // MARK: - Accessibility

    // VoiceOver asks for these when it reads the edge. Dragging tells it nothing.

    override func accessibilityValue() -> Any? { height.drawn }
    override func accessibilityValueDescription() -> String? { "\(Int(height.drawn)) points" }
    override func accessibilityMinValue() -> Any? { height.limits?.lowerBound }
    override func accessibilityMaxValue() -> Any? { height.limits?.upperBound }

    override func accessibilityPerformIncrement() -> Bool { step(1) }
    override func accessibilityPerformDecrement() -> Bool { step(-1) }

    private func step(_ step: Int) -> Bool {
        guard height.canStep(step) else {
            return false
        }
        height.step(step)
        NSAccessibility.post(element: self, notification: .valueChanged)
        return true
    }
}
