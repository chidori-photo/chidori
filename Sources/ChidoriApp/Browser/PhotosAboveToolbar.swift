import AppKit
import SwiftUI

/// The photos with their toolbar as a bar over the lower edge, as wide as they are, and with
/// the window's toolbar over the upper one.
///
/// Photos scroll beneath both, and macOS itself blurs and dims them there, so that the
/// toolbars can be read over each of them. It calls this a *scroll edge effect* with the hard
/// style. SwiftUI has a modifier for it, but that one only reaches SwiftUI's own `ScrollView`,
/// and the grid is AppKit's. There, the effect comes with an *accessory* of an item in a split
/// view. So this is a split view with a single item.
///
/// Beneath the window's toolbar, macOS has the effect for any scroll view, but in the default
/// style, which is too weak for the title over a white photo. An empty accessory there asks
/// for the hard one.
///
/// `NavigationSplitView` has such an item for the photos too. But that one also has the
/// filmstrip, and the bar would lie over it.
///
/// SwiftUI's views inside AppKit's get what macOS says, such as dark or light, from their window, and
/// nothing of what the views around them have set in the environment.
struct PhotosAboveToolbar<Photos: View, Toolbar: View>: NSViewControllerRepresentable {
    let photos: Photos
    let toolbar: Toolbar
    /// How much of the photos is beneath the window's toolbar.
    var windowToolbar: CGFloat = 0

    /// Has the one item, and what SwiftUI shows in it and in its bar.
    final class Controller: NSSplitViewController {
        private let photos: NSHostingController<Photos>
        private let toolbar: NSHostingView<Toolbar>
        /// The height of the empty accessory beneath the window's toolbar.
        private let windowToolbar: NSLayoutConstraint

        init(photos: Photos, toolbar: Toolbar) {
            self.photos = NSHostingController(rootView: photos)
            self.toolbar = NSHostingView(rootView: toolbar)
            let empty = NSView()
            windowToolbar = empty.heightAnchor.constraint(equalToConstant: 0)
            super.init(nibName: nil, bundle: nil)
            // Both are as large as their place, whatever is in them.
            self.photos.sizingOptions = []
            self.toolbar.sizingOptions = []

            let height = self.toolbar.heightAnchor.constraint(equalToConstant: ThumbnailGridMetrics.gridToolbarHeight)
            let item = NSSplitViewItem(viewController: self.photos)
            item.addTopAlignedAccessoryViewController(Self.bar(empty, height: windowToolbar))
            item.addBottomAlignedAccessoryViewController(Self.bar(self.toolbar, height: height))
            addSplitViewItem(item)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            nil
        }

        private static func bar(_ view: NSView, height: NSLayoutConstraint) -> NSSplitViewItemAccessoryViewController {
            let bar = NSSplitViewItemAccessoryViewController()
            bar.view = view
            height.isActive = true
            // The toolbar has its own space at both ends.
            bar.automaticallyAppliesContentInsets = false
            // The default style is weaker, and bright photos could shine through the text.
            if #available(macOS 26.1, *) {
                bar.preferredScrollEdgeEffectStyle = .hard
            }
            return bar
        }

        func show(photos: Photos, toolbar: Toolbar, windowToolbar: CGFloat) {
            if self.windowToolbar.constant != windowToolbar {
                self.windowToolbar.constant = windowToolbar
                // macOS puts an accessory below the window's toolbar, and the effect would go on to its
                // lower edge. Without the room that macOS leaves for the toolbar, it lies right beneath.
                view.additionalSafeAreaInsets.top = -windowToolbar
            }
            self.photos.rootView = photos
            self.toolbar.rootView = toolbar
        }
    }

    func makeNSViewController(context: Context) -> Controller {
        Controller(photos: photos, toolbar: toolbar)
    }

    func updateNSViewController(_ controller: Controller, context: Context) {
        controller.show(photos: photos, toolbar: toolbar, windowToolbar: windowToolbar)
    }
}

#if DEBUG
#Preview("Photos beneath the toolbar") {
    PhotosAboveToolbar(
        photos: PreviewFixtures.thumbnailGridPreview(layout: .grid).ignoresSafeArea(edges: .bottom),
        toolbar: GridToolbar(model: PreviewFixtures.makeModel()))
        .frame(width: 900, height: 500)
}
#endif
