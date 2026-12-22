import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// User-set folder ordering. Random order is in `AppModel+RandomOrder.swift`.
extension AppModel {
    enum SortActionError: Error, Equatable, Sendable {
        case folderNotFound
        case failed
        /// The open folder couldn't be shuffled in another way.
        case notShuffled
        /// A folder couldn't be opened, because it couldn't be shuffled.
        case folderNotShuffled
        /// The first folder after launch couldn't be shuffled.
        case shownByFilename
        case settingsNotOpened

        var userMessage: String {
            switch self {
            case .folderNotFound:
                return "This folder is no longer in the catalog. Refresh the library."
            case .failed:
                return "Couldn't change the folder order. Try again."
            case .notShuffled:
                return "Couldn't shuffle the photos, so the order didn't change. Try again, or choose other shuffle settings."
            case .folderNotShuffled:
                return "Couldn't shuffle that folder, so it wasn't opened. Try again, or choose another sort order first."
            case .shownByFilename:
                return "Couldn't shuffle this folder, so it is sorted by filename. Try again, or choose other shuffle settings."
            case .settingsNotOpened:
                return "Couldn't open the shuffle settings. Try again."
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
        guard order != requestedSortOrder else {
            // It may not be the saved one, if the first shuffle after launch was
            // canceled. A pending random order is saved once it is shown.
            if pendingOrder == nil {
                sortPreferenceStore.save(order)
            }
            sortError = nil
            return
        }
        guard let environment, let folderID = openFolderID else {
            folderSortOrder = order
            sortPreferenceStore.save(order)
            sortError = nil
            return
        }
        guard order != .random else {
            await showRandomOrder(of: folderID, settings: shuffleSettings)
            return
        }
        isUpdatingSort = true
        defer { isUpdatingSort = false }
        sortRevision += 1
        if pendingOrder != nil {
            // Only the latest choice counts.
            endPendingOrder()
            await environment.shuffle.sessions.cancel()
            if folderContents?.folder.id != folderID {
                // The folder isn't open yet, so it opens in this order.
                folderSortOrder = order
                sortPreferenceStore.save(order)
                await closeRandomOrder()
                await selectFolder(folderID)
                return
            }
            if order == folderSortOrder {
                // The view still shows this order.
                sortPreferenceStore.save(order)
                await closeRandomOrder()
                sortError = nil
                return
            }
        }
        let generation = selectionGeneration
        let revision = sortRevision
        // Labels set from here on may be missing in what is read.
        runningPageReads += 1
        defer { runningPageReads -= 1 }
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
            showFolderContents(withLabelsSetDuringLoad(contents))
            sortError = nil
            await closeRandomOrder()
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
}
