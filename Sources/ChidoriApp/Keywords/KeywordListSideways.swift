import SwiftUI

/// How far the names in the Keyword List are scrolled sideways, and how far its rows are indented. The
/// rule is the one of the folder tree.
///
/// Apart from `KeywordListState`, so that a step sideways makes SwiftUI draw only the names in view again.
@MainActor
@Observable
final class KeywordListSideways {
    /// What a row has before its name, in points.
    enum Metrics {
        static let triangle: CGFloat = 14
        static let box: CGFloat = 20
        static let gap: CGFloat = 2
        static let gapBeforeCount: CGFloat = 6
        /// How far the highlight of a row reaches beyond it on each side.
        static let besideRow: CGFloat = 6
        /// From the indentation to the box.
        static let beforeBox = triangle + gap
        /// Everything but the indentation, the name and the number. And 2 points more, because the widths
        /// of names are only added up.
        static let besideName = beforeBox + box + gap + gapBeforeCount + 2
        /// What the panel leaves free beside its rows.
        static let besideRows: CGFloat = 32
    }

    /// Where the parts of a row are, from its left edge.
    struct Place: Equatable {
        /// Of the triangle. Out of view if it is less than 0.
        var start: CGFloat
        /// How much of the name is scrolled out of view, below the box.
        var covered: CGFloat
        /// Otherwise it would stick out of the highlight.
        var hidesTriangle: Bool
    }

    /// What each level is indented by.
    private(set) var step = OutlineIndentation.steps[0]
    /// No row is indented further than this, so that box, three letters and number are always in view.
    private(set) var farthest = CGFloat.infinity
    /// How far the names are scrolled to the left.
    private(set) var scrolled: CGFloat = 0

    /// How far they can be scrolled.
    @ObservationIgnored private(set) var room: CGFloat = 0
    @ObservationIgnored private var rowWidth = RightPanel.width - Metrics.besideRows
    @ObservationIgnored private var longestNames = OutlineLongestNames()
    @ObservationIgnored private weak var scrollView: SidewaysScrollView?

    func place(ofDepth depth: Int) -> Place {
        let start = indentation(ofDepth: depth)
        // The box goes along until it is at the edge. From there on, only the name does.
        let moved = min(scrolled, start + Metrics.beforeBox)
        return Place(
            start: start - moved, covered: scrolled - moved,
            hidesTriangle: start - moved + Metrics.triangle / 2 < OutlineListView.firstLetter
                - OutlineListView.margin - Metrics.besideRow)
    }

    private func indentation(ofDepth depth: Int) -> CGFloat { min(CGFloat(depth) * step, farthest) }

    // MARK: - What the names need

    /// - Parameter isAnyGone: Whether a keyword that had a row has none anymore. Only then can the list
    ///   get narrower, and not for a shorter name or number: one that is scrolled to its end would move.
    func fit(_ rows: [KeywordListRow], counts: [Int64: Int], isAnyGone: Bool) {
        longestNames.rowsChanged()
        if isAnyGone { longestNames.rowsAreGone() }
        longestNames.update { count in
            for row in rows {
                count(row.depth, NameWidth.of(row.name), Self.roomAtEnd(counts[row.keywordID]))
            }
        }
        fit()
    }

    /// The rows tell it, because SwiftUI decides how much a list leaves free beside them.
    func setRowWidth(_ width: CGFloat) {
        if rowWidth != width {
            rowWidth = width
            fit()
        }
    }

    private func fit() {
        let width = rowWidth - Metrics.besideName
        let usualRoomAtEnd = Self.roomAtEnd(1_000)
        let farthest = max(0, width - OutlineRowCellView.leastNameWidth - usualRoomAtEnd)
        let fit = OutlineIndentation.fit(
            names: longestNames.widths, width: width, roomAtEnd: usualRoomAtEnd, farthest: farthest)
        // SwiftUI would draw all rows in view again also for the same value.
        if step != fit.step { step = fit.step }
        if self.farthest != farthest { self.farthest = farthest }
        room = max(0, fit.needed - width).rounded(.up)
        scrollView?.needsLayout = true
    }

    private static func roomAtEnd(_ count: Int?) -> CGFloat {
        OutlinePresentationMetrics.roomAtEnd(hasMark: false, hasDot: false, count: count)
    }

    // MARK: - Scrolling

    /// Scrolls back if the first letter of a row's name is out of view.
    func showName(ofDepth depth: Int) {
        // Unlike in the folder tree, three letters have room beside every box.
        scrollView?.showName(least: 0, most: indentation(ofDepth: depth) + Metrics.beforeBox)
    }

    /// A new view begins at the start.
    fileprivate func begin(in scrollView: SidewaysScrollView) {
        self.scrollView = scrollView
        didScroll(scrollView)
    }

    fileprivate func didScroll(_ scrollView: SidewaysScrollView) {
        // SwiftUI can still have the view from before, which it is about to throw away.
        if scrollView === self.scrollView, scrolled != scrollView.sideways {
            scrolled = scrollView.sideways
        }
    }
}

/// Lets the user scroll the names of the Keyword List sideways.
///
/// SwiftUI's list can only scroll up and down, and hands on what is meant for the other direction to the
/// views around it. So there is an AppKit scroll view around it.
struct KeywordListScroller<Content: View>: NSViewRepresentable {
    let sideways: KeywordListSideways
    /// Whether the list has any rows. While it is closed, there is nothing to scroll.
    let isOpen: Bool
    @ViewBuilder let content: Content

    /// SwiftUI's views inside one of AppKit get what macOS says, such as dark or light, from their window, and
    /// nothing of what the views around them have set. The tests set whether VoiceOver is on.
    ///
    /// Not all of the environment: the list would stay dark for a while when macOS changes to light.
    struct Hosted: View {
        let content: Content
        let hasVoiceOver: Bool

