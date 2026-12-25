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
        otherName: String?,
        indexState: IndexState
    ) throws -> Folder {
        if var existing = storedFolders.values.first(where: {
            $0.volumeID == volumeID && $0.path.canonicalKey == path.canonicalKey
        }) {
            guard existing.parentID == parentID else {
                throw CatalogError.invalidFolder
            }
            if parentID != nil || !existing.path.hasSameDisplaySpelling(as: path) {
                try requireParent(id: parentID, of: path, volumeID: volumeID)
            }
            if !existing.isListed(as: path, otherName: otherName) {
                try existing.updateNames(path: path, otherName: otherName)
                storedFolders[existing.id] = existing
                try respellEverything(below: existing)
            }
            // Existing discovery is idempotent and never resets index state,
            // but an index job also indexes a folder that was only listed or
            // came back.
            let cameBack = existing.isMissing
            existing.markFound()
            if indexState == .indexing,
               cameBack || existing.indexState == .notIndexed,
               existing.failure == nil {
                try existing.transitionIndexState(to: .indexing)
            }
            storedFolders[existing.id] = existing
            return existing
        }
        let parent = try requireParent(id: parentID, of: path, volumeID: volumeID)
        let folder = Folder(
            id: nextFolderID,
            volumeID: volumeID,
            parentID: parentID,
            path: path,
            indexState: indexState,
            otherName: otherName,
            isChosen: parent.isChosen
        )
        nextFolderID += 1
        storedFolders[folder.id] = folder
        return folder
    }

    func addSubfolders(_ listed: [ListedSubfolder], to folderID: Int64) throws -> FolderWithSubfolders {
        guard var folder = storedFolders[folderID] else {
            throw CatalogError.folderNotFound(folderID)
        }
        try folder.markSubfoldersKnown()
        // Like the transaction of the real catalog: all of it or nothing.
        let foldersBefore = storedFolders
        let nextFolderIDBefore = nextFolderID
        do {
            storedFolders[folderID] = folder
            let known = try childFolders(parentID: folderID)
            for var child in known where child.indexState == .notIndexed {
                if try childFolders(parentID: child.id).allSatisfy(\.isMissing) {
                    child.forgetSubfolders()
                    storedFolders[child.id] = child
                }
            }
            let knownKeys = Set(known.map(\.path.canonicalKey))
            for subfolder in listed where !knownKeys.contains(subfolder.path.canonicalKey) {
                _ = try upsertFolder(
                    volumeID: folder.volumeID,
                    parentID: folderID,
                    path: subfolder.path,
                    otherName: subfolder.otherName,
                    indexState: .notIndexed
                )
            }
        } catch {
            storedFolders = foldersBefore
            nextFolderID = nextFolderIDBefore
            throw error
        }
        return FolderWithSubfolders(
            folder: folder,
            subfolders: try childFolders(parentID: folderID).filter { !$0.isMissing }
        )
    }

    @discardableResult
    private func requireParent(id: Int64?, of path: RelativePath, volumeID: Int64) throws -> Folder {
        guard let id else {
            throw CatalogError.invalidFolder
        }
        guard let parent = storedFolders[id] else {
            throw CatalogError.folderNotFound(id)
        }
        guard parent.volumeID == volumeID,
              path.isDirectChild(of: parent.path) else {
            throw CatalogError.invalidFolder
        }
        try parent.checkContentsCanBePresent()
        return parent
    }

    /// Rebuilds the paths of everything below `folder` from its own path.
    private func respellEverything(below folder: Folder) throws {
        for item in storedMediaItems.values where item.folderID == folder.id {
            storedMediaItems[item.id] = try item.copy(
                path: RelativePath(folder.path.displayPath + "/" + item.displayName)
            )
        }
        for var child in storedFolders.values where child.parentID == folder.id {
            try child.updateNames(
                path: RelativePath(folder.path.displayPath + "/" + child.displayName),
                otherName: child.otherName
            )
            storedFolders[child.id] = child
            try respellEverything(below: child)
        }
    }

    func markFolderMissing(folderID: Int64) throws -> Set<Int64> {
        guard let folder = storedFolders[folderID] else {
            throw CatalogError.folderNotFound(folderID)
        }
        let gone = storedFolders.values.filter { $0.id == folderID || $0.path.isInside(folder.path) }
        var updatedFolders = storedFolders
        for folder in gone {
            try updatedFolders[folder.id]?.markMissing(hasItems: hasItems(inFolder: folder.id))
        }
        let ids = Set(gone.map(\.id))
        try markMediaItemsMissing(ids: storedMediaItems.values.filter { ids.contains($0.folderID) }.map(\.id))
        storedFolders = updatedFolders
        return ids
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
