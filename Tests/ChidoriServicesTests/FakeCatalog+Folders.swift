import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

// Test-only fake: single-threaded use in tests; the real adapter uses GRDB's

extension FakeCatalog {
    func upsertFolder(
        volumeID: Int64,
        parentID: Int64?,
        path: RelativePath,
        indexState: IndexState
    ) throws -> Folder {
        if let existing = storedFolders.values.first(where: {
            $0.volumeID == volumeID && $0.path.canonicalKey == path.canonicalKey
        }) {
            guard existing.path.hasSameDisplaySpelling(as: path) else {
                throw CatalogError.pathCollision(
                    volumeID: volumeID,
                    canonicalKey: path.canonicalKey
                )
            }
            guard existing.parentID == parentID else {
                throw CatalogError.invalidFolder
            }
            // Existing discovery is idempotent and never resets index state.
            return existing
        }
        guard let parentID else {
            throw CatalogError.invalidFolder
        }
        guard let parent = storedFolders[parentID] else {
            throw CatalogError.folderNotFound(parentID)
        }
        guard parent.volumeID == volumeID,
              path.isDirectChild(of: parent.path) else {
            throw CatalogError.invalidFolder
        }
        let folder = Folder(
            id: nextFolderID,
            volumeID: volumeID,
            parentID: parentID,
            path: path,
            indexState: indexState
        )
        nextFolderID += 1
        storedFolders[folder.id] = folder
        return folder
    }

    func markFolderStale(folderID: Int64) throws -> Folder {
        guard var folder = storedFolders[folderID] else {
            throw CatalogError.folderNotFound(folderID)
        }
        try folder.transitionIndexState(to: .stale)
        storedFolders[folderID] = folder
        return folder
    }

    func addRootFolder(_ command: AddRootFolderCommand) throws -> RootFolder {
        if storedFolders.values.contains(where: { $0.parentID == nil }) {
            throw CatalogError.rootFolderAlreadyExists
        }
        let volume: Volume
        if let existing = volumes[command.volumeIdentity] {
            volume = existing
        } else {
            volume = Volume(id: nextVolumeID, identity: command.volumeIdentity)
            volumes[command.volumeIdentity] = volume
            nextVolumeID += 1
        }
        let root = Folder(
            id: 1,
            volumeID: volume.id,
            parentID: nil,
            path: command.rootPath,
            indexState: .notIndexed
        )
        storedFolders[root.id] = root
        return RootFolder(
            id: root.id,
            volumeID: root.volumeID,
            path: root.path,
            indexState: root.indexState
        )
    }
}

extension FakeCatalog: FolderTestSeeding {
    func seedFolder(parentID: Int64?, path: String, indexState: IndexState) throws -> Folder {
        let relative = try RelativePath(path)
        let volumeID: Int64
        if let parentID {
            guard let parent = storedFolders[parentID] else {
                throw CatalogError.folderNotFound(parentID)
            }
            volumeID = parent.volumeID
        } else {
            guard let root = storedFolders.values.first(where: { $0.parentID == nil }) else {
                throw CatalogError.rootFolderNotFound
            }
            volumeID = root.volumeID
        }
        let folder = Folder(
            id: nextFolderID,
            volumeID: volumeID,
            parentID: parentID,
            path: relative,
            indexState: indexState
        )
        nextFolderID += 1
        storedFolders[folder.id] = folder
        return folder
    }
}
