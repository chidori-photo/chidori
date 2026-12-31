import AppKit
import SwiftUI

extension View {
    /// Belongs on what is in the sidebar.
    func sidebarWidth(_ widths: SideWidths) -> some View {
        modifier(SideColumnWidth(widths: widths, side: .sidebar))
    }

    /// Belongs on what is in the right panel.
    func rightPanelWidth(_ widths: SideWidths) -> some View {
        modifier(SideColumnWidth(widths: widths, side: .rightPanel))
    }
}

/// Tells macOS how far the user can drag the edge of a side. A modifier of its own, so that SwiftUI updates
/// nothing else while the window is resized.
private struct SideColumnWidth: ViewModifier {
    let widths: SideWidths
    let side: WindowSide

    func body(content: Content) -> some View {
        // With the line that macOS draws at the edge of the panel.
        let (smallest, normal, largest) = (
            side.smallest + side.line, side.normal + side.line, widths.largest(side) + side.line)
        switch side {
        case .sidebar: content.navigationSplitViewColumnWidth(min: smallest, ideal: normal, max: largest)
        case .rightPanel: content.inspectorColumnWidth(min: smallest, ideal: normal, max: largest)
        }
    }
}

/// Gives the sidebar and the right panel the widths of `SideWidths`, and notes there what the user drags.
/// It belongs behind the photos.
///
/// SwiftUI only sets the width that a side has at first, and doesn't say how wide the user made it. And it
/// makes no side narrower when the window gets too small, but lets both end outside of it.
struct SideEdges: NSViewRepresentable {
    let widths: SideWidths

    func makeNSView(context: Context) -> SideEdgesView { SideEdgesView(widths: widths) }

    func updateNSView(_ view: SideEdgesView, context: Context) {
        // SwiftUI calls this again when something changes that it reads, as with a choice in the menu.
        _ = (widths.chosen, widths.changedLast)
        view.apply()
    }
}

/// An empty view, which only knows its window and the split views around it.
final class SideEdgesView: NSView {
    fileprivate struct Side {
        let side: WindowSide
        let controller: NSSplitViewController
        let item: NSSplitViewItem

        @MainActor var width: Double { Double(item.viewController.view.frame.width) - side.line }

        @MainActor func setWidth(_ width: Double) {
            let place = side == .sidebar ? width : controller.splitView.frame.width - width - side.line
            // This is as if the user dragged the edge, and macOS can take a long way for hiding the side.
            let canCollapse = item.canCollapse
            item.canCollapse = false
            controller.splitView.setPosition(place, ofDividerAt: 0)
            item.canCollapse = canCollapse
        }
    }

    private let widths: SideWidths
    private var sides: [Side] = []
    private let doubleClicks = EdgeDoubleClicks()
    /// End by themselves when they are released.
    private var observations: [NSKeyValueObservation] = []
    /// Whether the change of a width is one of its own.
    private var isApplying = false
    /// Whether a side can get wider only once its split view has the size of a larger window.
    private var isWaitingForRoom = false
    /// Whether the sidebar slides into the window. macOS gives up a slide if somebody moves the edge.
    private var isSlidingIn = false
    /// The width of a side before the user began to drag its edge.
    private var beforeDrag: (side: WindowSide, width: Double)?

