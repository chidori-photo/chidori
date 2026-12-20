import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

// Test-only fake: single-threaded use in tests; the real adapter uses GRDB's
// serialized DatabaseQueue and the future CatalogWriter actor.
final class FakeCatalog: CatalogStore, CatalogWriter, @unchecked Sendable {
    private var volumes: [VolumeIdentity: Volume] = [:]
    private var nextVolumeID: Int64 = 1
    private var storedFolders: [Int64: Folder] = [:]
    private var nextFolderID: Int64 = 2
    private var jobs: [Int64: IndexJob] = [:]
    private var nextJobID: Int64 = 1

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
        nil
    }

    func folder(id: Int64) throws -> Folder? {
        nil
    }

    func folders() throws -> [Folder] {
        storedFolders.values.sorted { $0.id < $1.id }
    }

    func mediaItems(inFolder folderID: Int64) throws -> [MediaItem] {
        []
    }

    func upsertFolder(
        volumeID: Int64,
        parentID: Int64?,
        path: RelativePath,
        indexState: IndexState
    ) throws -> Folder {
        throw CatalogError.storageFailure
    }

    func upsertMediaItems(_ drafts: [MediaItemDraft]) throws {
        throw CatalogError.storageFailure
    }

    func activeIndexJob() throws -> IndexJob? {
        let active = jobs.values.filter { $0.status != .completed }.sorted { $0.id < $1.id }
        guard active.count <= 1 else {
            throw CatalogError.invalidStoredData
        }
        return active.first
    }

    func applyIndexScopePlan(_ plan: IndexScopePlan, scope: IndexScope) throws -> IndexJob {
        try plan.validateForApplication()
        guard try activeIndexJob() == nil else {
            throw CatalogError.indexJobAlreadyActive
        }
        guard let root = storedFolders.values.first(where: { $0.parentID == nil }) else {
            throw CatalogError.rootFolderNotFound
        }
        let folders = storedFolders.values.sorted { $0.id < $1.id }
        try plan.validate(for: scope, rootID: root.id, folders: folders)

        var updated = storedFolders
        for change in plan.changes {
            guard let current = updated[change.folderID] else {
                throw CatalogError.folderNotFound(change.folderID)
            }
            guard current.indexState == change.from else {
                throw CatalogError.indexStateConflict(
                    folderID: change.folderID,
                    expected: change.from,
                    actual: current.indexState
                )
            }
            var folder = current
            try folder.transitionIndexState(to: change.to)
            updated[change.folderID] = folder
        }

        let job = IndexJob(id: nextJobID, rootID: root.id, scope: scope, status: .queued)
        nextJobID += 1
        storedFolders = updated
        jobs[job.id] = job
        return job
    }

    func startNextIndexJob() throws -> IndexJob? {
        guard let job = jobs.values
            .filter({ $0.status == .queued || $0.status == .interrupted })
            .sorted(by: { $0.id < $1.id })
            .first
        else {
            return nil
        }
        var updatedJob = job
        let folders = storedFolders.values.sorted { $0.id < $1.id }
        let covered = try job.scope.coveredFolderIDs(rootID: job.rootID, folders: folders)
        var updatedFolders = storedFolders
        for folder in folders
        where covered.contains(folder.id)
            && (folder.indexState == .stale || folder.indexState == .notIndexed) {
            var changed = folder
            try changed.transitionIndexState(to: .indexing)
            updatedFolders[folder.id] = changed
        }
        try updatedJob.transitionStatus(to: .running)
        storedFolders = updatedFolders
        jobs[job.id] = updatedJob
        return updatedJob
    }

    func interruptActiveIndexJob() throws -> IndexJob? {
        let running = jobs.values.filter { $0.status == .running }.sorted { $0.id < $1.id }
        guard running.count <= 1 else {
            throw CatalogError.invalidStoredData
        }
        guard let job = running.first else {
            return nil
        }
        let folders = storedFolders.values.sorted { $0.id < $1.id }
        let covered = try job.scope.coveredFolderIDs(rootID: job.rootID, folders: folders)
        var updatedFolders = storedFolders
        for folder in folders where covered.contains(folder.id) && folder.indexState == .indexing {
            var changed = folder
            try changed.transitionIndexState(to: .stale)
            updatedFolders[folder.id] = changed
        }
        var updatedJob = job
        try updatedJob.transitionStatus(to: .interrupted)
        storedFolders = updatedFolders
        jobs[job.id] = updatedJob
        return updatedJob
    }

    func completeActiveIndexJob() throws -> IndexJob? {
        let running = jobs.values.filter { $0.status == .running }.sorted { $0.id < $1.id }
        guard running.count <= 1 else {
            throw CatalogError.invalidStoredData
        }
        guard let job = running.first else {
            return nil
        }
        let folders = storedFolders.values.sorted { $0.id < $1.id }
        let covered = try job.scope.coveredFolderIDs(rootID: job.rootID, folders: folders)
        var states: [Int64: IndexState] = [:]
        for folder in folders {
            states[folder.id] = folder.indexState
        }
        guard covered.allSatisfy({ states[$0] == .indexed }) else {
            throw CatalogError.indexScopeIncomplete
        }
        var updatedJob = job
        try updatedJob.transitionStatus(to: .completed)
        jobs[job.id] = updatedJob
        return updatedJob
    }

    func markFolderIndexed(folderID: Int64) throws -> Folder {
        guard var folder = storedFolders[folderID] else {
            throw CatalogError.folderNotFound(folderID)
        }
        try folder.transitionIndexState(to: .indexed)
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

/// Test-only helper for adding folders directly to either catalog adapter.
protocol FolderTestSeeding {
    func seedFolder(parentID: Int64?, path: String, indexState: IndexState) throws -> Folder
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

extension CatalogDatabase: FolderTestSeeding {
    func seedFolder(parentID: Int64?, path: String, indexState: IndexState) throws -> Folder {
        let relative = try RelativePath(path)
        return try write { db in
            let volumeID: Int64
            if let parentID {
                guard let row = try Row.fetchOne(
                    db,
                    sql: "SELECT volume_id FROM folders WHERE id = ? LIMIT 1",
                    arguments: [parentID]
                ) else {
                    throw CatalogError.folderNotFound(parentID)
                }
                volumeID = row["volume_id"]
            } else {
                guard let id = try Int64.fetchOne(
                    db,
                    sql: "SELECT volume_id FROM folders WHERE parent_id IS NULL LIMIT 1"
                ) else {
                    throw CatalogError.rootFolderNotFound
                }
                volumeID = id
            }
            try db.execute(
                sql: """
                    INSERT INTO folders
                        (volume_id, parent_id, display_name, display_path, canonical_key, index_state)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    volumeID,
                    parentID,
                    relative.lastComponent,
                    relative.displayPath,
                    relative.canonicalKey,
                    indexState.rawValue,
                ]
            )
            return Folder(
                id: db.lastInsertedRowID,
                volumeID: volumeID,
                parentID: parentID,
                path: relative,
                indexState: indexState
            )
        }
    }
}

private func makeCommand(
    server: String = "NAS.LOCAL",
    share: String = "Photos",
    path: String = "Library"
) throws -> AddRootFolderCommand {
    let identity = try #require(VolumeIdentity(networkServer: server, share: share))
    let rootPath = try RelativePath(path)
    return AddRootFolderCommand(volumeIdentity: identity, rootPath: rootPath)
}

private func assertCatalogContract(_ catalog: any CatalogStore & CatalogWriter) throws {
    #expect(try catalog.rootFolder() == nil)
    let command = try makeCommand()
    #expect(try catalog.volume(matching: command.volumeIdentity) == nil)

    let root = try catalog.addRootFolder(command)
    #expect(root.id == 1)
    #expect(root.volumeID > 0)
    #expect(root.path == command.rootPath)
    #expect(root.indexState == .notIndexed)
    #expect(root.displayName == "Library")
    #expect(try catalog.rootFolder() == root)

    let volume = try #require(try catalog.volume(matching: command.volumeIdentity))
    #expect(volume.id == root.volumeID)
    #expect(volume.identity == command.volumeIdentity)

    let variant = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    #expect(try catalog.volume(matching: variant) == volume)

    let otherIdentity = try #require(VolumeIdentity(networkServer: "other.local", share: "Other"))
    #expect(throws: CatalogError.rootFolderAlreadyExists) {
        _ = try catalog.addRootFolder(
            AddRootFolderCommand(
                volumeIdentity: otherIdentity,
                rootPath: try RelativePath("Other")
            )
        )
    }
    #expect(try catalog.volume(matching: otherIdentity) == nil)
    #expect(try catalog.rootFolder() == root)
}

private func assertLocalVolumeContract(_ catalog: any CatalogStore & CatalogWriter) throws {
    let uuid = "A1B2C3D4-E5F6-4789-9ABC-DEF012345678"
    let identity = try #require(VolumeIdentity(localUUID: uuid))
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Shared"))
    )
    let volume = try #require(try catalog.volume(matching: identity))
    #expect(volume.id == root.volumeID)
    #expect(volume.identity.kind == .local)
    #expect(volume.identity.canonicalKey == uuid.lowercased())
}

@Test func fakeCatalogSatisfiesContract() throws {
    try assertCatalogContract(FakeCatalog())
}

@Test func grdbCatalogSatisfiesContract() throws {
    try assertCatalogContract(try CatalogDatabase(path: ":memory:"))
}

@Test func fakeCatalogLocalVolumeSatisfiesContract() throws {
    try assertLocalVolumeContract(FakeCatalog())
}

@Test func grdbCatalogLocalVolumeSatisfiesContract() throws {
    try assertLocalVolumeContract(try CatalogDatabase(path: ":memory:"))
}
