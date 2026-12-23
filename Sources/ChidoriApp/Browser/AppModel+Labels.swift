import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// User-facing failures for color-label actions.
extension AppModel {
    enum LabelActionError: Error, Equatable, Sendable {
        case folderNotFound
        case itemMoved
        case failed

        var userMessage: String {
            switch self {
            case .folderNotFound:
                return "That folder is no longer in the catalog. Choose another folder."
            case .itemMoved:
                return "That photo or video has moved or changed. Select it again and set its color label once more."
            case .failed:
                return "Couldn't update the color label. Try again."
            }
        }
    }

    /// Sets or clears a folder's color label and updates the visible tree and
    /// the open folder. Catalog I/O runs off the main actor.
    func setFolderLabel(_ label: Label?, for folderID: Int64) async {
        guard !isUpdatingLabel, let environment else {
            return
        }
        isUpdatingLabel = true
        defer { isUpdatingLabel = false }
        do {
            let service = environment.setFolderColorLabel
            let updated = try await Task.detached(priority: .userInitiated) {
                try service.execute(folderID: folderID, label: label)
            }.value
            foldersLabeledDuringLoad[updated.id] = updated
            await changeFolderList { $0.settingColorLabel(updated.colorLabel, of: updated.id) }
            if let contents = folderContents, contents.folder.id == updated.id {
                folderContents = OpenFolderContents(
                    folder: updated,
                    snapshot: contents.snapshot,
                    loadedItems: contents.loadedItems
                )
            }
            labelError = nil
        } catch let error as CatalogError {
            switch error {
            case .folderNotFound:
                setLabelError(.folderNotFound)
            default:
                setLabelError(.failed)
            }
        } catch {
            setLabelError(.failed)
        }
    }

    /// Sets or clears the selected media item's color label and updates the
    /// loaded item model used by the grid and filmstrip.
    func setSelectedItemLabel(_ label: Label?) async {
        guard selectedItemID != nil, let environment, !isUpdatingLabel else {
            return
        }
        isUpdatingLabel = true
        defer { isUpdatingLabel = false }
        // The label is for the photo that the window shows, so its details go to
        // the catalog too. Without them, nobody saw a photo here.
        guard let shown = selectedItem else {
            await refuseLabel(for: nil, using: environment)
            return
        }
        do {
            let service = environment.setMediaItemColorLabels
            let updated = try await Task.detached(priority: .userInitiated) {
                try service.execute([shown], label: label)
            }.value
            if let updatedItem = updated.first {
                itemsLabeledDuringLoad[updatedItem.id] = updatedItem
                if folderContents?.loadedItems[updatedItem.id] != nil {
                    showReadItems([updatedItem])
                }
            }
            labelError = nil
        } catch let error as CatalogError {
            switch error {
            case .mediaItemMoved, .mediaItemNotFound:
                // Matching gave the item another place, or removed it because an
                // older item belongs to this photo.
                await refuseLabel(for: shown, using: environment)
            default:
                setLabelError(.failed)
            }
        } catch {
            setLabelError(.failed)
        }
    }

    /// Refuses a label because the window doesn't show the selected photo as it is
    /// now, and shows that. `shown` is what the window had, if anything.
    ///
    /// `isUpdatingLabel` stays set until the selected photo has been read again, so
    /// the next label is for what the window shows by then.
    private func refuseLabel(for shown: MediaItem?, using environment: AppEnvironment) async {
        await loadLibrary(using: environment, refreshing: .everything)
        await readSelectedItem(using: environment)
        // If the same item has another place and another file, matching found out that
        // it belongs to another photo. The next label mustn't go to that one.
        if let shown, let now = selectedItem, now.id == shown.id,
           now.path.canonicalKey != shown.path.canonicalKey,
           !KnownFile(now).isSameFile(size: shown.fileSize, modifiedAt: shown.modifiedAt) {
            selectItem(nil)
        }
        setLabelError(.itemMoved)
    }

    /// Returns contents that a library load read, with the color labels that
    /// were set since it started.
    ///
    /// Reading again instead, as `selectFolder` does, could go on for as long as
    /// the user keeps labeling photos. Only labels need this: everything else
    /// that changes in the catalog comes from a rescan or an index job, and
    /// those load the library again when they are done.
    func withLabelsSetDuringLoad(_ contents: FolderContents) -> FolderContents {
        guard !itemsLabeledDuringLoad.isEmpty || !foldersLabeledDuringLoad.isEmpty else {
            return contents
        }
        return FolderContents(
            folder: withLabelSetDuringLoad(contents.folder),
            snapshot: contents.snapshot,
            items: contents.items.map { item in
                guard let labeled = itemsLabeledDuringLoad[item.id] else {
                    return item
                }
                return item.withColorLabel(labeled.colorLabel)
            }
        )
    }

    func withLabelSetDuringLoad(_ folder: Folder) -> Folder {
        guard let labeled = foldersLabeledDuringLoad[folder.id] else {
            return folder
        }
        // `Folder` is a struct, so this changes a copy.
        var folder = folder
        folder.setColorLabel(labeled.colorLabel)
        return folder
    }

    /// Records a failure and advances the announcement token so repeating the
    /// same failure is announced again.
    private func setLabelError(_ error: LabelActionError) {
        labelError = error
        labelErrorSequence += 1
    }
}
