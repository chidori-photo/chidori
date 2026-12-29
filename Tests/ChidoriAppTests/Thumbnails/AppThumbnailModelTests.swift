import AppKit
import Foundation
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices
@testable import ChidoriApp

// Steps for features/thumbnails/thumbnail-app-integration.feature. The tests of
// changed files belong to features/browsing/folder-refresh.feature.

@MainActor
@Test func appModelLoadsThumbnailsForVisibleItemsAndSkipsUnsupported() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            FileEntry(name: "notes.xyz", kind: .regularFile, fileSize: 50, modifiedAt: 1_000),
        ],
    ])
    let generator = FakeThumbnailGenerator()
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        thumbnailGenerator: generator
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexSubtrees.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos")),
    ])
    _ = try await environment.indexer.runNextJob()
    let folder = try #require(
        try environment.catalogStore.folders().first { $0.path.displayPath == "Library/Photos" }
    )
    let model = AppModel(openEnvironment: { environment })
    await model.start()
    await model.selectFolder(folder.id)
    let items = try #require(model.folderContents?.items)
    let photo = try #require(items.first { $0.kind == .photo })
    let unsupported = try #require(items.first { $0.kind == .unsupported })

    model.requestThumbnail(for: photo, priority: .visible)
    await waitUntil {
        if case .loaded = model.thumbnails[photo.id] {
            return true
        }
        return false
    }
    guard case .loaded(let thumbnail) = model.thumbnails[photo.id] else {
        Issue.record("expected loaded thumbnail")
        return
    }
    #expect(thumbnail.photo.pixels == FakeThumbnailDecoder.pixels(of: generator.thumbnailJPEGTestData))
    #expect(generator.requestedPaths == ["/Volumes/Test/Library/Photos/a.jpg"])

    model.requestThumbnail(for: photo, priority: .visible)
    #expect(generator.callCount == 1)

    model.requestThumbnail(for: unsupported, priority: .visible)
    #expect(model.thumbnails[unsupported.id] == .unavailable)
    #expect(generator.callCount == 1)

    let missing = try MediaItem(
        id: 999_999,
        volumeID: photo.volumeID,
        folderID: photo.folderID,
        kind: .photo,
        path: try RelativePath("Library/Photos/missing.jpg"),
        metadata: photo.metadata,
        fileSize: 100,
        modifiedAt: 1_000,
        dateAdded: 1_000,
        contentFingerprint: nil,
        isMissing: true
    )
    model.requestThumbnail(for: missing, priority: .visible)
    // It isn't in the cache either.
    await waitUntil { model.thumbnails[missing.id] != .loading }
    #expect(model.thumbnails[missing.id] == .unavailable)
    #expect(generator.callCount == 1)
}

@MainActor
@Test func appModelClearsThumbnailStateWhenFolderSelectionChanges() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library/A": [
            FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
        "/Volumes/Test/Library/B": [
            FileEntry(name: "b.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let generator = FakeThumbnailGenerator()
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        thumbnailGenerator: generator
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexSubtrees.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/A")),
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/B")),
    ])
    _ = try await environment.indexer.runNextJob()
    let folders = try environment.catalogStore.folders()
    let folderA = try #require(folders.first { $0.path.displayPath == "Library/A" })
    let folderB = try #require(folders.first { $0.path.displayPath == "Library/B" })
    let model = AppModel(openEnvironment: { environment })
    await model.start()
    await model.selectFolder(folderA.id)
    let item = try #require(model.folderContents?.items.first)
    model.requestThumbnail(for: item)
    await waitUntil {
        if case .loaded = model.thumbnails[item.id] {
            return true
        }
        return false
    }
    #expect(model.thumbnails[item.id] != nil)
    model.selectItem(item.id)
    #expect(model.selectedItemID == item.id)

    // A forced refresh keeps unchanged thumbnails and selection.
    await model.refreshLibrary()
    #expect(model.thumbnails[item.id] != nil)
    #expect(model.selectedItemID == item.id)

    // A failed selection restores the previous folder and keeps its thumbnails.
    await model.selectFolder(999_999)
    #expect(model.browserError == .folderNotFound)
    #expect(model.selectedFolderID == folderA.id)
    #expect(model.thumbnails[item.id] != nil)

    await model.selectFolder(folderB.id)
    #expect(model.selectedFolderID == folderB.id)
    #expect(model.thumbnails.states.isEmpty)
    #expect(model.selectedItemID == nil)
}

