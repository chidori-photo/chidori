import SwiftUI
import ChidoriDomain
import ChidoriServices

extension MediaItemBrowserAction {
    /// What menus and buttons call it.
    var title: String {
        switch self {
        case .revealInFinder: "Reveal in Finder"
        case .openVideoExternally: "Open in External Player"
        }
    }
}

/// What the context menu of a photo or video offers in the grid, the filmstrip and Loupe
/// view. The Photo menu has more.
struct MediaItemMenuItems: View {
    let model: AppModel
    /// Stays the one that was clicked, whatever is selected by the time of the choice.
    /// Nil while its details are loading.
    let item: MediaItem?

    var body: some View {
        button(.revealInFinder)
        button(.openVideoExternally)
    }

    private func button(_ action: MediaItemBrowserAction) -> some View {
        Button(action.title) {
            if let item {
                Task { await model.performMediaItemAction(action, forItemID: item.id) }
            }
        }
        .disabled(item.map { !model.canPerformMediaItemAction(action, for: $0) } ?? true)
    }
}

extension AppModel {
    /// The context menu for this photo.
    ///
    /// - Parameter item: Nil while its details are loading.
    func makePhotoMenu(for itemID: Int64, _ item: MediaItem?) -> NSMenu {
        NSHostingMenu(rootView: MediaItemMenuItems(model: self, item: item))
    }
}
