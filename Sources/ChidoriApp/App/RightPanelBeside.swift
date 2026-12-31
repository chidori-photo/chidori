import AppKit
import SwiftUI
import ChidoriDomain
import ChidoriServices

extension View {
    /// Shows the right panel beside the workspace, as macOS's own *inspector*: an item of a split view with
    /// the same glass as the sidebar, up to the upper edge of the window.
    ///
    /// It belongs around the whole `NavigationSplitView`, and the buttons above the panel belong into it.
    /// Otherwise the window's toolbar would lie over the panel as a bar with a line below it.
    func rightPanel(model: AppModel, snapshot: LibrarySnapshot) -> some View {
        modifier(RightPanelBeside(model: model, snapshot: snapshot))
    }
}

private struct RightPanelBeside: ViewModifier {
    let model: AppModel
    let snapshot: LibrarySnapshot

    func body(content: Content) -> some View {
        // With `body:`, this is only about what is added there, and not about the workspace, whose messages
        // still move.
        content.transaction {
            // Otherwise the panel slides. When a slide ends, SwiftUI writes its result into the binding, which
            // would undo an F8 that was pressed meanwhile.
            $0.disablesAnimations = true
            $0.animation = nil
        } body: { workspace in
            workspace
                .background(PanelItemObserver(model: model))
                .inspector(isPresented: Binding(
                    get: { model.showsRightPanel },
                    // The user can also close it by dragging its edge, as the sidebar.
                    set: { if $0 != model.showsRightPanel { model.toggleRightPanel() } }
                )) {
                    // SwiftUI keeps this while the panel is hidden, with its width and its part of the toolbar.
                    // The panel itself would read the keywords of each photo that the user goes to.
                    ZStack {
                        if model.showsRightPanel {
                            RightPanel(model: model)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .toolbar {
                        RightPanelToolbar(model: model, snapshot: snapshot)
                    }
                    // With the line that macOS draws at its edge.
                    .inspectorColumnWidth(RightPanel.width + 1)
                }
        }
    }
}

/// Does what has to be done right before macOS shows or hides the panel, whoever asked for it.
private struct PanelItemObserver: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context: Context) -> PanelItemObserverView { PanelItemObserverView(model: model) }

    func updateNSView(_ view: PanelItemObserverView, context: Context) {}
}

/// An empty view, which only knows its window and the split view around it.
private final class PanelItemObserverView: NSView {
    private let model: AppModel
    private weak var panel: NSSplitViewItem?
    private let edge = HiddenPanelEdge()
    /// Ends by itself when it is released.
    private var observation: NSKeyValueObservation?
    /// The window's smallest size, while the panel appears or goes away.
    private var smallestSize: NSSize?

    init(model: AppModel) {
        self.model = model
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        edge.removeFromSuperview()
        let controller = window == nil ? nil : sequence(first: self as NSView, next: \.superview).lazy
            .compactMap { ($0 as? NSSplitView)?.delegate as? NSSplitViewController }
            .first { $0.splitViewItems.contains { $0.behavior == .inspector } }
        panel = controller?.splitViewItems.first { $0.behavior == .inspector }
        if let controller {
            edge.lie(over: controller)
            edge.isHidden = panel?.isCollapsed != true
        }
        // With `.prior`, AppKit also calls it right before it changes the item.
        observation = panel?.observe(\.isCollapsed, options: .prior) { [weak self] _, change in
            let isBefore = change.isPrior
            // AppKit changes its views on the main thread only.
            MainActor.assumeIsolated { isBefore ? self?.panelWillChange() : self?.panelDidChange() }
        }
    }

    private func panelWillChange() {
        // Dragging the edge hides the panel without `toggleRightPanel`. A panel that appears has no keyboard.
        model.panels?.rightPanelWillHide()
        guard let window else { return }
        // macOS adds the width of the panel to the smallest width of the window, and makes the window wider if
        // it is narrower than that. But that smallest width has room for the panel already. So there is none
        // for this moment, and the photos make room.
        smallestSize = window.contentMinSize
        window.contentMinSize.width = 0
    }

    private func panelDidChange() {
        if let smallestSize { window?.contentMinSize = smallestSize }
        smallestSize = nil
        edge.isHidden = panel?.isCollapsed != true
    }
}

/// Lies over the right edge of the photos while the panel is hidden, and hands what the pointer does there on
/// to them.
///
/// macOS keeps the last three points for the edge of the hidden panel, although nothing is to be seen of it.
/// In full screen, a pointer pushed to the edge of the screen is there, and couldn't scroll the photos.
private final class HiddenPanelEdge: NSView {
    private weak var workspace: NSView?

    func lie(over controller: NSSplitViewController) {
        let splitView = controller.splitView
        workspace = controller.splitViewItems.first?.viewController.view
        // Not inside of the split view, which looks for its edges before it asks the views in it.
        splitView.superview?.addSubview(self)
        guard superview != nil else { return }
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 3), trailingAnchor.constraint(equalTo: splitView.trailingAnchor),
            topAnchor.constraint(equalTo: splitView.topAnchor), bottomAnchor.constraint(equalTo: splitView.bottomAnchor),
        ])
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point), let workspace, let parent = workspace.superview else { return nil }
        return workspace.hitTest(parent.convert(point, from: superview))
    }
}
