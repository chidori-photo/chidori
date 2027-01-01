// Covers what counts in features/labeling/move-a-folder.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

@Test func aCatalogFindsWhatStandsInTheWayOfAMove() async throws {
    let catalog = try CatalogDatabase(path: contractCatalogPath())
    let root = try catalog.addRootFolder(AddRootFolderCommand(
        volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
        rootPath: try RelativePath("Library")
    ))
    func seed(_ path: String, in parentID: Int64, _ state: IndexState = .indexed) throws -> Folder {
        try catalog.seedFolder(parentID: parentID, path: "Library/" + path, indexState: state)
    }
    let trip = try seed("Trip", in: root.id)
    let rome = try seed("Trip/Rome", in: trip.id)
    let other = try seed("Other", in: root.id)
    for folder in [trip, rome, other] { _ = try catalog.recordFolderCheck(folderID: folder.id, checkedAt: 5_000, listedModifiedAt: nil) }
    func add(
        _ name: String, in folder: Folder, size: Int64, _ hash: Character?, modified: Int64 = 1_000,
        isNew: Bool = false
    ) throws -> Int64 {
        let path = try RelativePath("\(folder.path.displayPath)/\(name)")
        try catalog.upsertMediaItems([MediaItemDraft(
            volumeID: folder.volumeID, folderID: folder.id, kind: .photo, path: path,
            metadata: .photo(try PhotoMetadata()), fileSize: size, modifiedAt: modified, dateAdded: 1,
            contentFingerprint: hash.map { try fingerprint($0, size: size) }, isProvisional: isNew)])
        return try #require(try catalog.mediaItems(inFolder: folder.id).first { $0.path == path }).id
    }
    func readiness(_ folder: Int64, failures: ReadFailures = ReadFailures()) async throws -> MoveReadiness {
        try await catalog.moveReadiness(ofFolder: folder, at: 6_000, failures: failures)
    }
    func label(_ ids: Int64...) throws {
        for id in ids { _ = try catalog.setMediaItemColorLabel(itemID: id, label: .red) }
        catalog.endDueReads(of: Set(ids))
    }

    let alone = try add("alone.jpg", in: trip, size: 10, "a")
    let plain = try add("plain.jpg", in: rome, size: 11, "b")
    #expect(try await readiness(trip.id).photoCount == 0)
    try label(alone, plain)
    var result = try await readiness(trip.id)
    #expect(result.isSafe && result.photoCount == 2 && result.lastCheckedAt == 5_000)
    #expect(!result.isLibraryIndexed)
    #expect(try await readiness(rome.id).photoCount == 1)
    #expect(try await readiness(other.id).photoCount == 0)
    #expect(try await readiness(999).photoCount == 0)

    // Other was listed long ago, but the last check of all folders saw that it hasn't changed.
    let threeDays: Int64 = 3 * 86_400_000
    func isOtherKnown(listedModifiedAt: Int64?) async throws -> Bool {
        _ = try catalog.recordFolderCheck(folderID: other.id, checkedAt: 5_000, listedModifiedAt: listedModifiedAt)
        return try await catalog.moveReadiness(ofFolder: trip.id, at: threeDays, failures: ReadFailures())
            .folders[.otherUnchecked] == nil
    }
    #expect(try await !isOtherKnown(listedModifiedAt: 4_000), "no check has ended yet")
    try catalog.recordScheduledRescan(volumeID: root.volumeID, at: threeDays - 1, isComplete: false)
    #expect(try await isOtherKnown(listedModifiedAt: 4_000))
    #expect(try await !isOtherKnown(listedModifiedAt: nil))

    let unread = try add("unread.jpg", in: other, size: 10, nil)
    #expect(try await readiness(trip.id).photos == [.possibleCopy: 1])
    #expect(try await readiness(trip.id, failures: ReadFailures(photos: [unread: .timedOut])).photos == [.unreadablePossibleCopy: 1])
    _ = try add("new copy.jpg", in: other, size: 11, "b", isNew: true)
    let unreadLabeled = try add("c.jpg", in: rome, size: 12, nil)
    try label(unreadLabeled)
    result = try await readiness(trip.id)
    #expect(result.photoCount == 3 && result.photos == [.possibleCopy: 1, .newCopy: 1, .unread: 1])

    try catalog.markMediaItemsMissing(ids: [unread, try add("gone.jpg", in: other, size: 11, "b")])
    #expect(try await readiness(rome.id).photos[.missingCopy] == 1)
    _ = try add("copy.jpg", in: trip, size: 11, "b")
    #expect(try await readiness(trip.id).photos[.copyInside] == 1)
    #expect(try await readiness(rome.id).photos[.copyInside] == nil)

    // Its first label is for the file, which wasn't read since.
    let first = try add("first.jpg", in: rome, size: 13, "d")
    #expect(try await readiness(rome.id).photos[.unread] == 1)
    _ = try catalog.setMediaItemColorLabel(itemID: first, label: .blue)
    #expect(try await readiness(rome.id).photos[.unread] == 2)
    // If it goes missing before that, it stands for the photo that it had.
    let copy = try add("first.jpg", in: other, size: 13, "d", modified: 9_000)
    try label(copy)
    #expect(try await readiness(other.id).photos == [.possibleCopy: 1])
    try catalog.markMediaItemsMissing(ids: [first])
    #expect(try await readiness(other.id).photos == [.missingCopy: 1])
}

