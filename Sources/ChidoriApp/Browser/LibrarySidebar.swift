import AppKit
import SwiftUI

/// The sidebar: the folder tree, and below it the smart collections.
struct LibrarySidebar: View {
    let model: AppModel

    /// How far the edge reaches above and below the line, so that it is easy to hit.
    private static let besideEdge = (above: 3.0, below: 4.0)

    var body: some View {
        let division = model.sidebar
        let isDivided = model.collections.isShown && division.showsCollections
        FoldersAboveCollections(
            height: division.chosen ?? division.held, isDivided: isDivided, aboveEdge: Self.besideEdge.above
        ) {
            // Always the first one, so that it stays the same view when the section comes or goes.
            LibraryFolderListView(model: model)
            if model.collections.isShown {
                CollectionsSection(model: model)
                    .onGeometryChange(for: Double.self) { $0.size.height } action: {
                        division.collectionsWereLaidOut(height: $0)
                    }
                    .background {
                        PointerArea(isDragging: division.isDragging) { if $0 { division.pointerCameToCollections() } }
                            // All of the edge, which begins above the line.
                            .padding(.top, -Self.besideEdge.above)
                    }
            }
            if isDivided {
                // The last one lies over the others.
                PaneEdge(height: division, label: "Collections size")
                    .frame(height: Self.besideEdge.above + 1 + Self.besideEdge.below)
            }
        }
        .onGeometryChange(for: Double?.self) { isDivided ? $0.size.height : nil } action: {
            division.available = $0
        }
        .background {
            PointerArea(isDragging: division.isDragging) { if !$0 { division.pointerLeftSidebar() } }
        }
        .onChange(of: division.showsCollections) { model.updateCollectionCounting() }
        .task { await model.readCollections() }
    }
}

/// Puts the collections at the lower edge and gives the folder tree the rest.
private struct FoldersAboveCollections: Layout {
    /// What the collections get as far as there is room, or nil to share it by what the lists need.
    let height: Double?
    /// Whether there is a line to drag between the lists. Without one, the collections are only a
    /// heading, or not there.
    let isDivided: Bool
    let aboveEdge: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        // A list that is offered endless height tells how much its rows need.
        func need(_ index: Int) -> Double {
            subviews[index].sizeThatFits(ProposedViewSize(width: bounds.width, height: .infinity)).height
        }
        func place(_ index: Int, from y: Double, height: Double) {
            subviews[index].place(
                at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: height))
        }
        guard subviews.count > 1 else {
            subviews.indices.first.map { place($0, from: bounds.minY, height: bounds.height) }
            return
        }
        let collections = if !isDivided {
            need(1)
        } else if let height {
            SidebarShare.limited(height, in: bounds.height)
        } else {
            SidebarShare.shared(in: bounds.height, folders: need(0), collections: need(1))
        }
        let line = bounds.maxY - collections
        place(0, from: bounds.minY, height: max(0, line - bounds.minY))
        place(1, from: line, height: collections)
        if isDivided {
            place(2, from: line - aboveEdge, height: subviews[2].sizeThatFits(.unspecified).height)
        }
    }
}

/// Tells whether the pointer is over it, also below other views and in a window that isn't in front.
///
/// SwiftUI's `onHover` says nothing there, and indexing also goes on while the user works elsewhere.
private struct PointerArea: NSViewRepresentable {
    /// Whether the user is dragging something that began there.
    let isDragging: Bool
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> PointerAreaView { PointerAreaView() }

    func updateNSView(_ view: PointerAreaView, context: Context) {
        view.onChange = onChange
        view.isDragging = isDragging
    }
}

/// While a menu or a sheet is open or something is being dragged, the pointer counts as staying where it
/// was: the user is still busy with what was under it. What AppKit says about the pointer then differs,
/// so the view looks for itself where it is afterwards.
final class PointerAreaView: NSView {
    fileprivate(set) var onChange: ((Bool) -> Void)?
    fileprivate(set) var isDragging = false {
        didSet {
            // Not in the middle of an update of the views.
            if oldValue, !isDragging { Task { checkPointer() } }
        }
    }
    private var isMenuOpen = false
    private var isUserBusy: Bool { isDragging || isMenuOpen || window?.attachedSheet != nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        // `inVisibleRect` lets AppKit follow the size of the view.
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(menuDidOpen), name: NSMenu.didBeginTrackingNotification, object: nil)
        center.addObserver(
            self, selector: #selector(menuDidClose), name: NSMenu.didEndTrackingNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// It only watches the pointer. A part of it can lie above other views, which get the clicks and the
    /// mouse wheel there.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func mouseEntered(with event: NSEvent) { onChange?(true) }
    override func mouseMoved(with event: NSEvent) { onChange?(true) }
    override func mouseExited(with event: NSEvent) {
        if !isUserBusy { onChange?(false) }
    }

    @objc private func menuDidOpen(_ notification: Notification) { isMenuOpen = true }

    @objc private func menuDidClose(_ notification: Notification) {
        isMenuOpen = false
        checkPointer()
    }

    @objc private func sheetDidClose(_ notification: Notification) { checkPointer() }

    /// Finds out whether the pointer left or came while the user was busy. If it rests there, AppKit
    /// says nothing until it moves again.
    private func checkPointer() {
        guard !isUserBusy, let window else {
            return
        }
        let isInside = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        onChange?(isInside && !isHiddenOrHasHiddenAncestor)
    }

    // AppKit doesn't say that the pointer left a view that went away under it.

    override func viewDidHide() {
        super.viewDidHide()
        onChange?(false)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didEndSheetNotification, object: nil)
        if let newWindow {
            center.addObserver(
                self, selector: #selector(sheetDidClose), name: NSWindow.didEndSheetNotification, object: newWindow)
        } else {
            onChange?(false)
        }
    }
}

#if DEBUG
#Preview("Folders and collections") {
    LibrarySidebar(model: PreviewFixtures.makeCollectionsModel())
        .frame(width: 260, height: 500)
}

/// Not all of them are counted yet.
#Preview("Numbers of collections") {
    let model = PreviewFixtures.makeManyCollectionsModel(12)
    for (number, collection) in (model.collections.tree?.collections ?? []).enumerated() where number % 4 != 3 {
        model.collections.counts.numbers[.collection(collection.id)] = [1_234_567, 0, 348_141][number % 3]
    }
    return LibrarySidebar(model: model)
        .frame(width: 260, height: 500)
}

#Preview("Many collections") {
    LibrarySidebar(model: PreviewFixtures.makeManyCollectionsModel())
        .frame(width: 260, height: 500)
}

#Preview("Collections couldn't be read") {
    let model = PreviewFixtures.makeModel()
    model.collections.couldNotRead = true
    return LibrarySidebar(model: model)
        .frame(width: 260, height: 500)
}
#endif
