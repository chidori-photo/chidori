import Foundation
import ChidoriDomain
import ChidoriServices

/// The selected photos, which the grid and the filmstrip share.
extension AppModel {
    /// Selects only this item, or nothing.
    func selectItem(_ itemID: Int64?) {
        changeSelection { selection, _ in selection = MediaSelection(itemID) }
    }

    /// Makes a selected item the active one, or selects only this one.
    func chooseItem(_ itemID: Int64) {
        changeSelection { selection, _ in selection.choose(itemID) }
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

    /// `change` gets the selection and all items of the view in their order.
    private func changeSelection(_ change: (inout MediaSelection, [Int64]) -> Void) {
        let activeBefore = selection.activeID
        change(&selection, folderContents?.snapshot.itemIDs ?? [])
        // The new active item can be far out of view, where no cell loads it.
        if let activeID = selection.activeID, activeID != activeBefore {
            loadItemsIfNeeded(ids: [activeID])
        }
        // A message about the photo before stays. If it went away now, the photos
        // would move while the user clicks on one.
        mediaActionRevision += 1
        recordBrowserStateChange()
    }

    /// Lets the selection follow a new list of items, for example after a rescan.
    /// Items that are gone leave it, unless another one took their place. So do
    /// items that stand for another photo now, whether their details are loaded or
    /// not. With photos of subfolders, both of a swapped pair can be in the view.
    func updateSelection(from oldOrder: [Int64]) {
        guard !selection.isEmpty, let order = folderContents?.snapshot.itemIDs else {
            return
        }
        let before = selection
        // If both of a pair are selected, both photos still are.
        let swapped = swappedItemIDs.filter { itemID in
            selection.contains(itemID) && selectionReplacements[itemID].map(selection.contains) != true
        }
        let gone = selection.follow(from: oldOrder, to: order, replacements: selectionReplacements)
        selection.remove(swapped, in: order)
        swappedItemIDs.removeAll()
        // What isn't selected anymore can't be replaced later.
        selectionReplacements = selectionReplacements.filter { selection.contains($0.key) }
        if selection != before {
            showReadItems([], removing: gone)
            mediaActionRevision += 1
            recordBrowserStateChange()
        }
        // Its details are shown even while it is out of view.
        if let activeID = selection.activeID {
            loadItemsIfNeeded(ids: [activeID])
        }
    }
}

/// What the window and VoiceOver say about the selection.
enum SelectionText {
    static func count(_ count: Int) -> String {
        "\(count.formatted()) selected"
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
