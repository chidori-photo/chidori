import AppKit
import OSLog

private let logger = Logger(subsystem: "photo.chidori", category: "thumbnails")

/// Sees to it that a list view has cells where it is scrolled to.
///
/// `NSCollectionView` can stop following: its scroll view is somewhere else, but it still takes the
/// former photos for the ones in view, and stays empty however far it is scrolled. The filmstrip did
/// so after photos had gone and the window had been minimized for a while (#1096). Why macOS does
/// that isn't known, and nothing in the list view tells, so this compares the two. Neither a new
/// layout nor new data ends it, but another size of the clip view does, as when the user drags the
/// filmstrip's edge.
@MainActor
final class CellsInView {
    /// Longer than macOS takes to follow by itself.
    private static let pause: Duration = .milliseconds(300)

    private weak var view: NSCollectionView?
    private var look: Task<Void, Never>?
    /// Whether it is about to look, for tests.
    var isLooking: Bool { look != nil }

    init(of view: NSCollectionView) {
        self.view = view
    }

    /// Looks once the view has had the time to follow. Many calls in a row look only once per pause.
    func checkSoon() {
        guard look == nil else {
            return
        }
        look = Task { [weak self] in
            try? await Task.sleep(for: Self.pause)
            self?.look = nil
            self?.check()
        }
    }

    /// Whether a photo that should be in view has no cell.
    private var isLeftBehind: Bool {
        guard let view, view.window != nil, let clip = view.enclosingScrollView?.contentView,
              let layout = view.collectionViewLayout else {
            return false
        }
        // While the user scrolls, macOS makes the new cells only in its next layout. In a list that is
        // left behind, this makes none.
        view.layoutSubtreeIfNeeded()
        let cells = view.indexPathsForVisibleItems()
        return layout.layoutAttributesForElements(in: clip.bounds)
            .contains { $0.indexPath.map { !cells.contains($0) } ?? false }
    }

    private func check() {
        guard isLeftBehind, let clip = view?.enclosingScrollView?.contentView else {
            return
        }
        // Says when it happened, which may tell one day why.
        logger.notice("macOS lost track of what a list has in view")
        // Not the width, by which the grid arranges its rows.
        let size = clip.frame.size
        clip.setFrameSize(NSSize(width: size.width, height: size.height - 1))
        clip.setFrameSize(size)
    }
}
