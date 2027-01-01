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
    /// The label, the keywords and Try Again are for all of them, the rest is about the clicked one.
    let photos: PhotosInMenu
    /// Selects only this photo, as a click on it does.
    let select: (Int64) -> Void

    var body: some View {
        PhotoLabelMenu(model: model, count: photos.count, photos: photos)
            .off(because: model.whyLabelingIsOff)
        if photos.canBeRated {
            PhotoRatingMenu(model: model, count: photos.keywordCount, photos: photos)
                .off(because: model.whyLabelingIsOff)
        }
        if photos.keywordCount != 0 {
            Button(KeywordText.addTitle(for: photos.keywordCount, selectsFirst: !photos.areSelected)) {
                model.addKeywords(to: photos, selecting: select)
            }
                .off(because: model.isLeavingFolder ? model.whatIsOpening : nil)
            // The active photo is one of the selected ones, so another one has nothing to do with it.
            if photos.areSelected {
                KeywordsOfActivePhotoItem(model: model, photos: photos)
            }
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
                .off(because: model.isLeavingFolder ? model.whatIsOpening : nil)
        }
        ForEach(actions, id: \.self) { action in
            Button(action.title) {
                if let item = photos.clicked {
                    Task { await model.performMediaItemAction(action, of: item) }
                }
            }
            .off(because: photos.clicked == nil ? "The details of this photo are still loading." : model.whyMediaActionIsOff)
        }
        if !photos.failedIDs.isEmpty {
            Divider()
            TryAgainMenuItem(model: model, photos: photos)
        }
    }
}

/// Color Label for photos, in the context menu and in the menu bar.
struct PhotoLabelMenu: View {
    let model: AppModel
    let count: Int
    /// Nil in the menu bar while that is closed. Then it is about whatever is selected, and
    /// nothing is checked, because nobody has looked at the labels.
    let photos: PhotosInMenu?
    /// Only the menu bar has the keys, and what they do with Shift.
    var isInMenuBar = false

    var body: some View {
        Menu(ColorLabelText.menuTitle(for: count)) {
            ColorLabelMenuItems(
                text: model.labelText,
                isChecked: { photos?.isChecked($0) == true },
                key: { isInMenuBar ? key(for: $0) : nil },
                onSelect: { choose($0, goesOn: false) })
            if isInMenuBar {
                Divider()
                ForEach(ColorLabelText.choices, id: \.self) { label in
                    Button { choose(label, goesOn: true) } label: {
                        ColorLabelMenuItemLabel(
                            label: label, name: AnnotationKey.nameWithNextPhoto(model.labelText.labelText(for: label)))
                    }
                    .keyboardShortcut(key(for: label, goesOn: true))
                }
            }
        }
    }

    private func key(for label: ChidoriDomain.Label?, goesOn: Bool = false) -> KeyboardShortcut? {
        AnnotationKey.shortcut(for: .label(label), goesOn: goesOn, in: model)
    }

    private func choose(_ label: ChidoriDomain.Label?, goesOn: Bool) {
        AnnotationKey.perform(in: model) {
            // Starts now, so that no key can change the photo before.
            Task.immediate {
                await model.chooseLabel(label, for: photos?.meant ?? model.photosOfMenuItem, goesOn: goesOn)
            }
        }
    }
}

extension View {
    /// Grays a menu item out for the moment and says why in its tooltip, or does nothing
    /// without a reason.
    func off(because reason: String?) -> some View {
        disabled(reason != nil).help(reason ?? "")
    }
}

extension AppModel {
    /// The context menu for this photo. It is about all selected ones if this is one of them, also in Loupe
    /// view. Otherwise it is about this one alone.
    ///
    /// - Parameters:
    ///   - item: Nil while its details are loading.
    ///   - select: Selects only the photo with this ID. A view that is clicked gives its own, or
    ///     it would scroll to the photo.
    func makePhotoMenu(for itemID: Int64, _ item: MediaItem?, select: ((Int64) -> Void)? = nil) -> NSMenu {
        let isSelected = selection.contains(itemID)
        let photos = photosInMenu(
            isSelected ? selection : MediaSelection(itemID), areSelected: isSelected, clicked: item)
        return NSHostingMenu(rootView: MediaItemMenuItems(
            model: self, photos: photos, select: select ?? { self.selectItem($0) }))
    }

