// Covers "A file whose size or date the NAS doesn't say changes nothing" and the two
// scenarios after it in features/indexing/missing-files-and-folders.feature.
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

@Test(arguments: ReplacementCheck.allCases, UnknownDetail.allCases)
func labeledPhotoIsLeftAloneIfItsSizeOrTimeIsUnknown(
    check: ReplacementCheck, detail: UnknownDetail
) async throws {
    let library = try await makeLabeledInbox()
    let before = try library.allItems()
    library.nas.setUnknownDetail(detail, of: inbox)
    let lookups = library.nas.lookups.count
    try await library.run(check)
    #expect(try library.allItems() == before)
    #expect(try library.folder("Library/Inbox").indexState == .indexed)
    // The listing shows it, so nobody has to ask whether it is gone.
    #expect(library.nas.lookups.count == lookups)

    library.nas.setUnknownDetail(nil, of: inbox)
    try await library.run(check)
    #expect(try library.allItems() == before)
}

/// The listing still shows both names of the pair.
@Test(arguments: ReplacementCheck.allCases)
func pairOfNamesStaysKnownIfTheSizeIsUnknown(check: ReplacementCheck) async throws {
    let library = try await makeLabeledInbox()
    let second = "Library/Inbox/img_0001.jpg"
    library.nas.addPhoto(second, "a")
    try await library.rescanAll()
    let before = try library.item(inbox)
    try #require(before.otherName == "img_0001.jpg")

    library.nas.setUnknownDetail(.size, of: inbox)
    library.nas.setUnknownDetail(.size, of: second)
    try await library.run(check)
    #expect(try library.item(inbox) == before)
}

@Test(arguments: ReplacementCheck.allCases, UnknownDetail.allCases)
func newPhotoIsAddedOnceItsSizeAndTimeAreKnown(
    check: ReplacementCheck, detail: UnknownDetail
) async throws {
    let library = try await makeLabeledInbox()
    let (unknown, other) = ("Library/Inbox/new.jpg", "Library/Inbox/other.jpg")
    library.nas.addPhoto(unknown, "b")
    library.nas.addPhoto(other, "c")
    library.nas.setUnknownDetail(detail, of: unknown)
    try await library.run(check)
    #expect(try library.items(unknown).isEmpty)
    #expect(try library.item(other).fileSize == 199)
    #expect(try library.folder("Library/Inbox").indexState == .indexed)

    library.nas.setUnknownDetail(nil, of: unknown)
    try await library.rescanAll()
    #expect(try library.item(unknown).fileSize == 198)
    #expect(try library.item(unknown).modifiedAt == 98_000)
}

/// A new copy makes matching look up the labeled photo. It isn't known to be gone,
/// so the copy doesn't take its label, and is compared again once more is known.
@Test(arguments: UnknownDetail.allCases)
func copyNeverTakesTheLabelOfAPhotoWhoseSizeOrTimeIsUnknown(detail: UnknownDetail) async throws {
    let library = try await makeLabeledInbox()
    let before = try library.item(inbox)
    library.nas.addPhoto(archive, "a")
    library.nas.setUnknownDetail(detail, of: inbox)
    try await library.rescanAll()
    #expect(try library.item(inbox) == before)
    #expect(try library.labels(archive) == [nil])
    #expect(try library.item(archive).isProvisional)

    library.nas.setUnknownDetail(nil, of: inbox)
    try await library.rescanAll()
    #expect(try library.item(inbox) == before)
    #expect(try !library.item(archive).isProvisional)
}

/// Otherwise the folder would count as checked, although nobody knows what is in it.
@Test(arguments: ReplacementCheck.allCases)
func unknownSizeDuringAnOutageIsADisconnect(check: ReplacementCheck) async throws {
    let library = try await makeLabeledInbox()
    let before = try library.allItems()
    library.nas.setUnknownDetail(.size, of: inbox)
    library.nas.setAfterListing { [nas = library.nas] path in
        if path == "Library/Inbox" { nas.setConnected(false) }
    }
    let folderID = try library.folder("Library/Inbox").id
    await #expect(throws: IndexingError.volumeDisconnected(folderID: folderID)) {
        try await library.run(check)
    }
    #expect(try library.allItems() == before)
}
