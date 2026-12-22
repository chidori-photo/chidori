// Covers files that couldn't be read in features/indexing/folder-rescan.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

struct UnreadableFileRescanTests {
    private let catalog: RescanCatalog
    private let fileSystem = RescanFileSystem()
    private let decoder = RescanDecoder()
    private let connection = FakeVolumeConnection(
        mountResolver: RescanMountResolver(path: rescanMount)
    )
    private let photoPath = rescanAbsolute("Library/2024/photo.jpg")

    init() throws {
        catalog = try makeRescanCatalog()
    }

    /// With a fingerprint, nothing but the kind shows that the file must be
    /// read again. Without one, the same rescan also saves the fingerprint.
    @Test(arguments: [true, false])
    func fileWhoseFirstReadFailedIsReadAgainByAScheduledRescan(
        hasFingerprint: Bool
    ) async throws {
        try addUnsupportedItem("photo.jpg", fingerprint: hasFingerprint ? fingerprint("a") : nil)
        let before = try #require(try items().first)

        let report = try await rescan(.scheduled)

        let after = try #require(try items().first)
        #expect(report.updatedItemCount == 1)
        #expect(report.itemsChanged)
        #expect(after.kind == .photo)
        #expect(after.metadata == .photo(
            try PhotoMetadata(captureDate: 100, width: 200, height: 100, orientation: .up)
        ))
        #expect(after.contentFingerprint == (try fingerprint("a")))
        #expect(after.id == before.id)
        #expect(after.randomKey == before.randomKey)
        #expect(after.dateAdded == before.dateAdded)
        #expect(!after.isProvisional)

        // Once it is a photo, it isn't read again.
        _ = try await rescan(.scheduled)
        #expect(decoder.photoCallPaths == [photoPath])
    }

    @Test func corruptFileIsReadOncePerScheduledRescanAndNeverOnOpen() async throws {
        try addUnsupportedItem("photo.jpg", fingerprint: fingerprint("a"))
        decoder.setPhotoError(.unreadable)
        let before = try items()

        _ = try await rescan(.folderOpen)
        #expect(decoder.photoCallPaths.isEmpty)
        for reads in 1...2 {
            let report = try await rescan(.scheduled)
            #expect(decoder.photoCallPaths.count == reads)
            #expect(!report.itemsChanged)
        }
        #expect(try items() == before)
    }

    /// The name changes its case, and a second spelling appears next to it.
    @Test(arguments: [true, false])
    func fileReadAgainAlsoTakesOverItsNewSpelling(canBeRead: Bool) async throws {
        try addUnsupportedItem("photo.jpg", fingerprint: fingerprint("a"))
        fileSystem.set(
            rescanAbsolute("Library/2024"),
            [regularEntry("PHOTO.jpg"), regularEntry("Photo.jpg")]
        )
        decoder.setPhotoError(canBeRead ? nil : .unreadable)

        let report = try await rescan(.scheduled)

        let item = try #require(try items().first)
        #expect(try items().count == 1)
        #expect(report.updatedItemCount == 1)
        #expect(item.displayName == "PHOTO.jpg")
        #expect(item.otherName == "Photo.jpg")
        #expect(item.kind == (canBeRead ? .photo : .unsupported))
        #expect(item.contentFingerprint == (try fingerprint("a")))
        #expect(decoder.photoCallPaths == [rescanAbsolute("Library/2024/PHOTO.jpg")])
    }

    @Test func fileOfAnUnknownTypeIsNotReadAgain() async throws {
        try addUnsupportedItem("raw.cr2", fingerprint: fingerprint("a"))
        let report = try await rescan(.scheduled)
        #expect(!report.itemsChanged)
        #expect(try items().map(\.kind) == [.unsupported])
        #expect(decoder.photoCallPaths.isEmpty)
        #expect(connection.readPaths.isEmpty)
    }

    /// One damaged file must not look like a disconnected volume (#114).
    @Test(arguments: [UncachedReadResult.succeeded, .failed])
    func damagedFileIsOnlyADisconnectIfTheNASDoesNotAnswer(
        check: UncachedReadResult
    ) async throws {
        fileSystem.set(rescanAbsolute("Library/2024"), [regularEntry("bad.jpg"), regularEntry("photo.jpg")])
        // The check needs a known file in another folder.
        let other = try catalog.database.upsertFolder(
            volumeID: catalog.root.volumeID,
            parentID: catalog.root.id,
            path: try RelativePath("Library/Other"),
            indexState: .indexed
        )
        try catalog.database.upsertMediaItems([
            draft("Library/Other/known.jpg", in: other.id, kind: .photo, fingerprint: nil),
        ])
        connection.setResult(check)
        let hasher = RescanHasher(outcomes: [
            rescanAbsolute("Library/2024/bad.jpg"): .failure(.ioFailure(5)),
            photoPath: .success(try fingerprint("a")),
        ])

        if check == .succeeded {
            let report = try await rescan(.scheduled, hasher: hasher)
            #expect(report.addedItemCount == 2)
            #expect(try items().map { $0.contentFingerprint == nil } == [true, false])
            #expect(try catalog.database.folder(id: catalog.folder.id)?.indexState == .indexed)
        } else {
            await #expect(throws: IndexingError.volumeDisconnected(folderID: catalog.folder.id)) {
                try await rescan(.scheduled, hasher: hasher)
            }
        }
    }

    // MARK: - Helpers

    private func rescan(_ policy: RescanPolicy, hasher: RescanHasher? = nil) async throws -> RescanReport {
        let hasher = try hasher ?? RescanHasher(outcomes: [photoPath: .success(fingerprint("a"))])
        return try await makeRescanIndexer(
            catalog: catalog,
            fileSystem: fileSystem,
            decoder: decoder,
            hasher: hasher,
            connection: connection
        ).rescanFolder(catalog.folder.id, policy: policy)
    }

    private func items() throws -> [MediaItem] {
        try catalog.database.mediaItems(inFolder: catalog.folder.id)
    }

    /// Adds a file to the NAS and to the catalog, as if indexing couldn't read it.
    private func addUnsupportedItem(_ name: String, fingerprint: ContentFingerprint?) throws {
        fileSystem.set(rescanAbsolute("Library/2024"), [regularEntry(name)])
        try catalog.database.upsertMediaItems([
            draft("Library/2024/" + name, in: catalog.folder.id, kind: .unsupported, fingerprint: fingerprint),
        ])
    }

    private func draft(
        _ path: String,
        in folderID: Int64,
        kind: MediaKind,
        fingerprint: ContentFingerprint?
    ) throws -> MediaItemDraft {
        try MediaItemDraft(
            volumeID: catalog.root.volumeID,
            folderID: folderID,
            kind: kind,
            path: try RelativePath(path),
            randomKey: try #require(RandomKey(9)),
            metadata: kind == .photo ? .photo(PhotoMetadata(width: 100, height: 50)) : .unsupported,
            fileSize: 100,
            modifiedAt: 1_000,
            dateAdded: 4_000,
            contentFingerprint: fingerprint
        )
    }
}
