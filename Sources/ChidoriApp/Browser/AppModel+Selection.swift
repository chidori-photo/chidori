import Foundation
import ChidoriDomain
import ChidoriServices

/// The selected photos, which the grid and the filmstrip share.
extension AppModel {
    /// Selects only this item, or nothing.
    ///
    /// - Parameter isLater: As in `changeSelection`.
    func selectItem(_ itemID: Int64?, isLater: Bool = false) {
        changeSelection(isLater: isLater) { selection, _ in selection = MediaSelection(itemID) }
    }

    /// Selects the first item of the view. The filmstrip scrolls to it, and the grid to its
    /// start, also if that item is the active one already.
    func selectFirstItem() {
        if let first = openContents?.snapshot.itemIDs.first {
            selectItem(first)
            showStart()
        }
    }

    /// The same with the last item and the end of the grid.
    func selectLastItem() {
        if let last = openContents?.snapshot.itemIDs.last {
            selectItem(last)
            showEnd()
        }
    }

    /// Makes a selected item the active one, or selects only this one.
    func chooseItem(_ itemID: Int64) {
        keepsSelectedItems = selection.contains(itemID)
        defer { keepsSelectedItems = false }
        changeSelection(staysWithin: keepsSelectedItems) { selection, _ in selection.choose(itemID) }
    }

    func toggleItem(_ itemID: Int64) {
        changeSelection { $0.toggle(itemID, in: $1) }
    }

    func extendSelection(to itemID: Int64) {
        changeSelection { $0.extend(to: itemID, in: $1) }
    }

    /// Selects the whole view, including what isn't loaded.
    ///
    /// - Parameter candidate: Becomes the active item if there is none.
    func selectAllItems(activating candidate: Int64?) {
        changeSelection { $0.selectAll(in: $1, activating: candidate) }
    }

    /// Drops these from the selection because they stand for other photos now. In one step: each
    /// change of the selection goes through all of it.
    func deselectItems(_ itemIDs: Set<Int64>) {
        if !itemIDs.isDisjoint(with: selection.itemIDs) {
            changeSelection(byUser: false) { $0.remove(itemIDs, in: $1) }
        }
    }

    /// `change` gets the selection and all items of the view in their order.
    ///
    /// - Parameters:
    ///   - byUser: Does nothing then while another folder opens.
    ///   - isLater: Whether the user asked for it a while ago, as with Go to Folder. Until he sees the
    ///     result, a key can't be about it (`SeenSelection`).
    ///   - staysWithin: Whether the same photos stay selected, and only another one of them becomes active.
    func changeSelection(
        byUser: Bool = true, isLater: Bool = false, staysWithin: Bool = false,
        _ change: (inout MediaSelection, [Int64]) -> Void
    ) {
        guard !byUser || !isLeavingFolder else {
            return
        }
        let activeBefore = selection.activeID
        if byUser, !staysWithin {
            seenPhotos.goneOnCount += 1
        }
        seenPhotos.selection.isByUser = byUser && !isLater
        change(&selection, folderContents?.snapshot.itemIDs ?? [])
        seenPhotos.selection.isByUser = false
        if selection.activeID != activeBefore {
            placeChanges.noteActivePhoto(by: byUser ? .user : .app)
            // The new active item can be far out of view, where no cell loads it.
            if let activeID = selection.activeID {
                loadItemsIfNeeded(ids: [activeID])
            }
            // A message about the photo before stays. If it went away now, the photos
            // would move while the user clicks on one.
            //
            // A command from the menu of an unselected photo goes on if that is selected now.
            if byUser, mediaActionItem == nil || mediaActionItem?.id != selection.activeID {
                mediaActionRevision += 1
            }
        }
        recordBrowserStateChange()
    }

    /// Lets the selection follow a new list of items, for example after a rescan.
    /// Items that are gone leave it, unless another one took their place.
    ///
    /// An item that stays in the view can stand for another photo now, but only if its
    /// details are loaded did anybody see the first one. `showReadItems` notices that.
    func updateSelection(from oldOrder: [Int64]) {
        guard !selection.isEmpty, let order = folderContents?.snapshot.itemIDs else {
            return
        }
        // Not the whole selection: Swift copies a set when it changes while something
        // else still holds it, and this one can have a million IDs.
        let activeBefore = selection.activeID
        let others = withoutOtherPhotos(replacedItems.replacements())
        let gone = selectInstead(others) {
            selection.follow(from: oldOrder, to: order, replacements: others.mapValues(\.id))
        }
        if !gone.isEmpty {
            // Without details, a photo has no thumbnail either. So there is nothing to
            // drop of the others, which can be nearly all photos of the library.
            showReadItems([], removing: folderContents?.loadedItems.loadedIDs(among: gone) ?? [])
            if selection.activeID != activeBefore {
                placeChanges.noteActivePhoto(by: .app)
            }
            recordBrowserStateChange()
        }
        // Its details are shown even while it is out of view.
        if let activeID = selection.activeID {
            loadItemsIfNeeded(ids: [activeID])
        }
    }
}

extension AppModel {
    /// What VoiceOver says after another photo became active, or others were selected.
    /// In Loupe view that is the photo shown, once its details are there.
    var selectionAnnouncement: String? {
        if loupe != nil, !selection.isEmpty {
            return selectedItem.map { LoupeText.description(of: $0, labels: labelText) }
        }
        return SelectionText.announcement(selection, activeName: selectedItem?.displayName)
    }
}

/// What the window and VoiceOver say about the selection.
enum SelectionText {
    static func count(_ count: Int) -> String {
        "\(count.formatted()) selected"
    }

    static func count(_ count: Int, of total: Int) -> String {
        "\(count.formatted()) of \(total.formatted()) selected"
    }

    /// - Parameter activeName: The name of the active item, or nil while it loads.
    static func announcement(_ selection: MediaSelection, activeName: String?) -> String {
        guard !selection.isEmpty else {
            return "Nothing selected"
        }
        guard let activeName else {
            return count(selection.count)
        }
        return selection.count == 1
            ? "\(activeName) selected"
            : "\(count(selection.count)), \(activeName) is active"
    }
}
