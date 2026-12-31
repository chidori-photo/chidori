import AppKit
import SwiftUI

/// What the filmstrip showed when it was hidden, besides its scroll position, which the
/// model has anyway (`browserScrollAnchors`).
struct HiddenFilmstrip: Equatable {
    let activeID: Int64?
    let sortRevision: Int
}

/// The panels around the photos, which the View menu shows and hides.
extension AppModel {
    func toggleSidebar() {
        panels?.toggleSidebar()
    }

    func toggleFilmstrip() {
        let state = HiddenFilmstrip(activeID: selectedItemID, sortRevision: sortRevision)
        if showsFilmstrip {
            hiddenFilmstrip = state
            panels?.filmstripWillHide()
        } else {
            // The filmstrip is a new view then, which would scroll to the active photo.
            // That is right only if the user went to another one meanwhile.
            filmstripScrollRestore = nil
            if state == hiddenFilmstrip || state.activeID == nil, let anchor = browserScrollAnchors[.filmstrip] {
                scrollRestoreToken += 1
                filmstripScrollRestore = BrowserScrollRestore(anchor: anchor, token: scrollRestoreToken)
            }
        }
        showsFilmstrip.toggle()
    }
}

/// Reaches the window's panels from inside of it. SwiftUI neither tells a menu item
/// whether the sidebar is hidden nor passes the keyboard on when a view goes away or comes.
struct LibraryPanels: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context: Context) -> LibraryPanelsView {
        LibraryPanelsView(model: model)
    }

    func updateNSView(_ view: LibraryPanelsView, context: Context) {}
}

/// An empty view, which only knows its window.
final class LibraryPanelsView: NSView {
    private let model: AppModel
    /// The controller behind `NavigationSplitView`.
    private weak var splitView: NSSplitViewController?
    /// Ends by itself when it is released.
    private var observation: NSKeyValueObservation?

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    private var sidebar: NSSplitViewItem? {
        splitView?.splitViewItems.first { $0.behavior == .sidebar }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observation = nil
        splitView = window == nil ? nil : sequence(first: self, next: \.superview).lazy
            .compactMap { ($0 as? NSSplitView)?.delegate as? NSSplitViewController }
            .first
        if window != nil {
            model.panels = self
        }
        // By default, macOS keeps the photos as wide as they are while the sidebar slides in, if the screen
        // has room for a wider window. Until the end, the workspace is then wider than its window, which
        // sticks out on both sides. Around it is the split view of the right panel, and with both, the slide
        // stalled and could stop halfway. Hiding and showing it quickly also left the window wider. With
        // this, the photos make room from the start.
        sidebar?.collapseBehavior = .useConstraints
        // The button in the toolbar and dragging the edge hide it too. AppKit reports
        // that through key-value observing, its older kind of `@Observable`.
        observation = sidebar?.observe(\.isCollapsed) { [weak self] _, _ in
            // AppKit changes its views on the main thread only.
            MainActor.assumeIsolated { self?.noteSidebar() }
        }
        noteSidebar()
    }

    /// Later, because SwiftUI may be updating its views now.
    private func noteSidebar() {
        Task { [weak self] in
            guard let self, model.panels === self else {
                return
            }
            let isHidden = sidebar?.isCollapsed
            if model.isSidebarHidden != isHidden {
                model.isSidebarHidden = isHidden
            }
        }
    }

    func toggleSidebar() {
        guard let sidebar else {
            return
        }
        if !sidebar.isCollapsed {
            handOverKeyboard(from: sidebar.viewController.view)
        }
        splitView?.toggleSidebar(nil)
    }

    /// Brings back a toolbar that the user has hidden.
    func showToolbar() {
        if let toolbar = window?.toolbar, !toolbar.isVisible {
            toolbar.isVisible = true
        }
    }

    func filmstripWillHide() {
        photoViews.first(where: Self.isFilmstrip).map(handOverKeyboard)
    }

    func rightPanelWillHide() {
        // SwiftUI makes the panel's list an outline view. The folder tree is the only other.
        let list = sequence(first: window?.firstResponder as? NSView, next: { $0?.superview })
            .first { $0 is NSOutlineView }
        if let list = list ?? nil, sidebar.map({ list.isDescendant(of: $0.viewController.view) }) != true {
            handOverKeyboard(from: list)
        }
    }

    // MARK: - The keyboard of the photos

    /// Photos have come into the window: it opened, another folder is shown, or the grid and Loupe view
    /// took each other's place. They get the keyboard if nothing else has it, so that their keys work and
    /// the selection is blue. A user who is in the folder tree, a list or a text field stays there, and a
    /// sheet is a window of its own.
    ///
    /// Only this decides it. `focusPhotos` is for when the user goes to the photos himself, or when what
    /// has the keyboard goes away.
    func photosCame() {
        // Later, because SwiftUI is updating its views now. What goes away with the folder before can still
        // have the keyboard, and the window itself gets it once that is gone.
        Task { [weak self] in
            if let self, let window, window.firstResponder === window {
                focusPhotos()
            }
        }
    }

    /// Gives the keyboard to the grid or the large photo, or to nothing if there are no photos. Then
    /// the next ones get it (`photosCame`).
    func focusPhotos() {
        window?.makeFirstResponder(photos)
    }

    /// The filter row or a message is gone, and one of its buttons had the keyboard.
    func barWithKeyboardDidHide() {
        if photos != nil {
            focusPhotos()
        }
    }

    /// The user has chosen something for the photos in a menu below them. With Keyboard Navigation, its
    /// button has the keyboard, and the keys for ratings and labels would do nothing there.
    func menuOfPhotosWasUsed() {
        if window?.firstResponder is NSPopUpButton {
            focusPhotos()
        }
    }

    /// Takes the keyboard from a panel that goes away. Otherwise no key would do anything.
    private func handOverKeyboard(from panel: NSView) {
        if (window?.firstResponder as? NSView)?.isDescendant(of: panel) == true {
            focusPhotos()
        }
    }

    /// Edit > Select All, from anywhere in the window (`LibraryApplication`). The grid
    /// knows which photo the user sees first.
    override func selectAll(_ sender: Any?) {
        photos?.selectAll(sender)
    }

    /// The grid or the large photo, or nil if the folder has no photos to show.
    var photos: NSView? {
        photoViews.first { !Self.isFilmstrip($0) }
    }

    private var photoViews: [NSView] {
        func find(in view: NSView) -> [NSView] {
            view is any PhotoKeyView ? [view] : view.subviews.flatMap(find)
        }
        return window?.contentView.map(find) ?? []
    }

    private static func isFilmstrip(_ view: NSView) -> Bool {
        (view as? ThumbnailCollectionView)?.coordinator?.layout == .filmstrip
    }
}
