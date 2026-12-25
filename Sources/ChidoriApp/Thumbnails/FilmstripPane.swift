import AppKit
import SwiftUI

/// The filmstrip with its upper edge, which the user drags to make it taller or shorter.
///
/// A view of its own, so that SwiftUI updates nothing else at each step of a drag.
struct FilmstripPane: View {
    let model: AppModel
    let contents: OpenFolderContents
    /// The largest thumbnails that have room.
    let largestSide: Double
    let scrollerStyle: NSScroller.Style

    /// With the line above it.
    static func height(side: Double, scrollerStyle: NSScroller.Style) -> Double {
        ThumbnailGridMetrics.filmstripHeight(side: side, scrollerStyle: scrollerStyle) + 1
    }

    var body: some View {
        let side = model.filmstripSize.drawn(upTo: largestSide)
        VStack(spacing: 0) {
            Divider()
            ThumbnailGridView(
                model: model,
                folderID: contents.folder.id,
                snapshot: contents.snapshot,
                snapshotRevision: model.folderSnapshotRevision,
                loadedItems: contents.loadedItems,
                unavailableItemIDs: model.unavailableItemIDs,
                accessibilityLabel: "Filmstrip",
                selection: model.selection,
                layout: .filmstrip,
                thumbnailSize: side,
                scrollRestore: model.filmstripScrollRestore
            )
            .frame(height: ThumbnailGridMetrics.filmstripHeight(side: side, scrollerStyle: scrollerStyle))
        }
        .overlay(alignment: .top) {
            FilmstripEdge(size: model.filmstripSize)
                .frame(height: FilmstripEdgeView.above + 1 + FilmstripEdgeView.below)
                .offset(y: -FilmstripEdgeView.above)
        }
        .onChange(of: largestSide, initial: true) {
            model.filmstripSize.largest = largestSide
        }
        .onDisappear {
            model.filmstripSize.largest = nil
        }
    }
}

/// AppKit, because SwiftUI's drag gesture starts only after a few points, and because a
/// SwiftUI view can't be a splitter for VoiceOver.
private struct FilmstripEdge: NSViewRepresentable {
    let size: FilmstripSize

    func makeNSView(context: Context) -> FilmstripEdgeView {
        FilmstripEdgeView(size: size)
    }

    func updateNSView(_ view: FilmstripEdgeView, context: Context) {}
}

/// The part of the window that the user can drag. It draws nothing: the hairline in it is
/// SwiftUI's.
final class FilmstripEdgeView: NSView {
    /// How far it reaches above and below the hairline. Both are empty space, between the
    /// glass of the grid's toolbar and the photos of the strip.
    static let above: CGFloat = 3
    static let below = CGFloat(ThumbnailGridMetrics.filmstripInset)

    private let size: FilmstripSize
    /// Where in the window the mouse button was pressed.
    private var dragStart: CGFloat?
    /// While it looks for the view under it, it isn't in its own way.
    private var isScrollingOther = false

    init(size: FilmstripSize) {
        self.size = size
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel("Filmstrip size")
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
        switch (size.canStep(1), size.canStep(-1)) {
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
        dragStart = event.locationInWindow.y
        size.beginDrag()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragStart else {
            return
        }
        // The strip's lower edge stays, so its upper one follows the pointer.
        size.drag(by: event.locationInWindow.y - dragStart)
        // At a limit, the pointer leaves the edge behind and would become an arrow.
        cursor.set()
    }

    override func mouseUp(with event: NSEvent) {
        endDrag()
    }

    /// Scrolls the photos under it, as if it weren't there.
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

    /// The strip can also go away during a drag, such as with F6. And if another window or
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
            size.endDrag()
            window?.invalidateCursorRects(for: self)
        }
    }

    // MARK: - Accessibility

    // VoiceOver asks for these when it reads the edge. Dragging tells it nothing.

    override func accessibilityValue() -> Any? { size.drawn }
    override func accessibilityValueDescription() -> String? { "\(Int(size.drawn)) points" }
    override func accessibilityMinValue() -> Any? { ThumbnailGridMetrics.minimumFilmstripSide }
    override func accessibilityMaxValue() -> Any? { size.largest }

    override func accessibilityPerformIncrement() -> Bool { step(1) }
    override func accessibilityPerformDecrement() -> Bool { step(-1) }

    private func step(_ step: Int) -> Bool {
        guard size.canStep(step) else {
            return false
        }
        size.step(step)
        NSAccessibility.post(element: self, notification: .valueChanged)
        return true
    }
}

#if DEBUG
#Preview("Filmstrip with its edge") {
    let model = PreviewFixtures.makeModel()
    return Group {
        if let contents = model.openContents {
            FilmstripPane(
                model: model, contents: contents,
                largestSide: ThumbnailGridMetrics.maximumFilmstripSide, scrollerStyle: .overlay)
        }
    }
    .padding(.top, 200)
    .frame(width: 760)
}
#endif
