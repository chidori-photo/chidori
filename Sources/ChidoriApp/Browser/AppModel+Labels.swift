import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// User-facing failures for color-label actions.
extension AppModel {
    enum LabelActionError: Error, Equatable, Sendable {
        case folderNotFound
        case itemNotFound
        case failed

        var userMessage: String {
            switch self {
            case .folderNotFound:
                return "That folder is no longer in the catalog. Choose another folder."
            case .itemNotFound:
                return "That photo or video is no longer in the catalog."
            case .failed:
                return "Couldn't update the color label. Try again."
            }
        }
    }

    /// Sets or clears a folder's color label and updates the visible tree and
    /// folder header. Catalog I/O runs off the main actor.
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
            folderRows = folderRows.map { row in
                row.folder.id == updated.id
                    ? LibraryFolderRow(folder: updated, depth: row.depth)
                    : row
            }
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
        guard let itemID = selectedItemID, let environment else {
            return
        }
        guard !isUpdatingLabel else {
            return
        }
        isUpdatingLabel = true
        defer { isUpdatingLabel = false }
        do {
            let service = environment.setMediaItemColorLabels
            let updated = try await Task.detached(priority: .userInitiated) {
                try service.execute(ids: [itemID], label: label)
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
            case .mediaItemNotFound:
                setLabelError(.itemNotFound)
            default:
                setLabelError(.failed)
            }
        } catch {
            setLabelError(.failed)
        }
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

    /// The same for the rows of the folder tree.
    func withLabelsSetDuringLoad(_ rows: [LibraryFolderRow]) -> [LibraryFolderRow] {
        guard !foldersLabeledDuringLoad.isEmpty else {
            return rows
        }
        return rows.map {
            LibraryFolderRow(folder: withLabelSetDuringLoad($0.folder), depth: $0.depth)
        }
    }

    private func withLabelSetDuringLoad(_ folder: Folder) -> Folder {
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
