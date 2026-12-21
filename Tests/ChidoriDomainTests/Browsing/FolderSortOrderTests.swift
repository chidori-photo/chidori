import Testing
import ChidoriDomain

private func sortItem(
    id: Int64,
    name: String,
    captureDate: Int64? = nil,
    dateAdded: Int64 = 1_000,
    randomKey: Int64 = 1
) throws -> MediaItem {
    try MediaItem(
        id: id,
        volumeID: 1,
        folderID: 1,
        kind: .photo,
        path: try RelativePath("Library/\(name)"),
        randomKey: try #require(RandomKey(randomKey)),
        metadata: .photo(try PhotoMetadata(captureDate: captureDate)),
        fileSize: 100,
        modifiedAt: 1_000,
        dateAdded: dateAdded,
        contentFingerprint: nil
    )
}

@Test func folderSortOrdersAreStableAndDeterministic() throws {
    let items = [
        try sortItem(id: 4, name: "b.jpg", captureDate: 300, dateAdded: 20, randomKey: 30),
        try sortItem(id: 2, name: "A.jpg", captureDate: nil, dateAdded: 30, randomKey: 10),
        try sortItem(id: 3, name: "a.jpg", captureDate: 300, dateAdded: 20, randomKey: 20),
        try sortItem(id: 1, name: "z.jpg", captureDate: 100, dateAdded: 10, randomKey: 10),
    ]

    #expect(
        FolderSort.sorted(items, by: .filename).map(\.id) == [2, 3, 4, 1]
    )
    #expect(
        FolderSort.sorted(items, by: .captureDate).map(\.id) == [3, 4, 1, 2]
    )
    #expect(
        FolderSort.sorted(items, by: .dateAdded).map(\.id) == [2, 3, 4, 1]
    )
    #expect(
        FolderSort.sorted(items, by: .random).map(\.id) == [1, 2, 3, 4]
    )
    // The same input and order always produce the same result.
    for order in FolderSortOrder.allCases {
        #expect(FolderSort.sorted(items, by: order) == FolderSort.sorted(items.reversed(), by: order))
    }
    #expect(items[0].captureDate == 300)
    #expect(items[1].captureDate == nil)
    #expect(FolderSortOrder.allCases.map(\.rawValue) == ["filename", "captureDate", "dateAdded", "random"])
}