    init(widths: SideWidths) {
        self.widths = widths
        super.init(frame: .zero)
        doubleClicks.widths = widths
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        doubleClicks.removeFromSuperview()
        // Nothing without a window, or this and the controllers would keep each other in memory.
        // The panel's split view is around the one of the sidebar.
        let controllers = window == nil ? [] : sequence(first: self as NSView, next: \.superview)
            .compactMap { ($0 as? NSSplitView)?.delegate as? NSSplitViewController }
        sides = controllers.flatMap { controller in
            controller.splitViewItems.compactMap { item in
                switch item.behavior {
                case .sidebar: Side(side: .sidebar, controller: controller, item: item)
                case .inspector: Side(side: .rightPanel, controller: controller, item: item)
                default: nil
                }
            }
        }
        observations = sides.enumerated().map { index, side in
            side.item.observe(\.isCollapsed) { [weak self] _, _ in
                // AppKit changes its views on the main thread only.
                MainActor.assumeIsolated { self?.sideCameOrWent(at: index) }
            }
        }
        doubleClicks.sides = sides
        guard let content = window?.contentView, let outermost = controllers.last?.splitView else { return }
        for side in sides {
            NotificationCenter.default.addObserver(
                self, selector: #selector(sideDidResize), name: NSSplitView.didResizeSubviewsNotification,
                object: side.controller.splitView)
        }
        content.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowDidResize), name: NSView.frameDidChangeNotification, object: content)
        doubleClicks.lie(over: outermost)
        windowDidResize()
    }

    /// Comes before the split views get their new size, so nothing ever ends outside of a smaller window.
    @objc private func windowDidResize() {
        guard let width = window?.contentView?.frame.width else { return }
        widths.window = Double(width)
        apply()
    }

    @objc private func sideDidResize(_ notification: Notification) {
        guard !isApplying else { return }
        // macOS adds this key if somebody moved the edge, and not when the window or a slide did.
        if notification.userInfo?["NSSplitViewUserResizeKey"] != nil,
           let changed = sides.first(where: { $0.controller.splitView === notification.object as? NSSplitView }),
           !changed.item.isCollapsed, abs(changed.width - drawn(changed.side)) >= 1 {
            if beforeDrag == nil, changed.controller.splitView.inLiveResize, let width = widths.chosen[changed.side] {
                beforeDrag = (changed.side, width)
            }
            widths.choose(changed.width, for: changed.side)
            // The other side may have to give way, or can come back.
            apply()
        } else if isWaitingForRoom {
            apply()
        }
    }

    /// The panel does so at once. The sidebar begins to slide.
    private func sideCameOrWent(at index: Int) {
        guard sides.indices.contains(index) else { return }
        sideCameOrWent(sides[index])
    }

    private func sideCameOrWent(_ side: Side) {
        // Dragged to the edge of the window, it went through its smallest width, which nobody chose.
        if side.item.isCollapsed, let beforeDrag, beforeDrag.side == side.side {
            widths.choose(beforeDrag.width, for: side.side)
        }
        if side.side == .sidebar {
            isSlidingIn = !side.item.isCollapsed
            // Its room is free only once it is gone.
            guard isSlidingIn else { return }
        }
        apply()
    }

    /// A slide of the sidebar has ended, or the user let go of an edge.
    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        // Later, because the split view is still ending it.
        Task { [weak self] in
            self?.isSlidingIn = false
            self?.beforeDrag = nil
            self?.apply()
        }
    }

    private func drawn(_ side: WindowSide) -> Double {
        widths.drawn(side, isAlone: sides.first { $0.side == side.other }.map(isGone) ?? true)
    }

    /// Whether a side is hidden and has stopped sliding. Until then, its room isn't free.
    private func isGone(_ side: Side) -> Bool {
        side.item.isCollapsed && (!side.controller.splitView.inLiveResize || window?.inLiveResize == true)
    }

    fileprivate func apply() {
        guard !isApplying else { return }
        isApplying = true
        defer { isApplying = false }
        isWaitingForRoom = false
        var changes: [(side: Side, width: Double)] = []
        for side in sides {
            let width = drawn(side.side)
            let isHeld = side.item.isCollapsed || (side.side == .sidebar && isSlidingIn)
            // A side comes back as wide as it was, so it has to fit into a window that got smaller meanwhile.
            // Otherwise, SwiftUI sets the same, but only with its next update.
            let largest = (isHeld ? width : widths.largest(side.side)) + side.side.line
            if side.item.maximumThickness != largest { side.item.maximumThickness = largest }
            // While the user drags, the edge can be between two points.
            if !isHeld, abs(side.width - width) >= 1 { changes.append((side, width)) }
        }
        // First the one that gets narrower, so that there is room for the other.
        for (side, width) in changes.sorted(by: { $0.width - $0.side.width < $1.width - $1.side.width }) {
            if width > side.width, side.controller.splitView.frame.width < CGFloat(widths.window) {
                isWaitingForRoom = true
            } else {
                side.setWidth(width)
            }
        }
    }
}

/// Lies over the whole window and takes nothing but the second click of a double-click on the edge of a side:
/// macOS has nothing to say that there was one, and begins to drag instead.
private final class EdgeDoubleClicks: NSView {
    weak var widths: SideWidths?
    var sides: [SideEdgesView.Side] = []
    private weak var splitView: NSSplitView?

    func lie(over splitView: NSSplitView) {
        self.splitView = splitView
        frame = splitView.frame
        autoresizingMask = [.width, .height]
        splitView.superview?.addSubview(self)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        edge(at: point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        if let point = superview?.convert(event.locationInWindow, from: nil), let side = edge(at: point) {
            widths?.reset(side)
        }
    }

    /// The side whose edge is there, if the event that the app handles now is a double-click.
    private func edge(at point: NSPoint) -> WindowSide? {
        guard let event = NSApplication.shared.currentEvent, event.type == .leftMouseDown, event.clickCount == 2 else {
            return nil
        }
        // A split view takes only the clicks on its edge itself, and leaves others to what is in it.
        let hit = splitView?.hitTest(point)
        return sides.first { $0.controller.splitView === hit }?.side
    }
}
