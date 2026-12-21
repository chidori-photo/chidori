import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@Test func thumbnailCacheLocationPointsUnderCachesDirectory() throws {
    let base = URL(
        fileURLWithPath: "/Users/example/Library/Caches",
        isDirectory: true
    )
    let directory = AppCacheLocation.cacheDirectoryURL(in: base)
    #expect(directory.path == "/Users/example/Library/Caches/Chidori")
    #expect(
        AppCacheLocation.cacheIndexURL(in: directory).path
            == "/Users/example/Library/Caches/Chidori/thumbnail-cache.sqlite"
    )
    let defaultDirectory = try AppCacheLocation.defaultCacheDirectoryURL()
    #expect(defaultDirectory.path.hasSuffix("/Library/Caches/Chidori"))
    let budget = try AppCacheLocation.defaultThumbnailBudget()
    #expect(budget.highWaterBytes == 2 * 1_073_741_824)
    #expect(budget.lowWaterBytes == 1_610_612_736)
    #expect(budget.highWaterBytes > budget.lowWaterBytes)
}

@Test func environmentBuildsThumbnailRequestsAndCreatesThumbnailCache() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let generator = FakeThumbnailGenerator()
    let cacheDirectory = directory.appendingPathComponent("Cache/Chidori", isDirectory: true)
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        thumbnailGenerator: generator,
        thumbnailCacheDirectoryURL: cacheDirectory
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexSubtrees.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos")),
    ])
    _ = try await environment.indexer.runNextJob()
    let folder = try #require(
        try environment.catalogStore.folders().first { $0.path.displayPath == "Library/Photos" }
    )
    let item = try #require(try environment.catalogStore.mediaItems(inFolder: folder.id).first)

    let request = try environment.thumbnailRequestBuilder.makeRequest(for: item)
    #expect(request.itemID == item.id)
    #expect(request.kind == .photo)
    #expect(request.volumeID == item.volumeID)
    #expect(request.relativePath == item.path)
    #expect(request.fileSize == item.fileSize)
    #expect(request.modifiedAt == item.modifiedAt)
    #expect(request.editVersion == 0)
    #expect(request.absolutePath == "/Volumes/Test/Library/Photos/a.jpg")

    #expect(
        FileManager.default.fileExists(
            atPath: AppCacheLocation.cacheIndexURL(in: cacheDirectory).path
        )
    )
    let result = try await environment.thumbnailService.requestThumbnail(for: request)
    #expect(!result.cacheHit)
    #expect(result.data == generator.thumbnailJPEGTestData)
    let thumbnailPath = cacheDirectory
        .appendingPathComponent(result.key.relativePath)
        .path
    #expect(FileManager.default.fileExists(atPath: thumbnailPath))
    #expect(generator.requestedPaths == ["/Volumes/Test/Library/Photos/a.jpg"])

    let cached = try await environment.thumbnailService.requestThumbnail(for: request)
    #expect(cached.cacheHit)
    #expect(cached.data == result.data)
    #expect(generator.callCount == 1)
}

@Test func thumbnailRequestBuilderFailsWhenVolumeIsUnmounted() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let resolver = MutableMountResolver("/Volumes/Test")
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library": [
            FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        mountResolver: resolver
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexScope.execute(.everything)
    _ = try await environment.indexer.runNextJob()
    let root = try #require(try environment.catalogStore.rootFolder())
    _ = identity
    let item = try #require(try environment.catalogStore.mediaItems(inFolder: root.id).first)

    resolver.setPath(nil)
    do {
        _ = try environment.thumbnailRequestBuilder.makeRequest(for: item)
        Issue.record("expected volumeUnavailable")
    } catch let error as ThumbnailServiceError {
        #expect(error == .volumeUnavailable)
    }
}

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
        if case .loaded = model.thumbnailStates[photo.id] {
            return true
        }
        return false
    }
    guard case .loaded(let data) = model.thumbnailStates[photo.id] else {
        Issue.record("expected loaded thumbnail")
        return
    }
    #expect(data == generator.thumbnailJPEGTestData)
    #expect(generator.requestedPaths == ["/Volumes/Test/Library/Photos/a.jpg"])

    model.requestThumbnail(for: photo, priority: .visible)
    try await Task.sleep(for: .milliseconds(30))
    #expect(generator.callCount == 1)

    model.requestThumbnail(for: unsupported, priority: .visible)
    #expect(model.thumbnailStates[unsupported.id] == .unavailable)
    #expect(generator.callCount == 1)

    let missing = try MediaItem(
        id: 999_999,
        volumeID: photo.volumeID,
        folderID: photo.folderID,
        kind: .photo,
        path: try RelativePath("Library/Photos/missing.jpg"),
        randomKey: photo.randomKey,
        metadata: photo.metadata,
        fileSize: 100,
        modifiedAt: 1_000,
        dateAdded: 1_000,
        contentFingerprint: nil,
        isMissing: true
    )
    model.requestThumbnail(for: missing, priority: .visible)
    #expect(model.thumbnailStates[missing.id] == .unavailable)
    #expect(generator.callCount == 1)
}