        var body: some View { content.environment(\.accessibilityEnabled, hasVoiceOver) }
    }

    func makeNSView(context: Context) -> KeywordListScrollView {
        let host = NSHostingView(rootView: hosted(context))
        // It is as large as the scroll view, whatever is in it.
        host.sizingOptions = []
        let view = KeywordListScrollView(list: host, sideways: sideways)
        view.isOpen = isOpen
        return view
    }

    func updateNSView(_ view: KeywordListScrollView, context: Context) {
        view.isOpen = isOpen
        (view.documentView as? NSHostingView<Hosted>)?.rootView = hosted(context)
    }

    private func hosted(_ context: Context) -> Hosted {
        Hosted(content: content, hasVoiceOver: context.environment.accessibilityEnabled)
    }
}

/// The scroll view around SwiftUI's list.
final class KeywordListScrollView: SidewaysScrollView {
    private let list: NSView
    private let namesPlace: KeywordListSideways
    var isOpen = true {
        didSet { if isOpen != oldValue { needsLayout = true } }
    }

    init(list: NSView, sideways: KeywordListSideways) {
        self.list = list
        namesPlace = sideways
        super.init(clipView: SidewaysClipView())
        // The list has its own.
        automaticallyAdjustsContentInsets = false
        // `hasHorizontalScroller` already says whether there is anything to scroll. With this on, a permanent
        // scroll bar would stay hidden.
        autohidesScrollers = false
        verticalScrollElasticity = .none
        horizontalScrollElasticity = .none
        horizontalScroller = KeywordListScrollBar()
        documentView = list
        stayingViews = [list]
        sideways.begin(in: self)
    }

    /// The scroll view of the list asks those around it who wants what it can't use itself.
    override func wantsForwardedScrollEvents(for axis: NSEvent.GestureAxis) -> Bool { axis == .horizontal }

    /// Follows the fingers itself. AppKit doesn't hand on the end of a gesture on a trackpad, which
    /// `NSScrollView` would have to know.
    override func scrollWheel(with event: NSEvent) {
        let before = sideways
        // A trackpad counts points, and a mouse wheel lines.
        scrollSideways(
            to: before - event.scrollingDeltaX * (event.hasPreciseScrollingDeltas ? 1 : horizontalLineScroll))
        if sideways != before { flashScrollers() }
    }

    /// The one that SwiftUI makes for the list, once that is in a window. It scrolls up and down.
    fileprivate var listScrollView: NSScrollView? {
        func first(in view: NSView) -> NSScrollView? {
            view as? NSScrollView ?? view.subviews.lazy.compactMap(first).first
        }
        return first(in: list)
    }

    override func layout() {
        super.layout()
        setContentWidth(contentSize.width + (isOpen ? namesPlace.room : 0))
        // A permanent scroll bar below the list takes some of its height.
        if list.frame.size != contentSize { list.setFrameSize(contentSize) }
    }

    override func didScrollSideways() {
        super.didScrollSideways()
        namesPlace.didScroll(self)
    }
}

/// The scroll bar below the list, or over its last row.
///
/// AppKit hands what is scrolled over it to the view that it belongs to, which can only scroll sideways. So
/// the list gets it instead, as if the pointer were over a row, and hands on what is meant for sideways.
private final class KeywordListScrollBar: NSScroller {
    /// Otherwise macOS would show permanent scroll bars here.
    override class var isCompatibleWithOverlayScrollers: Bool { true }

    override func scrollWheel(with event: NSEvent) {
        (superview as? KeywordListScrollView)?.listScrollView?.scrollWheel(with: event)
    }
}

extension View {
    /// Indents a row of the Keyword List, and moves it to the left until its box is at the edge.
    func keywordIndentation(_ sideways: KeywordListSideways, depth: Int) -> some View {
        modifier(KeywordIndentation(sideways: sideways, depth: depth))
    }

    /// Scrolls the name on, below the box.
    func keywordNameSideways(_ sideways: KeywordListSideways, depth: Int) -> some View {
        modifier(KeywordNameSideways(sideways: sideways, depth: depth))
    }

    /// Hides the triangle once it is out of view.
    func keywordTriangleSideways(_ sideways: KeywordListSideways, depth: Int) -> some View {
        modifier(KeywordTriangleSideways(sideways: sideways, depth: depth))
    }
}

// Views of their own, because only what reads the place is updated with each step.

private struct KeywordIndentation: ViewModifier {
    let sideways: KeywordListSideways
    let depth: Int

    func body(content: Content) -> some View {
        content
            .padding(.leading, sideways.place(ofDepth: depth).start)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { sideways.setRowWidth($0) }
    }
}

private struct KeywordNameSideways: ViewModifier {
    let sideways: KeywordListSideways
    let depth: Int

    func body(content: Content) -> some View {
        let covered = sideways.place(ofDepth: depth).covered
        content
            // Wider by as much as is out of view, so that it still ends before the number.
            .padding(.leading, -covered)
            // Some letters reach a little beyond their edge.
            .clipShape(Rectangle().inset(by: covered > 0 ? 0 : -1))
            // What is cut off would still get the clicks, and it lies over the box.
            .contentShape(.rect)
    }
}

private struct KeywordTriangleSideways: ViewModifier {
    let sideways: KeywordListSideways
    let depth: Int

    func body(content: Content) -> some View {
        let isHidden = sideways.place(ofDepth: depth).hidesTriangle
        content
            .opacity(isHidden ? 0 : 1)
            .allowsHitTesting(!isHidden)
    }
}
