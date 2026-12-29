// Scenarios: features/labeling/photo-i-see.feature, without a window
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private func photo(
    _ id: Int64, name: String? = nil, fileSize: Int64 = 100, folderID: Int64 = 1, isMissing: Bool = false
) throws -> MediaItem {
    try MediaItem(
        id: id, volumeID: 1, folderID: folderID, kind: .photo, path: RelativePath("Library/\(name ?? "\(id).jpg")"),
        metadata: .photo(PhotoMetadata()), fileSize: fileSize, modifiedAt: 1_000, dateAdded: 1,
        contentFingerprint: nil, isMissing: isMissing)
}

@Test func theItemsWhosePicturesShowedOtherFilesAreRememberedAsTheyWere() throws {
    var photos = SeenPhotos()
    photos.noteOtherFile(inPlaceOf: try photo(1))
    photos.noteOtherFile(inPlaceOf: try photo(2, folderID: 7))
    #expect(photos.others(among: [1, 2, 3]) == [1, 2])
    let ofFolder = photos.beginCheck(ofFolder: 7)
    #expect(try ofFolder == [photo(2, folderID: 7)])
    #expect(photos.folderIDs(ofOthersAmong: [2, 3]) == [7])
    #expect(try photos.itemWithOtherFile(1) == photo(1) && !photos.sawOtherFile(3))
    photos.forgetOther(1)
    #expect(photos.others(among: [1, 2]) == [2])
}

/// The check finds a file with 200 bytes in the place of photo 1.
@Test func aCheckDoesNotDecideAboutAFileThatWasSeenDuringIt() throws {
    func file(_ size: Int64) -> PictureSource { .anotherFile(.init(size: size, modifiedAt: 1_000)) }
    let (then, found) = (try photo(1), try photo(1, fileSize: 200))
    func photos(before: PictureSource?, during: PictureSource?) -> SeenPhotos {
        var photos = SeenPhotos()
        if let before { photos.noteOtherFile(inPlaceOf: then, source: before) }
        _ = photos.beginCheck(ofFolder: 1)
        if let during { photos.noteOtherFile(inPlaceOf: then, source: during, isDuringCheck: true) }
        return photos
    }
    for (before, during, isNewer) in [
        (file(200), nil, false), (file(300), nil, false), (nil, file(200), false),
        (nil, file(300), true), (file(200), file(300), true), (nil, .unclear, true),
        // The large photo shows what the thumbnail did.
        (file(300), file(300), false),
    ] as [(PictureSource?, PictureSource?, Bool)] {
        #expect(photos(before: before, during: during).sawNewerFile(than: found) == isNewer, "\(during as Any)")
    }
    var photos = photos(before: nil, during: file(300))
    #expect(try !photos.sawNewerFile(than: photo(1, fileSize: 200, isMissing: true)))
    photos.keepNewerFile(for: found)
    #expect(photos.itemWithOtherFile(1) == found && photos.sawNewerFile(than: found))
    photos.endCheck()
    #expect(photos.sawOtherFile(1) && !photos.sawNewerFile(than: found), "the next check decides")
}

/// - Parameter item: The photo as the window has it now. The large one was asked for when it had 100 bytes.
@Test(arguments: [
    // The file of the catalog.
    (.knownFile, 1, 100, false, false, true),
    (.knownFile, 1, 200, false, false, false),
    (.knownFile, 2, 100, false, false, false),
    // Another one with 200 bytes: until its folder was checked, and then only if the check found it.
    (.anotherFile(.init(size: 200, modifiedAt: 1_000)), 1, 100, false, true, true),
    (.anotherFile(.init(size: 200, modifiedAt: 1_000)), 1, 100, true, true, true),
    (.anotherFile(.init(size: 200, modifiedAt: 1_000)), 1, 100, false, false, false),
    (.anotherFile(.init(size: 200, modifiedAt: 1_000)), 1, 200, false, false, true),
    (.anotherFile(.init(size: 200, modifiedAt: 1_000)), 1, 300, false, false, false),
    // The earlier photo has a label, so another item stands for the file.
    (.anotherFile(.init(size: 200, modifiedAt: 1_000)), 2, 200, false, false, true),
    (.anotherFile(.init(size: 200, modifiedAt: 1_000)), 2, 200, true, false, false),
    (.anotherFile(.init(size: 200, modifiedAt: 9_000)), 2, 200, false, false, false),
    (.anotherFile(nil), 1, 100, false, true, true),
    (.anotherFile(nil), 1, 100, false, false, false),
    (.unclear, 1, 100, false, true, true),
    (.unclear, 1, 100, false, false, false),
    (.unclear, 1, 200, false, true, false),
] as [(PictureSource, Int64, Int64, Bool, Bool, Bool)])
func theLargePhotoIsShownOnlyForWhatItIsOf(
    source: PictureSource, itemID: Int64, fileSize: Int64, isMissing: Bool, isUndecided: Bool, isShown: Bool
) throws {
    var photos = SeenPhotos()
    let then = try photo(1)
    #expect(!photos.showsLargePhoto(of: then))
    photos.large = .init(item: then, source: source, viewID: UUID())
    if isUndecided { photos.noteOtherFile(inPlaceOf: then) }
    let item = try photo(itemID, name: "1.jpg", fileSize: fileSize, isMissing: isMissing)
    #expect(photos.showsLargePhoto(of: item) == isShown)
}

