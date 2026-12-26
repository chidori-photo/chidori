import AppKit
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
/// view.
///
/// What can never apply to the photo isn't in it, and what is off for a moment says why. The
/// menu bar has all of it too (`PhotoMenuItems`, `KeywordMenuItems`).
struct MediaItemMenuItems: View {
    let model: AppModel
    /// The label and the keywords are for all of them, the rest is about the clicked one.
    let photos: PhotosInMenu

    var body: some View {
        Menu(ColorLabelText.menuTitle(for: photos.count)) {
            ColorLabelMenuItems(isChecked: photos.isChecked) { label in
                // Starts now, so that no key can change the photo before.
                Task.immediate { await model.chooseLabel(label, for: photos.selection) }
            }
        }
        .off(because: model.whyLabelingIsOff)
        if photos.keywordCount != 0 {
            Button(KeywordText.addTitle(for: photos.keywordCount)) { model.goToKeywordField() }
                .off(because: model.isLeavingFolder ? AppModel.folderIsOpening : nil)
        }
        let folder = photos.clicked.flatMap(model.folderToGoTo)
        // While the details are loading, only what every photo has.
        let actions = MediaItemBrowserAction.allCases.filter { action in
            photos.clicked.map(action.applies) ?? (action == .revealInFinder)
        }
        if folder != nil || !actions.isEmpty {
            Divider()
        }
        if folder != nil, let item = photos.clicked {
            Button(AppModel.goToFolderTitle) { Task { await model.goToFolder(of: item) } }
                .off(because: model.isLeavingFolder ? AppModel.folderIsOpening : nil)
        }
        ForEach(actions, id: \.self) { action in
            Button(action.title) {
                if let item = photos.clicked {
                    Task { await model.performMediaItemAction(action, forItemID: item.id) }
                }
            }
            .off(because: photos.clicked == nil ? "The details of this photo are still loading." : model.whyMediaActionIsOff)
        }
    }
}

private extension View {
    /// Grays a menu item out for the moment and says why in its tooltip, or does nothing
    /// without a reason.
    func off(because reason: String?) -> some View {
        disabled(reason != nil).help(reason ?? "")
    }
}

extension AppModel {
    /// The context menu for this photo. It is about all selected ones if this is one of them,
    /// but in Loupe view only about the photo shown.
    ///
    /// - Parameter item: Nil while its details are loading.
    func makePhotoMenu(for itemID: Int64, _ item: MediaItem?) -> NSMenu {
        let target = itemsToLabel
        // While another folder opens, a click selects nothing.
        let photos = target.contains(itemID) ? target : MediaSelection(itemID)
        return NSHostingMenu(rootView: MediaItemMenuItems(
            model: self, photos: PhotosInMenu(photos, clicked: item, in: self)))
    }
}

extension NSView {
    /// Opens a context menu in the middle of what can be seen of this view, for VoiceOver.
    ///
    /// - Returns: Whether there is one.
    func openForVoiceOver(_ menu: NSMenu?) -> Bool {
        let middle = NSPoint(x: visibleRect.midX, y: visibleRect.midY)
        guard let menu, let window, let event = NSEvent.mouseEvent(
            with: .rightMouseDown, location: convert(middle, to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1) else {
            return false
        }
        // Returns once the menu is closed.
        NSMenu.popUpContextMenu(menu, with: event, for: self)
        return true
    }
}

#if DEBUG
#Preview("Context menu of all photos") {
    let model = PreviewFixtures.makeModel()
    model.selectAllItems(activating: nil)
    return Menu("Right-click") {
        MediaItemMenuItems(
            model: model, photos: PhotosInMenu(model.selection, clicked: model.selectedItem, in: model))
    }
    .padding(24)
}
#endif
