import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private struct ActionMountResolver: VolumeMountResolver {
    let path: String?

    func mountPath(for volume: Volume) -> String? {
        path
    }
}

private final class ActionFileProbe: MediaItemFileProbing, @unchecked Sendable {
    private let lock = NSLock()
    private var present: Set<String>
    private(set) var checkedPaths: [String] = []

    init(present: Set<String>) {
        self.present = present
    }

    func setPresent(_ present: Set<String>) {
        lock.lock()
        self.present = present
        lock.unlock()
    }

    func isPresent(atPath path: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        checkedPaths.append(path)
        return present.contains(path)
    }
}

private struct ThrowingFileProbe: MediaItemFileProbing {
    func isPresent(atPath path: String) throws -> Bool {
        throw CatalogError.storageFailure
    }
}

private struct ActionFixture {
    let photo: MediaItem
    let video: MediaItem
    let unsupported: MediaItem
    let missing: MediaItem
}

private func makeActionFixture(
    _ catalog: any CatalogStore & CatalogWriter
) throws -> ActionFixture {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    func draft(
        _ name: String,
        kind: MediaKind,
        metadata: TechnicalMetadata
    ) throws -> MediaItemDraft {
        try MediaItemDraft(
            volumeID: root.volumeID,
            folderID: root.id,
            kind: kind,
            path: try RelativePath("Library/\(name)"),
            randomKey: try #require(RandomKey(1)),
            metadata: metadata,
            fileSize: 100,
            modifiedAt: 1_000,
            dateAdded: 1_000
        )
    }
    try catalog.upsertMediaItems([
        try draft("photo.jpg", kind: .photo, metadata: .photo(try PhotoMetadata(captureDate: 1))),
        try draft("clip.mkv", kind: .video, metadata: .video(try VideoMetadata(durationMilliseconds: 1_000))),
        try draft("notes.xyz", kind: .unsupported, metadata: .unsupported),
        try draft("missing.jpg", kind: .photo, metadata: .photo(try PhotoMetadata(captureDate: 2))),
    ])
    let items = try catalog.mediaItems(inFolder: root.id)
    let byName = Dictionary(uniqueKeysWithValues: items.map { ($0.displayName, $0) })
    let missing = try #require(byName["missing.jpg"])
    try catalog.markMediaItemsMissing(ids: [missing.id])
    let itemsAfter = try catalog.mediaItems(inFolder: root.id)
    let byNameAfter = Dictionary(uniqueKeysWithValues: itemsAfter.map { ($0.displayName, $0) })
    return ActionFixture(
        photo: try #require(byNameAfter["photo.jpg"]),
        video: try #require(byNameAfter["clip.mkv"]),
        unsupported: try #require(byNameAfter["notes.xyz"]),
        missing: try #require(byNameAfter["missing.jpg"])
    )
}

