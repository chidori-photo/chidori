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
/// whether the sidebar is hidden nor passes the keyboard on when a view goes away.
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
            // The panel on the right can be in a split view of its own.
            .first { $0.splitViewItems.contains { $0.behavior == .sidebar } }
        if window != nil {
            model.panels = self
        }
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

    func filmstripWillHide() {
        photoViews.first(where: Self.isFilmstrip).map(handOverKeyboard)
    }

    /// Makes a narrow window wide enough first. SwiftUI would do it too, but adds the
    /// width of the panel once more.
    func rightPanelWillShow() {
        guard let window, window.frame.width < RightPanel.smallestWindowWidth else {
            return
        }
        window.setFrame(
            Self.frame(window.frame, widenedTo: RightPanel.smallestWindowWidth, on: window.screen?.visibleFrame),
            display: true
        )
    }

    /// The window moves to the left if it would end outside of the screen.
    static func frame(_ frame: NSRect, widenedTo width: CGFloat, on screen: NSRect?) -> NSRect {
        var frame = frame
        frame.size.width = width
        if let screen {
            frame.origin.x = max(screen.minX, min(frame.minX, screen.maxX - width))
        }
        return frame
    }

    func rightPanelWillHide() {
        // SwiftUI has the panel in a split view of AppKit too.
        let responder = window?.firstResponder as? NSView
        let views = sequence(first: responder, next: { $0?.superview }).compactMap { $0 }
        for controller in views.compactMap({ ($0 as? NSSplitView)?.delegate as? NSSplitViewController }) {
            controller.splitViewItems.filter { $0.behavior == .inspector }
                .forEach { handOverKeyboard(from: $0.viewController.view) }
        }
    }

    /// Gives the keyboard to the grid or the large photo if a panel has it that goes
    /// away. Otherwise no view would have it, and no key would do anything.
    private func handOverKeyboard(from panel: NSView) {
        guard let window, (window.firstResponder as? NSView)?.isDescendant(of: panel) == true,
              let photos = photoViews.first(where: { !Self.isFilmstrip($0) }) else {
            return
        }
        window.makeFirstResponder(photos)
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