@MainActor
@Test func appModelBoundsLoadedThumbnailMemoryWithLRU() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            FileEntry(name: "b.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            FileEntry(name: "c.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let generator = FakeThumbnailGenerator()
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        thumbnailGenerator: generator
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexSubtrees.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos")),
    ])
    _ = try await environment.indexer.runNextJob()
    let folder = try #require(
        try environment.catalogStore.folders().first { $0.path.displayPath == "Library/Photos" }
    )
    // Each test JPEG has 7 bytes, and `FakeThumbnailDecoder` makes 28 bytes of them. So this
    // limit keeps only the two newest.
    let model = AppModel(
        openEnvironment: { environment },
        thumbnailMemoryByteLimit: 56,
        thumbnailMemoryCountLimit: 10
    )
    await model.start()
    await model.selectFolder(folder.id)
    let items = try #require(model.folderContents?.items)
    #expect(items.count == 3)

    for item in items {
        model.requestThumbnail(for: item)
        await waitUntil {
            if case .loaded = model.thumbnails[item.id] {
                return true
            }
            return false
        }
    }
    #expect(model.thumbnails[items[0].id] == nil)
    #expect(model.thumbnails[items[1].id] != nil)
    #expect(model.thumbnails[items[2].id] != nil)

    model.requestThumbnail(for: items[0])
    await waitUntil {
        if case .loaded = model.thumbnails[items[0].id] {
            return true
        }
        return false
    }
    #expect(model.thumbnails[items[0].id] != nil)
    #expect(model.thumbnails[items[1].id] == nil)
}

@MainActor
@Test func appModelTracksMultipleThumbnailOwnersAndCancelsRetiredWaiters() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let generator = GatedThumbnailGenerator()
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        thumbnailGenerator: generator
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexSubtrees.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos")),
    ])
    _ = try await environment.indexer.runNextJob()
    let folder = try #require(
        try environment.catalogStore.folders().first { $0.path.displayPath == "Library/Photos" }
    )
    let model = AppModel(openEnvironment: { environment })
    await model.start()
    await model.selectFolder(folder.id)
    let item = try #require(model.folderContents?.items.first)
    let gridOwner = UUID()
    let filmstripOwner = UUID()

    model.requestThumbnail(for: item, priority: .visible, owner: gridOwner)
    await generator.waitUntilStarted("/Volumes/Test/Library/Photos/a.jpg")
    model.requestThumbnail(for: item, priority: .visible, owner: filmstripOwner)
    model.thumbnails.cancelRequest(for: item.id, priority: .visible, owner: filmstripOwner)
    #expect(model.thumbnails[item.id] == .loading)

    // Upgrading the same owner from prefetch to visible retires the old
    // waiter; clearing cancels both the active and retired waiters.
    model.requestThumbnail(for: item, priority: .prefetch, owner: gridOwner)
    model.thumbnails.cancelRequest(for: item.id, priority: .visible, owner: gridOwner)
    #expect(model.thumbnails[item.id] == nil)
    await waitUntil { generator.cancelledCount == 1 }
    generator.gate.open()
    #expect(generator.callCount == 1)
}

/// Asks for a visible thumbnail while a prefetch of it is running, and returns
/// once the thumbnail service has got the new request.
@MainActor
private func upgradeToVisible(
    _ item: MediaItem, in model: AppModel, _ environment: AppEnvironment
) async {
    let before = model.thumbnails.requests.running[item.id]?.generation
    model.requestThumbnail(for: item, priority: .visible)
    // The model notes the new request right before it calls the service. The service
    // is an actor, so it answers this question after that call.
    await waitUntil {
        guard let request = model.thumbnails.requests.running[item.id] else { return false }
        return request.generation != before && request.sentModifiedAt != nil
    }
    _ = await environment.thumbnailService.currentBudget
}

@MainActor
@Test func appModelInvalidatesOnlyChangedItemsAfterRescan() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            FileEntry(name: "b.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let generator = FakeThumbnailGenerator()
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        thumbnailGenerator: generator
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexSubtrees.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos")),
    ])
    _ = try await environment.indexer.runNextJob()
    let folder = try #require(
        try environment.catalogStore.folders().first { $0.path.displayPath == "Library/Photos" }
    )
    let model = AppModel(openEnvironment: { environment })
    await model.start()
    await model.selectFolder(folder.id)
    let items = try #require(model.folderContents?.items)
    for item in items {
        model.requestThumbnail(for: item)
        await waitUntil {
            if case .loaded = model.thumbnails[item.id] {
                return true
            }
            return false
        }
    }
    model.selectItem(items[0].id)

    let changed = try MediaItem(
        id: items[0].id,
        volumeID: items[0].volumeID,
        folderID: items[0].folderID,
        kind: items[0].kind,
        path: items[0].path,
        metadata: items[0].metadata,
        fileSize: items[0].fileSize,
        modifiedAt: items[0].modifiedAt + 1,
        dateAdded: items[0].dateAdded,
        contentFingerprint: nil
    )
    model.showReadItems([changed, items[1]])
    #expect(model.thumbnails[items[0].id] == nil)
    #expect(model.thumbnails[items[1].id] != nil)
    #expect(model.selectedItemID == items[0].id)
}

