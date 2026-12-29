// Covers "I go through photos of many folders" in features/app/event-log.feature.
import Testing
@testable import ChidoriDomain

private func photo(_ path: String, in folderID: Int64) throws -> MediaItem {
    try MediaItem(
        id: 1, volumeID: 1, folderID: folderID, kind: .photo, path: RelativePath(path),
        metadata: .photo(PhotoMetadata(width: 10, height: 20)), fileSize: 100, modifiedAt: 1_000, dateAdded: 1,
        contentFingerprint: nil)
}

private func folder(_ path: String, _ id: Int64?) throws -> CommonFolder { CommonFolder(id: id, path: try RelativePath(path)) }

@Test func photosOfOneFolderAreInThatFolder() throws {
    let photos = try [photo("Library/Harbor/a.jpg", in: 7), photo("Library/Harbor/b.jpg", in: 7)]
    #expect(CommonFolder(of: photos) == (try folder("Library/Harbor", 7)))
    #expect(CommonFolder(of: [MediaItem]()) == nil)
}

/// Whichever photo comes first.
@Test(arguments: [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]])
func aFolderAndThoseInsideItShareThatFolder(order: [Int]) throws {
    let photos = try [
        photo("Library/Trips/a.jpg", in: 3), photo("Library/Trips/Lake/b.jpg", in: 4),
        photo("Library/Trips/Lake/Boat/c.jpg", in: 5),
    ]
    #expect(CommonFolder(of: order.map { photos[$0] }) == (try folder("Library/Trips", 3)))
}

/// Nobody knows the ID of a folder without photos of its own. A name that begins like another is no
/// folder inside it.
@Test func foldersSideBySideShareTheOneAboveThem() throws {
    let photos = try [photo("Library/Trips/Lake/a.jpg", in: 4), photo("Library/Trips/Lakes/b.jpg", in: 5)]
    #expect(CommonFolder(of: photos) == (try folder("Library/Trips", nil)))
}

@Test func foldersWithoutACommonOneShareNone() throws {
    #expect(try CommonFolder(of: [photo("One/a.jpg", in: 1), photo("Two/b.jpg", in: 2)]) == nil)
    #expect(try folder("One", 1).shared(with: folder("Two", 2)) == nil)
}

@Test func theSpellingOfAFolderDoesNotMatter() throws {
    let shared = try folder("Library/CAFE\u{301}", nil).shared(with: folder("library/caf\u{e9}", 9))
    #expect(shared == (try folder("Library/CAFE\u{301}", 9)))
}
