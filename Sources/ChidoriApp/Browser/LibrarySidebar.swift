import AppKit
import SwiftUI

extension SectionShare {
    static let folders = SectionShare(
        name: "Folders", closedHeight: SectionHeadingMetrics.height, leastHeight: leastHeightOfTree, weight: 0.6,
        followsRows: true)
    static let collections = SectionShare(
        name: "Collections", key: "collectionsHeight", closedHeight: 1 + SectionHeadingMetrics.height,
        leastHeight: leastHeightOfTree, weight: 0.4, followsRows: true)

    /// A heading and three rows, with the line above them.
    private static let leastHeightOfTree = 1 + SectionHeadingMetrics.height
        + 3 * Double(OutlinePresentationMetrics.rowHeight) + Double(OutlinePresentationMetrics.spaceBelowRows)
}

/// The sidebar: the folder tree, and below it the smart collections.
struct LibrarySidebar: View {
    let model: AppModel

    var body: some View {
        let division = model.sections.sidebar
        SectionStack(division: division, sections: sections) {
            // Always the first one, so that it stays the same view when the section comes or goes.
            LibraryFolderListView(model: model)
            if model.collections.isShown {
                CollectionsSection(model: model)
                    .background {
                        PointerArea(isDragging: division.isDragging) { if $0 { division.hold() } }
                            // All of the edge, which begins above the line.
                            .padding(.top, -SectionEdgeMetrics.above)
                    }
            }
        }
        .background {
            PointerArea(isDragging: division.isDragging) { if !$0 { division.letGo() } }
        }
        .onChange(of: model.expandsCollections) { model.updateCollectionCounting() }
        .task { await model.readCollections() }
    }

    private var sections: [ShownSection] {
        [ShownSection(share: .folders, isOpen: true)]
            + (model.collections.isShown ? [ShownSection(share: .collections, isOpen: model.expandsCollections)] : [])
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