@MainActor
@Test func cancellingAfterVisibleUpgradeCancelsActiveAndRetiredWaiters() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let generator = GatedThumbnailGenerator()
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        thumbnailGenerator: generator
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexSubtrees.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos")),
    ])
    _ = try await environment.indexer.runNextJob()
    let folder = try #require(
        try environment.catalogStore.folders().first { $0.path.displayPath == "Library/Photos" }
    )
    let model = AppModel(openEnvironment: { environment })
    await model.start()
    await model.selectFolder(folder.id)
    let item = try #require(model.folderContents?.items.first)

    model.requestThumbnail(for: item, priority: .prefetch)
    await generator.waitUntilStarted("/Volumes/Test/Library/Photos/a.jpg")
    await upgradeToVisible(item, in: model, environment)
    #expect(generator.cancelledCount == 0)
    model.thumbnails.cancelRequest(for: item.id, priority: .visible)
    #expect(model.thumbnails[item.id] == nil)
    // The service cancels the generator once neither request is left.
    await waitUntil { generator.cancelledCount == 1 }
    generator.gate.open()
    #expect(generator.callCount == 1)
}

/// Loading ahead goes on for the other view, and holds nothing up.
@MainActor
@Test func indexingMakesWayOnlyWhileAViewShowsThePhoto() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library": [
            FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let generator = GatedThumbnailGenerator()
    defer { generator.gate.open() }
    let userWaits = UserWaits { _ in }
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem, userWaits: userWaits, thumbnailGenerator: generator
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexScope.execute(.everything)
    _ = try await environment.indexer.runNextJob()
    let root = try #require(try environment.catalogStore.rootFolder())
    let item = try #require(try environment.catalogStore.mediaItems(inFolder: root.id).first)
    let model = AppModel(openEnvironment: { environment })
    await model.start()

    let (grid, filmstrip) = (UUID(), UUID())
    model.requestThumbnail(for: item, priority: .visible, owner: grid)
    model.requestThumbnail(for: item, priority: .prefetch, owner: filmstrip)
    await generator.waitUntilStarted("/Volumes/Test/Library/a.jpg")
    #expect(userWaits.isWaiting)
    model.thumbnails.cancelRequest(for: item.id, priority: .visible, owner: grid)
    #expect(!userWaits.isWaiting)
    model.requestThumbnail(for: item, priority: .visible, owner: grid)
    #expect(userWaits.isWaiting)
    generator.gate.open()
    await waitUntil { model.thumbnails.requests.running.isEmpty }
    #expect(!userWaits.isWaiting)
}

@MainActor
@Test func visibleUpgradeJoinsPrefetchJobWithoutRestarting() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let generator = GatedThumbnailGenerator()
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        thumbnailGenerator: generator
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexSubtrees.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos")),
    ])
    _ = try await environment.indexer.runNextJob()
    let folder = try #require(
        try environment.catalogStore.folders().first { $0.path.displayPath == "Library/Photos" }
    )
    let model = AppModel(openEnvironment: { environment })
    await model.start()
    await model.selectFolder(folder.id)
    let item = try #require(model.folderContents?.items.first)

    model.requestThumbnail(for: item, priority: .prefetch)
    await generator.waitUntilStarted("/Volumes/Test/Library/Photos/a.jpg")
    await upgradeToVisible(item, in: model, environment)
    #expect(generator.callCount == 1)
    generator.gate.open()
    await waitUntil {
        if case .loaded = model.thumbnails[item.id] {
            return true
        }
        return false
    }
    #expect(generator.callCount == 1)
}