    /// What a menu about these photos says, with what is known now. What is missing is read in the
    /// background.
    func photosInMenu(_ selection: MediaSelection, areSelected: Bool, clicked: MediaItem?) -> PhotosInMenu {
        let failedIDs = failedPhotos(in: selection)
        // More can get neither a label nor keywords. Choosing one says so.
        guard selection.count <= labelLimit, let loaded = folderContents?.loadedItems else {
            return PhotosInMenu(
                selection, areSelected: areSelected, clicked: clicked, summary: nil, failedIDs: failedIDs)
        }
        var keywordCount: Int?
        if showsRightPanel, let shown = selectionKeywords, shown.entries != nil, shown.itemIDs == selection.itemIDs {
            // The panel has asked the catalog about the same photos, also those that aren't loaded.
            keywordCount = shown.canAdd ? shown.total : 0
        }
        let photos = PhotosInMenu(
            selection, areSelected: areSelected, clicked: clicked, summary: loaded.summary(of: selection.itemIDs),
            keywordCount: keywordCount, lookedSelected: looksSelected, failedIDs: failedIDs)
        if photos.needsLabels || photos.needsRatings, let service = environment?.getMediaItems {
            let (itemIDs, needsLabels, needsRatings) = (selection.itemIDs, photos.needsLabels, photos.needsRatings)
            photos.catalogRead = Task {
                let read = Task.detached(priority: .userInitiated) {
                    // Without an answer, nothing is checked.
                    (labels: needsLabels ? try? service.colorLabels(of: itemIDs) : nil,
                     ratings: needsRatings ? try? service.ratings(of: itemIDs) : nil)
                }
                let (labels, ratings) = await read.value
                photos.show(labels: labels, ratings: ratings)
            }
        }
        return photos
    }

    /// The photos that a chosen menu item is about: those that were selected when the menu opened. SwiftUI
    /// works out the items again while it is open, so they can't know that themselves.
    ///
    /// For a key of the menu bar, nobody opened a menu, so it is about those that are selected now.
    var photosOfMenuItem: PhotosMeant {
        isItemChosenByKey ? photosNow : openedMenu.photos ?? photosNow
    }

    var isItemChosenByKey: Bool { SelectionMenuItems.itemKey(NSApplication.shared.currentEvent) != nil }

    /// Notes what the menu that opens now is about, whichever it is.
    func menuDidOpen() {
        openedMenu.photos = photosNow
        openedMenu.change = lastChange.change
    }

    /// Finds out what the menu bar says about the selected photos. Only now: SwiftUI works out
    /// its items after every change, and going through 100,000 photos each time would hold up
    /// the arrow keys.
    func menuBarDidOpen() {
        menuDidOpen()
        openedMenu.inMenuBar = photosInMenu(selection, areSelected: true, clicked: selectedItem)
    }

    /// What the menu bar knows about the selected photos, or nil if others are selected since it
    /// opened.
    ///
    /// Not an object without labels instead: the menu would keep the selection with it, and Swift
    /// copies a set of up to a million IDs when it changes while something else holds it.
    var photosInMenuBar: PhotosInMenu? {
        // Takes no time as long as nobody changed the selection.
        openedMenu.inMenuBar.flatMap { $0.selection.itemIDs == selection.itemIDs ? $0 : nil }
    }
}

extension NSView {
    /// Opens a context menu in the middle of what can be seen of this view, for VoiceOver.
    ///
    /// - Parameter owner: Learns when the menu opens and closes. Without one, this view does.
    /// - Returns: Whether there is one.
    func openForVoiceOver(_ menu: NSMenu?, tellingTo owner: NSView? = nil) -> Bool {
        guard let menu, let event = rightClickForVoiceOver() else {
            return false
        }
        // Returns once the menu is closed.
        NSMenu.popUpContextMenu(menu, with: event, for: owner ?? self)
        return true
    }

    /// A right-click in the middle of what can be seen of this view.
    func rightClickForVoiceOver() -> NSEvent? {
        window.flatMap {
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: convert(NSPoint(x: visibleRect.midX, y: visibleRect.midY), to: nil),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: $0.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
    }
}

#if DEBUG
#Preview("Context menu of all photos") {
    let model = PreviewFixtures.makeModel()
    model.selectAllItems(activating: nil)
    return Menu("Right-click") {
        MediaItemMenuItems(
            model: model, photos: model.photosInMenu(model.selection, areSelected: true, clicked: model.selectedItem),
            select: { model.selectItem($0) })
    }
    .padding(24)
}
#endif
