import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func draft(
    _ name: String, _ kind: MediaKind, in folder: Folder, size: Int64
) throws -> MediaItemDraft {
    let metadata: TechnicalMetadata = switch kind {
    case .photo: .photo(try PhotoMetadata())
    case .video: .video(try VideoMetadata(durationMilliseconds: 1_000))
    case .unsupported: .unsupported
    }
    return try MediaItemDraft(
        volumeID: folder.volumeID,
        folderID: folder.id,
        kind: kind,
        path: RelativePath("\(folder.path.displayPath)/\(name)"),
        metadata: metadata,
        fileSize: size,
        modifiedAt: 1,
        dateAdded: 1
    )
}

@Test func statisticsCountWhatTheSidebarCountsAndIgnoreMissingFiles() async throws {
    let catalog = try CatalogDatabase(path: contractCatalogPath())
    let root = try catalog.addRootFolder(AddRootFolderCommand(
        volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
        rootPath: try RelativePath("Library")
    ))
    func seed(_ path: String, in parentID: Int64, _ state: IndexState = .indexed) throws -> Folder {
        try catalog.seedFolder(parentID: parentID, path: "Library/\(path)", indexState: state)
    }
    let trips = try seed("Trips", in: root.id)
    let rome = try seed("Trips/Rome", in: trips.id)
    let gone = try seed("Gone", in: root.id)
    _ = try seed("Empty", in: root.id)
    _ = try seed("Later", in: root.id, .notIndexed)

    try catalog.upsertMediaItems([
        draft("a.jpg", .photo, in: trips, size: 1_000),
        draft("b.mkv", .video, in: trips, size: 3_000),
        draft("c.raw", .unsupported, in: trips, size: 9_999),
        draft("d.jpg", .photo, in: rome, size: 3_000),
        draft("e.jpg", .photo, in: rome, size: 4_000),
        draft("f.jpg", .photo, in: rome, size: 5_000),
        draft("g.jpg", .photo, in: gone, size: 6_000),
    ])
    let tripsItems = try catalog.mediaItems(inFolder: trips.id)
    let romeItems = try catalog.mediaItems(inFolder: rome.id)
    let a = try #require(tripsItems.first { $0.displayName == "a.jpg" })
    let b = try #require(tripsItems.first { $0.displayName == "b.mkv" })
    let d = try #require(romeItems.first { $0.displayName == "d.jpg" })
    let e = try #require(romeItems.first { $0.displayName == "e.jpg" })
    let f = try #require(romeItems.first { $0.displayName == "f.jpg" })

    _ = try catalog.setMediaItemColorLabels([a], label: .red)
    _ = try catalog.setMediaItemRatings([d], rating: .stars(.three))
    _ = try catalog.addKeywords(
        [.new(KeywordPath(KeywordName("Italy"), [KeywordName("Rome")]), inside: nil)], to: [e])
    _ = try catalog.addKeywords(
        [.new(KeywordPath(KeywordName("Travel")), inside: nil)], to: [b, d, e])
    // A missing photo with a keyword doesn't count for it.
    _ = try catalog.addKeywords(
        [.new(KeywordPath(KeywordName("Travel")), inside: nil)], to: [f])

    // A labeled photo that goes missing doesn't count, nor does a folder that is gone.
    _ = try catalog.setMediaItemColorLabels([f], label: .blue)
    try catalog.markMediaItemsMissing(ids: [f.id])
    _ = try catalog.markFolderMissing(folderID: gone.id)

    let raw = try await catalog.statistics()
    #expect(raw.totals.photos == 3)
    #expect(raw.totals.videos == 1)
    #expect(raw.totals.sizeInBytes == 11_000)
    #expect(raw.totals.folders == 5)
    #expect(raw.totals.annotated == 4)
    // The photo with two keywords counts once.
    #expect(raw.totals.withKeyword == 3)
    #expect(raw.totals.withoutKeyword == 1)
    #expect(raw.folders.map(\.path) == ["Library/Trips", "Library/Trips/Rome"])
    #expect(raw.folders.map(\.photoCount) == [2, 2])
    // The photo of Rome doesn't count for Italy, which it doesn't have itself.
    #expect(raw.keywords.map(\.name) == ["Italy", "Rome", "Travel"])
    #expect(raw.keywords.map(\.photoCount) == [0, 1, 3])

    let report = try await GetStatistics(catalog: catalog).execute()
    #expect(report.totals == raw.totals)
    #expect(report.keywords.bars.map(\.label) == ["Travel", "Italy > Rome"])
    #expect(report.keywords.bars.map(\.count) == [3, 1])
    #expect(report.keywords.totalCount == 4)
    #expect(report.folders.bars.map(\.label) == ["Library/Trips", "Library/Trips/Rome"])
    #expect(report.folders.bars.map(\.count) == [2, 2])
    #expect(report.folders.totalCount == 4)
    // Photos and videos apart, also the two of the same size.
    #expect(report.photoSizes.count == 3)
    #expect(report.photoSizes.medianBytes == 3_000)
    #expect(report.photoSizes.ninetyPercentBytes == 4_000)
    #expect(report.photoSizes.bins.map(\.lowerBound) == [1_000, 3_000])
    #expect(report.photoSizes.bins.map(\.count) == [1, 2])
    #expect(report.videoSizes.count == 1)
    #expect(report.videoSizes.medianBytes == 3_000)
    #expect(report.videoSizes.bins.map(\.count) == [1])
}

@Test func statisticsWithoutPhotosHaveNoCharts() async throws {
    let catalog = try CatalogDatabase(path: contractCatalogPath())
    _ = try catalog.addRootFolder(AddRootFolderCommand(
        volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
        rootPath: try RelativePath("Library")
    ))
    let report = try await GetStatistics(catalog: catalog).execute()
    #expect(report.totals == LibraryTotals(
        photos: 0, videos: 0, sizeInBytes: 0, folders: 1, annotated: 0, withKeyword: 0))
    #expect(report.keywords.bars.isEmpty)
    #expect(report.folders.bars.isEmpty)
    #expect(report.photoSizes.count == 0)
    #expect(report.videoSizes.count == 0)
}

/// The window closes after the catalog was read, while the rest is worked out.
@Test func statisticsStopWhenCanceledAfterTheRead() async throws {
    struct CancelingCatalog: StatisticsCatalog {
        func statistics() async throws -> CatalogStatistics {
            withUnsafeCurrentTask { $0?.cancel() }
            return CatalogStatistics(
                totals: LibraryTotals(
                    photos: 0, videos: 0, sizeInBytes: 0, folders: 0, annotated: 0, withKeyword: 0),
                folders: [], keywords: [],
                photoSizes: FileSizeStatistics(FileSizeTally(fileCount: 0)),
                videoSizes: FileSizeStatistics(FileSizeTally(fileCount: 0)))
        }
    }
    let task = Task { try await GetStatistics(catalog: CancelingCatalog()).execute() }
    await #expect(throws: CancellationError.self) { _ = try await task.value }
}