@MainActor
@Test func appModelRecoversThumbnailsAfterRemountAndRefresh() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let resolver = FakeMountResolver(path: "/Volumes/Test")
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let generator = FakeThumbnailGenerator()
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        mountResolver: resolver,
        thumbnailGenerator: generator
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexSubtrees.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos")),
    ])
    _ = try await environment.indexer.runNextJob()
    let folder = try #require(
        try environment.catalogStore.folders().first { $0.path.displayPath == "Library/Photos" }
    )
    let model = AppModel(openEnvironment: { environment })
    await model.start()
    await model.selectFolder(folder.id)
    let item = try #require(model.folderContents?.items.first)

    resolver.setPath(nil)
    model.requestThumbnail(for: item)
    await waitUntil { model.thumbnails[item.id] == .unavailable }
    #expect(model.thumbnails[item.id] == .unavailable)
    #expect(generator.callCount == 0)

    resolver.setPath("/Volumes/Test")
    await model.refreshLibrary()
    #expect(model.thumbnails.states.isEmpty)
    model.requestThumbnail(for: item)
    await waitUntil {
        if case .loaded = model.thumbnails[item.id] {
            return true
        }
        return false
    }
    #expect(generator.callCount == 1)
}

@MainActor
@Test func appModelRecoversGeneratorFailureAfterRefresh() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let generator = FakeThumbnailGenerator()
    generator.setFailure(ImageDecodingError.unreadable)
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        thumbnailGenerator: generator
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexSubtrees.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos")),
    ])
    _ = try await environment.indexer.runNextJob()
    let folder = try #require(
        try environment.catalogStore.folders().first { $0.path.displayPath == "Library/Photos" }
    )
    let model = AppModel(openEnvironment: { environment })
    await model.start()
    await model.selectFolder(folder.id)
    let item = try #require(model.folderContents?.items.first)

    model.requestThumbnail(for: item)
    await waitUntil { model.thumbnails[item.id] == .unavailable }
    #expect(model.thumbnails[item.id] == .unavailable)

    generator.setFailure(nil)
    await model.refreshLibrary()
    #expect(model.thumbnails.states.isEmpty)
    model.requestThumbnail(for: item)
    await waitUntil {
        if case .loaded = model.thumbnails[item.id] {
            return true
        }
        return false
    }
    #expect(generator.callCount == 2)
}

private func catalogedPhoto(
    path: String = "Library/a.jpg",
    kind: MediaKind = .photo,
    fileSize: Int64 = 100,
    modifiedAt: Int64 = 1_000,
    isMissing: Bool = false,
    isProvisional: Bool = false,
    fingerprint: ContentFingerprint? = nil,
    label: Label? = nil
) throws -> MediaItem {
    try MediaItem(
        id: 1,
        volumeID: 1,
        folderID: 1,
        kind: kind,
        path: try RelativePath(path),
        metadata: kind == .photo ? .photo(try PhotoMetadata(captureDate: 1)) : .unsupported,
        fileSize: fileSize,
        modifiedAt: modifiedAt,
        dateAdded: 1_000,
        contentFingerprint: fingerprint,
        isMissing: isMissing,
        isProvisional: isProvisional,
        colorLabel: label
    )
}

@MainActor
@Test func onlyChangesToTheFileItselfReplaceAThumbnail() throws {
    let before = try catalogedPhoto()
    let model = AppModel(openEnvironment: { throw AppStartupError.unexpected })
    model.setFolderContents(OpenFolderContents(
        folder: try Folder(
            id: 1, volumeID: 1, parentID: nil, path: RelativePath("Library"), indexState: .indexed, lastCheckedAt: 5
        ),
        snapshot: try MediaIDSnapshot(folderID: 1, itemIDs: [before.id]),
        loadedItems: LoadedMediaItems()
    ))
    let thumbnail = try loadedThumbnail(.square)
    func keepsThumbnail(_ after: MediaItem) -> Bool {
        model.showReadItems([before])
        model.thumbnails[before.id] = thumbnail
        model.showReadItems([after])
        return model.thumbnails[before.id] != nil
    }

    #expect(keepsThumbnail(before))
    #expect(keepsThumbnail(try catalogedPhoto(label: .red)))
    #expect(keepsThumbnail(try catalogedPhoto(isProvisional: true)))
    let fingerprint = try ContentFingerprint(
        fileSize: 100,
        sha256: String(repeating: "a", count: 64)
    )
    #expect(keepsThumbnail(try catalogedPhoto(fingerprint: fingerprint)))

    #expect(!keepsThumbnail(try catalogedPhoto(path: "Library/b.jpg")))
    #expect(!keepsThumbnail(try catalogedPhoto(kind: .unsupported)))
    #expect(!keepsThumbnail(try catalogedPhoto(fileSize: 200)))
    #expect(!keepsThumbnail(try catalogedPhoto(modifiedAt: 2_000)))
    #expect(!keepsThumbnail(try catalogedPhoto(isMissing: true)))
}
