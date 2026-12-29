import AppKit
import SwiftUI

/// The photos with their toolbar as a bar over the lower edge, as wide as they are.
///
/// Photos scroll beneath the bar, and macOS itself blurs and dims them there, so that the
/// toolbar can be read over each of them. It calls this a *scroll edge effect* with the hard
/// style. SwiftUI has a modifier for it, but that one only reaches SwiftUI's own `ScrollView`,
/// and the grid is AppKit's. There, the effect comes with an *accessory* of an item in a split
/// view. So this is a split view with a single item.
///
/// `NavigationSplitView` has such an item for the photos too. But that one also has the
/// filmstrip and the right panel, and the bar would lie over both.
///
/// SwiftUI's views inside AppKit's get what macOS says, such as dark or light, from their window, and
/// nothing of what the views around them have set in the environment.
struct PhotosAboveToolbar<Photos: View, Toolbar: View>: NSViewControllerRepresentable {
    let photos: Photos
    let toolbar: Toolbar

    /// Has the one item, and what SwiftUI shows in it and in its bar.
    final class Controller: NSSplitViewController {
        private let photos: NSHostingController<Photos>
        private let toolbar: NSHostingView<Toolbar>

        init(photos: Photos, toolbar: Toolbar) {
            self.photos = NSHostingController(rootView: photos)
            self.toolbar = NSHostingView(rootView: toolbar)
            super.init(nibName: nil, bundle: nil)
            // Both are as large as their place, whatever is in them.
            self.photos.sizingOptions = []
            self.toolbar.sizingOptions = []

            let bar = NSSplitViewItemAccessoryViewController()
            bar.view = self.toolbar
            bar.view.heightAnchor.constraint(equalToConstant: ThumbnailGridMetrics.gridToolbarHeight).isActive = true
            // The toolbar has its own space at both ends.
            bar.automaticallyAppliesContentInsets = false
            // The default style is weaker, and bright photos could shine through the text.
            if #available(macOS 26.1, *) {
                bar.preferredScrollEdgeEffectStyle = .hard
            }
            let item = NSSplitViewItem(viewController: self.photos)
            item.addBottomAlignedAccessoryViewController(bar)
            addSplitViewItem(item)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            nil
        }

        func show(photos: Photos, toolbar: Toolbar) {
            self.photos.rootView = photos
            self.toolbar.rootView = toolbar
        }
    }

    func makeNSViewController(context: Context) -> Controller {
        Controller(photos: photos, toolbar: toolbar)
    }

    func updateNSViewController(_ controller: Controller, context: Context) {
        controller.show(photos: photos, toolbar: toolbar)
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
