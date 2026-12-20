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

    func folders() throws -> [Folder] {
        storedFolders.values.sorted { $0.id < $1.id }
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

    func applyIndexScopePlan(_ plan: IndexScopePlan) throws {
        try plan.validateForApplication()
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
        storedFolders = updated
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
