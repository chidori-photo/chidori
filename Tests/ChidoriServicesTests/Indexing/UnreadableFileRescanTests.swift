// Covers files that couldn't be read in features/indexing/folder-rescan.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

struct UnreadableFileRescanTests {
    private let catalog: RescanCatalog
    private let fileSystem = TestFileSystem()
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
        #expect(after.dateAdded == before.dateAdded)
        #expect(!after.isProvisional)

        // Once it is a photo, it isn't read again.
        _ = try await rescan(.scheduled)
        #expect(decoder.photoCallPaths == [photoPath])
    }

    @Test(arguments: ["photo.jpg", "scan.tif"])
    func corruptFileIsReadOncePerScheduledRescanAndNeverOnOpen(name: String) async throws {
        try addUnsupportedItem(name, fingerprint: fingerprint("a"))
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

    /// Its ending didn't count as a photo when it was indexed. Nothing in the catalog says so:
    /// it looks like any photo that couldn't be read.
    @Test(arguments: [true, false])
    func fileWhoseEndingCountsAsAPhotoByNowBecomesOneOnce(byReindexing: Bool) async throws {
        // With different times, or they would be twins, which each check reads again.
        let files: [(name: String, kind: MediaKind, modifiedAt: Int64, hash: Character)] = [
            ("photo.jpg", .photo, 10_000, "a"), ("raw.dng", .unsupported, 20_000, "b"),
            ("scan.TIF", .unsupported, 30_000, "c"),
        ]
        try catalog.database.upsertMediaItems(files.map {
            try draft(
                "Library/2024/" + $0.name, in: catalog.folder.id, kind: $0.kind,
                fingerprint: fingerprint($0.hash), modifiedAt: $0.modifiedAt
            )
        })
        _ = try catalog.database.setMediaItemColorLabels(items(), label: .green)
        fileSystem.set(rescanAbsolute("Library"), [directory("2024"), directory("Other")])
        fileSystem.set(rescanAbsolute("Library/Other"), [regularEntry("known.jpg")])
        fileSystem.set(rescanAbsolute("Library/2024"), files.map { regularEntry($0.name, modified: $0.modifiedAt) })
        let before = try items()

        if byReindexing {
            let scope = IndexScope.everything
            _ = try catalog.database.applyIndexScopePlan(
                scope.plan(rootID: catalog.root.id, folders: catalog.database.folders()), scope: scope
            )
            _ = try await indexer().runNextJob()
        } else {
            _ = try await rescan(.scheduled)
            #expect(decoder.photoCallPaths == [rescanAbsolute("Library/2024/scan.TIF")])
        }

        let after = try items()
        #expect(after.map(\.displayName) == files.map(\.name))
        #expect(after.map(\.kind) == [.photo, .unsupported, .photo])
        #expect(after.last?.metadata == .photo(
            try PhotoMetadata(captureDate: 100, width: 200, height: 100, orientation: .up)
        ))
        #expect(after.map(\.id) == before.map(\.id))
        #expect(after.map(\.dateAdded) == before.map(\.dateAdded))
        #expect(after.map(\.colorLabel) == [.green, .green, .green])
        #expect(after.map(\.contentFingerprint) == before.map(\.contentFingerprint))

        let reads = decoder.photoCallPaths.count
        #expect(try await !rescan(.scheduled).itemsChanged)
        #expect(decoder.photoCallPaths.count == reads)
        #expect(try items() == after)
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
            foundBy: .other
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
        try await indexer(hasher: hasher).rescanFolder(catalog.folder.id, policy: policy)
    }

    private func indexer(hasher: RescanHasher? = nil) throws -> CatalogIndexer {
        try makeRescanIndexer(
            catalog: catalog,
            fileSystem: fileSystem,
            decoder: decoder,
            hasher: hasher ?? RescanHasher(outcomes: [photoPath: .success(fingerprint("a"))]),
            connection: connection
        )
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
        fingerprint: ContentFingerprint?,
        modifiedAt: Int64 = 1_000
    ) throws -> MediaItemDraft {
        try MediaItemDraft(
            volumeID: catalog.root.volumeID,
            folderID: folderID,
            kind: kind,
            path: try RelativePath(path),
            metadata: kind == .photo ? .photo(PhotoMetadata(width: 100, height: 50)) : .unsupported,
            fileSize: 100,
            modifiedAt: modifiedAt,
            dateAdded: 4_000,
            contentFingerprint: fingerprint
        )
    }
}