@Test func whatThePhotosWereIsOnlyRememberedWhileTheyAreSelected() throws {
    var photos = SeenPhotos()
    let items = [try photo(1), try photo(2)]
    let details = { (id: Int64) in items.first { $0.id == id } }
    var selection = MediaSelection([1, 2, 3], activeID: 2)
    photos.follow(selection, details: details)
    #expect(photos.whatWasActive(2) == nil, "it still is")
    selection = MediaSelection([1, 2, 3], activeID: 3)
    photos.follow(selection, details: details)
    #expect(photos.whatWasActive(among: [1, 2]) == [2: items[1]])
    // It isn't loaded, so I haven't seen what it is.
    selection = MediaSelection([1, 2, 3], activeID: 1)
    photos.follow(selection, details: details)
    #expect(photos.whatWasActive(among: [2, 3]) == [2: items[1]])

    // Newer details of the same photo, but only of one that was active.
    let newer = try photo(2, isMissing: true)
    photos.noteNewerDetails(newer)
    photos.noteNewerDetails(items[0])
    #expect(photos.whatWasActive(among: [1, 2]) == [2: newer])

    photos.follow(MediaSelection([1, 3], activeID: 1), details: details)
    photos.follow(MediaSelection([1, 2, 3], activeID: 1), details: details)
    #expect(photos.whatWasActive(among: [2]) == [:], "selected again, it counts as it is by then")
    photos.follow(MediaSelection(2), details: details)
    #expect(photos.whatWasActive(1) == nil, "it isn't selected anymore")
}

@Test func fromThenOnAPhotoCountsAsItIs() throws {
    var photos = SeenPhotos()
    let items: [Int64: MediaItem] = [1: try photo(1), 2: try photo(2)]
    for active in [1, 2, 3] as [Int64] {
        photos.follow(MediaSelection([1, 2, 3], activeID: active)) { items[$0] }
    }
    for item in items.values { photos.noteOtherFile(inPlaceOf: item) }
    photos.countAsItIs(1)
    #expect(photos.others(among: [1, 2]) == [2])
    #expect(photos.whatWasActive(among: [1, 2]) == [2: try #require(items[2])])
}

@Test func foldersOfPicturesComeAfterTheOneThatIOpened() throws {
    var checks = WaitingFolderChecks()
    let added = [1, 2, 1].map { checks.addFolderOfPicture($0, at: 1_000_000) }
    #expect(added == [true, true, true])
    checks.opened = OpenedFolderCheck(folderID: 5, isAutomatic: false)
    var order: [Int64] = []
    while let next = checks.takeNext(), order.count < 5 {
        checks.begin(next, at: 1_000_000)
        order.append(next.folderID)
        #expect(next.isForPicture == (next.folderID != 5) && next.isAutomatic == next.isForPicture)
    }
    #expect(order == [5, 1, 2])
}

@Test func theSameFolderIsCheckedForPicturesOnceAMinute() throws {
    var checks = WaitingFolderChecks()
    // One that I opened doesn't count, but is also for the pictures seen before.
    _ = checks.addFolderOfPicture(1, at: 1_000_000)
    checks.begin(OpenedFolderCheck(folderID: 1, isAutomatic: false), at: 1_000_000)
    let nothing = checks.takeNext()
    #expect(nothing?.folderID == nil)
    let first = checks.addFolderOfPicture(1, at: 1_000_000)
    #expect(first)
    let next = checks.takeNext()
    checks.begin(try #require(next), at: 1_000_000)
    let times: [Int64] = [1_000_001, 1_059_999, 1_060_000, 900_000]
    let allowed = times.map { time in
        var checks = checks
        return checks.addFolderOfPicture(1, at: time)
    }
    #expect(allowed == [false, false, true, true])
    let other = checks.addFolderOfPicture(2, at: 1_000_001)
    #expect(other)
}
