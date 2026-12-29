import GRDB
import Testing
import CatalogDefaults
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

// Test-only fake: single-threaded use in tests; the real adapter uses GRDB's
// serialized DatabaseQueue and the future CatalogWriter actor.

final class FakeCatalog: CatalogStore, CatalogWriter, @unchecked Sendable {
    var volumes: [VolumeIdentity: Volume] = [:]
    var nextVolumeID: Int64 = 1
    var storedFolders: [Int64: Folder] = [:]
    var nextFolderID: Int64 = 2
    var jobs: [Int64: IndexJob] = [:]
    var nextJobID: Int64 = 1
    var storedMediaItems: [Int64: MediaItem] = [:] {
        didSet {
            followedMissingIDs = followedMissingIDs.filter { storedMediaItems[$0]?.isMissing == true }
        }
    }
    /// The items that were missing when the last complete scheduled rescan ended, and still are.
    var followedMissingIDs: Set<Int64> = []
    var nextMediaItemID: Int64 = 1
    var storedKeywords: [Int64: Keyword] = [:]
    var nextKeywordID: Int64 = 1
    /// The IDs of the keywords that each item has, without empty sets.
    var itemKeywords: [Int64: Set<Int64>] = [:]
    var storedSmartCollections: [Int64: SmartCollection] = [:]
    var nextSmartCollectionID: Int64 = 1
    var storedCollectionFolders: [Int64: CollectionFolder] = [:]
    var nextCollectionFolderID: Int64 = 1
    /// How the names of folders are compared whose own name can't be read. Collections in the
    /// fake always have a readable one.
    var unreadableFolderNames: [Int64: String] = [:]
    var storedLabelNames = LabelNames()
    var matches = MatchHistory()
    var dueReads = DueReads()
    var lastRescanAt: [Int64: Int64] = [:]
    var lastCompleteRescanAt: [Int64: Int64] = [:]

    func rootFolder() throws -> RootFolder? {
        guard let root = storedFolders.values.first(where: { $0.parentID == nil }) else {
            return nil
        }
        return RootFolder(
            id: root.id,
            volumeID: root.volumeID,
            path: root.path,
            indexState: root.indexState
        )
    }

    func volume(matching identity: VolumeIdentity) throws -> Volume? {
        volumes[identity]
    }

    func volume(id: Int64) throws -> Volume? {
        volumes.values.first { $0.id == id }
    }

    func folder(id: Int64) throws -> Folder? {
        storedFolders[id]
    }

    func folders() throws -> [Folder] {
        storedFolders.values.sorted { $0.id < $1.id }
    }

    func folderIndexStateCounts() throws -> [IndexState: Int] {
        var counts: [IndexState: Int] = [:]
        for folder in storedFolders.values where !folder.isMissing {
            counts[folder.indexState, default: 0] += 1
        }
        return counts
    }

    func chosenFolderIndexStateCounts() throws -> [IndexState: Int] {
        var counts: [IndexState: Int] = [:]
        for folder in storedFolders.values where folder.isChosen && !folder.isMissing {
            counts[folder.indexState, default: 0] += 1
        }
        return counts
    }

    func mediaItems(inFolder folderID: Int64) throws -> [MediaItem] {
        storedMediaItems.values
            .filter { $0.folderID == folderID }
            .sorted { $0.id < $1.id }
    }
}
