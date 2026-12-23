import SwiftUI
import ChidoriDomain
import ChidoriServices

/// What the context menu of a photo or video offers. The Item menu has the same.
struct MediaItemMenuItems: View {
    let model: AppModel
    /// Stays the one that was clicked, whatever is selected by the time of the choice.
    /// Nil while its details are loading.
    let item: MediaItem?

    var body: some View {
        button("Reveal in Finder", .revealInFinder)
        button("Open in External Player", .openVideoExternally)
    }

    private func button(_ title: String, _ action: MediaItemBrowserAction) -> some View {
        Button(title) {
            if let item {
                Task { await model.performMediaItemAction(action, forItemID: item.id) }
            }
        }
        .disabled(item.map { !model.canPerformMediaItemAction(action, for: $0) } ?? true)
    }
}
