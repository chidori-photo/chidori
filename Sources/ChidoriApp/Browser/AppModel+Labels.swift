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
            folderRows = folderRows.map { row in
                row.folder.id == updated.id
                    ? LibraryFolderRow(folder: updated, depth: row.depth)
                    : row
            }
            if let contents = folderContents, contents.folder.id == updated.id {
                folderContents = FolderContents(
                    folder: updated,
                    snapshot: contents.snapshot,
                    items: contents.items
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
            if let updatedItem = updated.first,
               let contents = folderContents,
               contents.items.contains(where: { $0.id == updatedItem.id }) {
                let items = contents.items.map { item in
                    item.id == updatedItem.id ? updatedItem : item
                }
                folderContents = FolderContents(
                    folder: contents.folder,
                    snapshot: contents.snapshot,
                    items: items
                )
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

    /// Records a failure and advances the announcement token so repeating the
    /// same failure is announced again.
    private func setLabelError(_ error: LabelActionError) {
        labelError = error
        labelErrorSequence += 1
    }
}
