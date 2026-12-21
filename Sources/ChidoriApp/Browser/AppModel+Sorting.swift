import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// User-set folder ordering and reshuffle actions.
extension AppModel {
    enum SortActionError: Error, Equatable, Sendable {
        case folderNotFound
        case failed

        var userMessage: String {
            switch self {
            case .folderNotFound:
                return "This folder is no longer in the catalog. Refresh the library."
            case .failed:
                return "Couldn't change the folder order. Try again."
            }
        }
    }

    /// Changes the folder sort order, reloads the selected folder's snapshot
    /// off the main actor and persists the choice.
    ///
    /// The selection stays on the same item ID when it is still present.
    func setFolderSortOrder(_ order: FolderSortOrder) async {
        guard !isUpdatingSort else {
            return
        }
        guard order != folderSortOrder else {
            sortError = nil
            return
        }
        guard let environment else {
            folderSortOrder = order
            sortPreferenceStore.save(order)
            sortError = nil
            return
        }
        guard let folderID = selectedFolderID ?? folderContents?.folder.id else {
            folderSortOrder = order
            sortPreferenceStore.save(order)
            sortError = nil
            return
        }
        isUpdatingSort = true
        defer { isUpdatingSort = false }
        sortRevision += 1
        let generation = selectionGeneration
        let revision = sortRevision
        do {
            let contents = try await Task.detached(priority: .userInitiated) {
                try environment.getFolderContentsPage.execute(
                    folderID: folderID,
                    sortOrder: order
                )
            }.value
            guard generation == selectionGeneration,
                  revision == sortRevision,
                  folderContents?.folder.id == folderID else {
                return
            }
            sortRevision += 1
            folderSortOrder = order
            sortPreferenceStore.save(order)
            applySortedContents(contents)
            sortError = nil
        } catch {
            guard generation == selectionGeneration else {
                return
            }
            if let catalogError = error as? CatalogError,
               case .folderNotFound = catalogError {
                sortError = .folderNotFound
            } else {
                sortError = .failed
            }
        }
    }

    /// Assigns fresh random keys to the selected folder's items and shows the
    /// folder in random order.
    func reshuffleCurrentFolder() async {
        guard !isUpdatingSort, let environment else {
            return
        }
        guard let folderID = selectedFolderID ?? folderContents?.folder.id else {
            return
        }
        isUpdatingSort = true
        defer { isUpdatingSort = false }
        sortRevision += 1
        let generation = selectionGeneration
        let revision = sortRevision
        let seed = reshuffleSeedProvider()
        do {
            let contents = try await Task.detached(priority: .userInitiated) {
                _ = try environment.reshuffleFolderOrder.execute(
                    folderID: folderID,
                    seed: seed
                )
                return try environment.getFolderContentsPage.execute(
                    folderID: folderID,
                    sortOrder: .random
                )
            }.value
            guard generation == selectionGeneration,
                  revision == sortRevision,
                  folderContents?.folder.id == folderID else {
                return
            }
            sortRevision += 1
            folderSortOrder = .random
            sortPreferenceStore.save(.random)
            applySortedContents(contents)
            sortError = nil
        } catch {
            guard generation == selectionGeneration else {
                return
            }
            if let catalogError = error as? CatalogError,
               case .folderNotFound = catalogError {
                sortError = .folderNotFound
            } else {
                sortError = .failed
            }
        }
    }

    private func applySortedContents(_ contents: FolderContents) {
        let nextContents = preservingLoadedPages(in: contents)
        setFolderContents(nextContents)
        if let selectedItemID,
           !nextContents.snapshot.itemIDs.contains(selectedItemID) {
            self.selectedItemID = nil
        }
    }
}
