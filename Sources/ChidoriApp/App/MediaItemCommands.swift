import SwiftUI
import ChidoriServices

/// The menus Photo and Keywords: what can be done with the selected photos, and with the
/// keywords and their list.
public struct MediaItemCommands: Commands {
    let model: AppModel

    /// `AppModel.libraryMenu` must not use any of these as well.
    static let shortcuts: [MediaItemBrowserAction: KeyboardShortcut] = [
        .revealInFinder: KeyboardShortcut("r", modifiers: .command),
        .openVideoExternally: KeyboardShortcut("o", modifiers: [.command, .shift]),
    ]

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some Commands {
        CommandMenu("Photo") {
            PhotoMenuItems(model: model)
        }
        CommandMenu("Keywords") {
            KeywordMenuItems(model: model)
        }
    }
}

/// The menu bar's items for the selected photos, as a view so that tests can make a menu of it.
struct PhotoMenuItems: View {
    let model: AppModel

    var body: some View {
        items.disabled(model.isWindowClosed)
    }

    @ViewBuilder
    private var items: some View {
        // These two are only gray without the window, because their items have keys without ⌘. A
        // gray one would take its key from a text.
        PhotoLabelMenu(
            model: model, count: model.selection.count, photos: model.photosInMenuBar, isInMenuBar: true)
        PhotoRatingMenu(
            model: model, count: model.photosInMenuBar?.keywordCount, photos: model.photosInMenuBar, isInMenuBar: true)
        Divider()
        Button(AppModel.goToFolderTitle) {
            if let item = model.selectedItem {
                Task { await model.goToFolder(of: item) }
            }
        }
        .disabled(model.isLeavingFolder || model.selectedItem.flatMap(model.folderToGoTo) == nil)
        Button(MediaItemBrowserAction.revealInFinder.title) {
            Task { await model.performMediaItemAction(.revealInFinder) }
        }
        .keyboardShortcut(MediaItemCommands.shortcuts[.revealInFinder])
        .disabled(!model.canPerformMediaItemAction(.revealInFinder))

        Button(MediaItemBrowserAction.openVideoExternally.title) {
            Task { await model.performMediaItemAction(.openVideoExternally) }
        }
        .keyboardShortcut(MediaItemCommands.shortcuts[.openVideoExternally])
        .disabled(!model.canPerformMediaItemAction(.openVideoExternally))
        Divider()
        TryAgainMenuItem(model: model, photos: model.photosInMenuBar)
    }
}