@Test func aCatalogFindsLabeledFoldersWithNothingToCompare() async throws {
    let catalog = try CatalogDatabase(path: contractCatalogPath())
    let root = try catalog.addRootFolder(AddRootFolderCommand(
        volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
        rootPath: try RelativePath("Library")
    ))
    let trip = try catalog.seedFolder(parentID: root.id, path: "Library/Trip", indexState: .indexed)
    let rome = try catalog.seedFolder(parentID: trip.id, path: "Library/Trip/Rome", indexState: .indexed)
    for folder in [trip, rome] {
        _ = try catalog.recordFolderCheck(folderID: folder.id, checkedAt: 5_000, listedModifiedAt: nil)
    }
    _ = try catalog.setFolderColorLabel(folderID: trip.id, label: .red)
    func add(_ name: String, size: Int64) throws -> Int64 {
        let path = try RelativePath("Library/Trip/Rome/" + name)
        try catalog.upsertMediaItems([MediaItemDraft(
            volumeID: rome.volumeID, folderID: rome.id, kind: .photo, path: path, metadata: .photo(try PhotoMetadata()),
            fileSize: size, modifiedAt: 1_000, dateAdded: 1)])
        return try #require(try catalog.mediaItems(inFolder: rome.id).first { $0.path == path }).id
    }
    func unrecognized() async throws -> Int {
        try await catalog.moveReadiness(ofFolder: trip.id, at: 6_000, failures: ReadFailures()).unrecognizedFolderCount
    }
    #expect(try await unrecognized() == 1)
    _ = try add("empty.jpg", size: 0)
    #expect(try await unrecognized() == 1)
    let photo = try add("a.jpg", size: 10)
    #expect(try await unrecognized() == 0)
    try catalog.markMediaItemsMissing(ids: [photo])
    #expect(try await unrecognized() == 1)
}

@Test func aCatalogFindsTheSmartCollectionsThatAMoveConcerns() async throws {
    let catalog = try CatalogDatabase(path: contractCatalogPath())
    let root = try catalog.addRootFolder(AddRootFolderCommand(
        volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
        rootPath: try RelativePath("Library")
    ))
    let trip = try catalog.seedFolder(parentID: root.id, path: "Library/Trip", indexState: .indexed)
    let cafe = try catalog.seedFolder(parentID: trip.id, path: "Library/Trip/Café", indexState: .indexed)
    let other = try catalog.seedFolder(parentID: root.id, path: "Library/Other", indexState: .indexed)
    func add(_ name: String, _ rule: CollectionRule) throws {
        _ = try catalog.createSmartCollection(named: CollectionName(name), rules: RuleTree(rule), inFolder: nil)
    }
    try add("Trip", .folder(trip.id, includesSubfolders: true))
    try add("Cafe", .any([.not(.folder(cafe.id, includesSubfolders: false)), .rejected]))
    try add("Other", .folder(other.id, includesSubfolders: true))
    try add("All", .folder(root.id, includesSubfolders: true))
    try add("By name", .all([.pathContains(try #require(PathText("/CAFÉ/"))), .noKeyword]))
    // The name of the root folder is no part of what a rule looks at.
    try add("Library", .pathContains(try #require(PathText("Library"))))
    func names(_ folderID: Int64) async throws -> [String] {
        try await catalog.moveReadiness(ofFolder: folderID, at: 6_000, failures: ReadFailures())
            .collectionNames.map(\.text)
    }
    #expect(try await names(trip.id) == ["Cafe", "Trip"])
    #expect(try await names(cafe.id) == ["By name", "Cafe"])
    #expect(try await names(other.id) == ["Other"])
    #expect(try await names(root.id) == ["Cafe", "Other", "Trip"])
}
