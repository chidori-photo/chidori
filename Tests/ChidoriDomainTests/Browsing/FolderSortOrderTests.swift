// Covers features/browsing/sort-order.feature.
import Testing
import ChidoriDomain

private func sortItem(
    id: Int64,
    name: String,
    in folder: String = "Library",
    kind: MediaKind = .photo,
    captureDate: Int64? = nil,
    modifiedAt: Int64 = 1_000,
    dateAdded: Int64 = 1_000
) throws -> MediaItem {
    let metadata: TechnicalMetadata = switch kind {
    case .photo: .photo(try PhotoMetadata(captureDate: captureDate))
    case .video: .video(try VideoMetadata(captureDate: captureDate, durationMilliseconds: 1_000, codec: "hvc1"))
    case .unsupported: .unsupported
    }
    return try MediaItem(
        id: id,
        volumeID: 1,
        folderID: 1,
        kind: kind,
        path: try RelativePath("\(folder)/\(name)"),
        metadata: metadata,
        fileSize: 100,
        modifiedAt: modifiedAt,
        dateAdded: dateAdded,
        contentFingerprint: nil
    )
}

@Test func folderSortOrdersAreStableAndDeterministic() throws {
    let items = [
        try sortItem(id: 4, name: "b.jpg", captureDate: 300, modifiedAt: 900, dateAdded: 20),
        try sortItem(id: 2, name: "A.jpg", captureDate: nil, modifiedAt: 500, dateAdded: 30),
        try sortItem(id: 3, name: "a.jpg", captureDate: 300, modifiedAt: 500, dateAdded: 20),
        try sortItem(id: 1, name: "z.jpg", captureDate: 100, modifiedAt: 100, dateAdded: 10),
    ]

    #expect(
        FolderSort.sorted(items, by: .filename).map(\.id) == [2, 3, 4, 1]
    )
    #expect(
        FolderSort.sorted(items, by: .captureDate).map(\.id) == [3, 4, 1, 2]
    )
    #expect(
        FolderSort.sorted(items, by: .dateModified).map(\.id) == [4, 2, 3, 1]
    )
    #expect(
        FolderSort.sorted(items, by: .dateAdded).map(\.id) == [2, 3, 4, 1]
    )
    // The same input and order always produce the same result.
    for order in StoredSortOrder.allCases {
        #expect(FolderSort.sorted(items, by: order) == FolderSort.sorted(items.reversed(), by: order))
    }
    #expect(items[0].captureDate == 300)
    #expect(items[1].captureDate == nil)
    #expect(FolderSortOrder.allCases.map(\.rawValue) == ["filename", "captureDate", "dateModified", "dateAdded", "random"])
    #expect(FolderSortOrder.allCases.map(\.stored) == [.filename, .captureDate, .dateModified, .dateAdded, nil])
}

@Test func itemsOfSeveralFoldersAreMixedInOneOrder() throws {
    let trip = "Library/Trip"
    let items = [
        try sortItem(id: 1, name: "B.jpg", in: "Library/Zoo", captureDate: 200, modifiedAt: 200, dateAdded: 5),
        try sortItem(id: 2, name: "a.jpg", in: "Library/Zoo", captureDate: nil, modifiedAt: 500, dateAdded: 7),
        try sortItem(id: 3, name: "b.jpg", in: trip, captureDate: 200, modifiedAt: 200, dateAdded: 5),
        try sortItem(id: 4, name: "A.jpg", in: trip, captureDate: 100, modifiedAt: 300, dateAdded: 5),
        try sortItem(id: 5, name: "c.jpg", in: "\(trip)/Day", captureDate: 300, modifiedAt: 500, dateAdded: 6),
        try sortItem(id: 6, name: "a.jpg", in: "\(trip)/Day", captureDate: nil, modifiedAt: 100, dateAdded: 5),
    ]
    // Name first, then the folder.
    #expect(FolderSort.sorted(items, by: .filename).map(\.id) == [4, 6, 2, 3, 1, 5])
    #expect(FolderSort.sorted(items, by: .captureDate).map(\.id) == [5, 3, 1, 4, 6, 2])
    #expect(FolderSort.sorted(items, by: .dateModified).map(\.id) == [2, 5, 4, 3, 1, 6])
    #expect(FolderSort.sorted(items, by: .dateAdded).map(\.id) == [2, 5, 4, 6, 3, 1])
}

/// A space, `!` and `-` come before `/`, so in whole paths "Trip 2/a.jpg" comes
/// before "Trip/a.jpg".
@Test func foldersWithTheSameStartAreOrderedByTheirOwnPaths() throws {
    let folders = ["Trip", "Trip 2", "Trip!", "trip-3", "Trip/Day"]
    let items = try folders.enumerated().map { index, folder in
        try sortItem(id: Int64(index + 1), name: "a.jpg", in: "Library/\(folder)")
    }
    for order in StoredSortOrder.allCases {
        #expect(FolderSort.sorted(items.reversed(), by: order).map(\.id) == [1, 2, 3, 4, 5])
    }
}

@Test func sortingByCaptureDateIgnoresModificationDates() throws {
    let items = [
        try sortItem(id: 1, name: "a.jpg", captureDate: 100, modifiedAt: 9_000),
        try sortItem(id: 2, name: "b.jpg", captureDate: nil, modifiedAt: 10_000),
        try sortItem(id: 3, name: "c.jpg", captureDate: 50, modifiedAt: 99_000),
    ]
    #expect(FolderSort.sorted(items, by: .captureDate).map(\.id) == [1, 3, 2])
}

@Test func dateModifiedSortsEveryItemByItsFileDateAndIgnoresCaptureDates() throws {
    let items = [
        try sortItem(id: 1, name: "old-with-capture.jpg", captureDate: 9_000, modifiedAt: 100),
        try sortItem(id: 2, name: "new-without-capture.jpg", captureDate: nil, modifiedAt: 500),
        try sortItem(id: 3, name: "middle-with-capture.jpg", captureDate: 100, modifiedAt: 300),
        try sortItem(id: 4, name: "clip.mkv", kind: .video, captureDate: 8_000, modifiedAt: 400),
        try sortItem(id: 5, name: "other.raw", kind: .unsupported, captureDate: nil, modifiedAt: 600),
    ]
    #expect(FolderSort.sorted(items, by: .dateModified).map(\.id) == [5, 2, 4, 3, 1])
}