private func assertActionResolutionContract(
    _ catalog: any CatalogStore & CatalogWriter
) throws {
    let fixture = try makeActionFixture(catalog)
    let paths = [
        "/Volumes/Test/Library/photo.jpg",
        "/Volumes/Test/Library/clip.mkv",
        "/Volumes/Test/Library/notes.xyz",
    ]
    let probe = ActionFileProbe(present: Set(paths))
    let resolver = ResolveMediaItemAction(
        store: catalog,
        mountResolver: ActionMountResolver(path: "/Volumes/Test"),
        fileProbe: probe
    )

    let quickPhoto = try resolver.execute(itemID: fixture.photo.id, action: .quickLook)
    #expect(quickPhoto.item.id == fixture.photo.id)
    #expect(quickPhoto.action == .quickLook)
    #expect(quickPhoto.absolutePath == "/Volumes/Test/Library/photo.jpg")

    let quickVideo = try resolver.execute(itemID: fixture.video.id, action: .quickLook)
    #expect(quickVideo.absolutePath == "/Volumes/Test/Library/clip.mkv")

    let revealPhoto = try resolver.execute(itemID: fixture.photo.id, action: .revealInFinder)
    #expect(revealPhoto.absolutePath == "/Volumes/Test/Library/photo.jpg")
    let revealUnsupported = try resolver.execute(itemID: fixture.unsupported.id, action: .revealInFinder)
    #expect(revealUnsupported.item.id == fixture.unsupported.id)

    let openVideo = try resolver.execute(itemID: fixture.video.id, action: .openVideoExternally)
    #expect(openVideo.action == .openVideoExternally)
    #expect(openVideo.absolutePath == "/Volumes/Test/Library/clip.mkv")

    #expect(throws: MediaItemActionError.unsupportedAction(.photo)) {
        _ = try resolver.execute(itemID: fixture.photo.id, action: .openVideoExternally)
    }
    #expect(throws: MediaItemActionError.unsupportedAction(.unsupported)) {
        _ = try resolver.execute(itemID: fixture.unsupported.id, action: .quickLook)
    }
    #expect(throws: MediaItemActionError.unsupportedAction(.unsupported)) {
        _ = try resolver.execute(itemID: fixture.unsupported.id, action: .openVideoExternally)
    }
    #expect(throws: MediaItemActionError.itemMissing) {
        _ = try resolver.execute(itemID: fixture.missing.id, action: .quickLook)
    }
    #expect(throws: MediaItemActionError.itemNotFound(99_999)) {
        _ = try resolver.execute(itemID: 99_999, action: .quickLook)
    }

    // Missing file at the resolved path.
    probe.setPresent([])
    #expect(throws: MediaItemActionError.fileNotFound) {
        _ = try resolver.execute(itemID: fixture.video.id, action: .openVideoExternally)
    }

    // Unmounted or blank mount path.
    let unmounted = ResolveMediaItemAction(
        store: catalog,
        mountResolver: ActionMountResolver(path: nil),
        fileProbe: probe
    )
    #expect(throws: MediaItemActionError.volumeUnavailable) {
        _ = try unmounted.execute(itemID: fixture.photo.id, action: .quickLook)
    }
    for invalidMount in ["   ", "Volumes/Test", " /Volumes/Test"] {
        let invalid = ResolveMediaItemAction(
            store: catalog,
            mountResolver: ActionMountResolver(path: invalidMount),
            fileProbe: probe
        )
        #expect(throws: MediaItemActionError.volumeUnavailable) {
            _ = try invalid.execute(itemID: fixture.photo.id, action: .quickLook)
        }
    }

    // Probe I/O failures surface as actionFailed, not fileNotFound.
    let failingProbe = ThrowingFileProbe()
    let failingResolver = ResolveMediaItemAction(
        store: catalog,
        mountResolver: ActionMountResolver(path: "/Volumes/Test"),
        fileProbe: failingProbe
    )
    #expect(throws: MediaItemActionError.actionFailed) {
        _ = try failingResolver.execute(itemID: fixture.photo.id, action: .quickLook)
    }

    // Trailing slash and root mount path join cleanly.
    let probeWithPaths = ActionFileProbe(present: Set([
        "/Volumes/Test/Library/photo.jpg",
        "/Library/photo.jpg",
    ]))
    let trailingSlash = ResolveMediaItemAction(
        store: catalog,
        mountResolver: ActionMountResolver(path: "/Volumes/Test/"),
        fileProbe: probeWithPaths
    )
    #expect(try trailingSlash.execute(itemID: fixture.photo.id, action: .quickLook).absolutePath
        == "/Volumes/Test/Library/photo.jpg")
    let rootMount = ResolveMediaItemAction(
        store: catalog,
        mountResolver: ActionMountResolver(path: "/"),
        fileProbe: probeWithPaths
    )
    #expect(try rootMount.execute(itemID: fixture.photo.id, action: .quickLook).absolutePath
        == "/Library/photo.jpg")
}

@Test func fakeCatalogSatisfiesMediaItemActionResolutionContract() throws {
    try assertActionResolutionContract(FakeCatalog())
}

@Test func grdbCatalogSatisfiesMediaItemActionResolutionContract() throws {
    try assertActionResolutionContract(try CatalogDatabase(path: ":memory:"))
}
