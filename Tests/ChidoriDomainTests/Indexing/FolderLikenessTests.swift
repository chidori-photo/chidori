// Covers when a folder that appeared is one that is gone, with another name (#643).
import Testing
import ChidoriDomain

private func folder(
    _ id: Int64, _ path: String = "Library/Trip", isIndexed: Bool = true, isMissing: Bool = false, otherName: String? = nil
) throws -> Folder {
    try Folder(
        id: id, volumeID: 1, parentID: 1, path: RelativePath(path),
        indexState: isMissing ? .stale : isIndexed ? .indexed : .notIndexed,
        lastCheckedAt: isIndexed ? 1 : nil, isMissing: isMissing, otherName: otherName)
}

private func item(
    _ id: Int64, _ name: String, size: Int64 = 10, at time: Int64 = 5_000, isMissing: Bool = false,
    kind: MediaKind = .photo, otherName: String? = nil
) throws -> MediaItem {
    try MediaItem(
        id: id, volumeID: 1, folderID: 2, kind: kind, path: RelativePath("Library/Trip/\(name)"),
        metadata: kind == .photo ? .photo(PhotoMetadata()) : .unsupported, fileSize: size, modifiedAt: time,
        dateAdded: 1, contentFingerprint: nil, isMissing: isMissing, otherName: otherName)
}

private func file(
    _ name: String, size: Int64? = 10, at time: Int64? = 5_000, otherName: String? = nil
) throws -> FolderLikeness.Listing.File {
    try .init(path: RelativePath("Library/Rome/\(name)"), otherName: otherName, fileSize: size, modifiedAt: time)
}

private func subfolder(_ name: String, otherName: String? = nil) throws -> FolderLikeness.Listing.Subfolder {
    try .init(path: RelativePath("Library/Rome/\(name)"), otherName: otherName)
}

private func compare(
    isIndexed: Bool = true, _ items: [MediaItem], _ subfolders: [Folder] = [],
    with files: [FolderLikeness.Listing.File], _ listed: [FolderLikeness.Listing.Subfolder] = []
) throws -> FolderLikeness {
    FolderLikeness.compare(
        try folder(2, isIndexed: isIndexed), items: items, subfolders: subfolders,
        with: .init(subfolders: listed, files: files))
}

private func beforeListing(
    isIndexed: Bool, hasItems: Bool, knowsSubfolders: Bool
) throws -> FolderLikeness.BeforeListing {
    FolderLikeness.beforeListing(
        try folder(2, isIndexed: isIndexed), hasItems: hasItems, knowsSubfolders: knowsSubfolders)
}

/// What fits, or nil.
private func fit(_ likeness: FolderLikeness) -> FolderLikeness.Fit? {
    if case .fits(let fit) = likeness { fit } else { nil }
}

// MARK: - Files

@Test func aFolderWithTheSameFilesFits() throws {
    let items = [try item(1, "a.jpg"), try item(2, "b.jpg", size: 20), try item(3, "c.xyz", kind: .unsupported)]
    let found = try #require(fit(compare(items, with: [file("c.xyz"), file("b.jpg", size: 20), file("a.jpg")])))
    #expect(found.filesWithContent == 3)
    #expect(found.subfolders.isEmpty && found.absentSubfolders.isEmpty && found.absentItemIDs.isEmpty)
}

@Test(arguments: [(5_999, true), (5_000, true), (6_000, false), (4_999, false)] as [(Int64, Bool)])
func onlyWholeSecondsCount(time: Int64, fits: Bool) throws {
    #expect(try (fit(compare([item(1, "a.jpg", at: 5_500)], with: [file("a.jpg", at: time)])) != nil) == fits)
}

@Test func oneOtherFileMakesAFolderDifferent() throws {
    let items = [try item(1, "a.jpg"), try item(2, "b.jpg"), try item(3, "u.xyz", kind: .unsupported)]
    let same = [try file("a.jpg"), try file("b.jpg"), try file("u.xyz")]
    #expect(try fit(compare(items, with: same)) != nil)
    #expect(try compare(items, with: Array(same.dropFirst())) == .different)
    #expect(try compare(items, with: Array(same.dropLast())) == .different)
    #expect(try compare(items, with: same + [file("new.jpg")]) == .different)
    #expect(try compare(items, with: []) == .different)
    for other in [
        try file("a.jpg", size: 11), try file("a.jpg", at: 9_000), try file("A.jpg"), try file("c.jpg"),
        try file("a.jpg", size: nil), try file("a.jpg", at: nil), try file("a.jpg", otherName: "A.jpg"),
    ] {
        #expect(try compare(items, with: [other] + same.dropFirst()) == .different, "\(other)")
    }
}

/// `==` calls these equal.
@Test func anotherUnicodeFormIsAnotherName() throws {
    #expect(try compare([item(1, "e\u{301}.jpg")], with: [file("\u{e9}.jpg")]) == .different)
    #expect(try compare([], [folder(3, "Library/Trip/e\u{301}")], with: [], [subfolder("\u{e9}")]) == .different)
    #expect(try fit(compare(
        [item(1, "e\u{301}.jpg")], [folder(3, "Library/Trip/e\u{301}")],
        with: [file("e\u{301}.jpg")], [subfolder("e\u{301}")])) != nil)
}

@Test func anItemInTwoSpellingsFitsNothing() throws {
    #expect(try compare([item(1, "a.jpg", otherName: "A.jpg")], with: [file("a.jpg")]) == .different)
}

@Test func emptyFilesFitButShowNothing() throws {
    let found = try #require(fit(compare(
        [item(1, "a.jpg", size: 0), item(2, "b.jpg")], with: [file("a.jpg", size: 0), file("b.jpg")])))
    #expect(found.filesWithContent == 1)
}

// MARK: - Missing items

@Test func aMissingItemMayBeThereOrNot() throws {
    let items = [try item(1, "a.jpg"), try item(2, "gone.jpg", isMissing: true)]
    let without = try #require(fit(compare(items, with: [file("a.jpg")])))
    #expect(without.absentItemIDs == [2] && without.filesWithContent == 1)
    let with = try #require(fit(compare(items, with: [file("a.jpg"), file("gone.jpg")])))
    #expect(with.absentItemIDs.isEmpty && with.filesWithContent == 2)
    // Another photo with that name.
    #expect(try compare(items, with: [file("a.jpg"), file("gone.jpg", size: 11)]) == .different)
}

@Test func severalItemsCanShareAName() throws {
    let items = [
        try item(1, "a.jpg"), try item(2, "a.jpg", isMissing: true), try item(3, "a.jpg", size: 99, isMissing: true),
        try item(4, "b.jpg", isMissing: true), try item(5, "b.jpg", isMissing: true),
    ]
    let found = try #require(fit(compare(items, with: [file("a.jpg"), file("b.jpg")])))
    #expect(found.absentItemIDs == [3] && found.filesWithContent == 2)
    // The file of the missing one is there instead of that of the present one.
    #expect(try compare(items, with: [file("a.jpg", size: 99), file("b.jpg")]) == .different)
}

// MARK: - Subfolders

@Test func theFoldersInItHaveToBeTheSame() throws {
    let (day, night) = (try folder(3, "Library/Trip/Day"), try folder(4, "Library/Trip/Night"))
    #expect(try fit(compare([], [day, night], with: [], [subfolder("Night"), subfolder("Day")]))?.subfolders == [day, night])
    #expect(try compare([], [day, night], with: [], [subfolder("Day")]) == .different)
    #expect(try compare([], [day], with: [], [subfolder("Day"), subfolder("Night")]) == .different)
    #expect(try compare([], [day], with: [], [subfolder("DAY")]) == .different)
    #expect(try compare([], [day], with: [], [subfolder("Day", otherName: "DAY")]) == .different)
    #expect(try compare([], [folder(3, "Library/Trip/Day", otherName: "DAY")], with: [], [subfolder("Day")]) == .different)
}

/// If it is there, the next check brings back what is in it. So that has to fit too.
@Test(arguments: [true, false])
func aMissingFolderMayBeThereOrNot(isIndexed: Bool) throws {
    let gone = try folder(3, "Library/Trip/Gone", isMissing: true)
    let without = try #require(fit(compare(isIndexed: isIndexed, [], [gone], with: [])))
    #expect(without.subfolders == [] && without.absentSubfolders == [gone])
    let with = try #require(fit(compare(isIndexed: isIndexed, [], [gone], with: [], [subfolder("Gone")])))
    #expect(with.subfolders == [gone] && with.absentSubfolders == [])
}

// MARK: - Never completely indexed

@Test func onlyTheKnownFoldersCountInOneThatWasNeverIndexed() throws {
    let day = try folder(3, "Library/Trip/Day", isIndexed: false)
    let found = try #require(fit(compare(
        isIndexed: false, [], [day], with: [file("new.jpg"), file("unknown.jpg", size: nil)],
        [subfolder("Day"), subfolder("New", otherName: "NEW")])))
    #expect(found.filesWithContent == 0 && found.subfolders == [day] && found.absentItemIDs.isEmpty)
    #expect(try compare(isIndexed: false, [], [day], with: [], [subfolder("New")]) == .different)
}

/// So it isn't left out as one of which nothing is known, which would fit.
@Test func nobodyKnowsWhatIsInAFolderThatWasIndexedInPart() throws {
    #expect(try compare(isIndexed: false, [item(1, "a.jpg")], with: [file("a.jpg")]) == .unknown)
    // Also if indexing stopped and everything in it went missing since.
    #expect(try compare(isIndexed: false, [item(1, "a.jpg", isMissing: true)], with: []) == .unknown)
    #expect(try beforeListing(isIndexed: false, hasItems: true, knowsSubfolders: false) == .unknown)
    #expect(try beforeListing(isIndexed: false, hasItems: true, knowsSubfolders: true) == .unknown)
}

@Test func onlyAFolderOfWhichNothingIsKnownFitsWithoutListing() throws {
    #expect(try beforeListing(isIndexed: false, hasItems: false, knowsSubfolders: false) == .fitsUnlisted)
    #expect(try beforeListing(isIndexed: false, hasItems: false, knowsSubfolders: true) == .hasToBeListed)
    // An empty one could have files by now.
    #expect(try beforeListing(isIndexed: true, hasItems: false, knowsSubfolders: false) == .hasToBeListed)
    #expect(try beforeListing(isIndexed: true, hasItems: true, knowsSubfolders: true) == .hasToBeListed)
}

// MARK: - Several folders

private func pair(_ gone: Int64, _ new: String, files: Int = 1) throws -> LikeFolders {
    LikeFolders(goneID: gone, newPath: try RelativePath("Library/\(new)"), filesWithContent: files)
}

/// The certain ones if these fit, and another comparison found a difference.
private func certain(_ fitting: LikeFolders...) -> [LikeFolders] {
    LikeFolders.certain(among: [.different] + fitting.map { .fits($0) })
}

@Test func aPairCountsIfNeitherFitsAnotherOne() throws {
    let (first, second) = (try pair(2, "Rome"), try pair(3, "Paris"))
    #expect(certain(first, second) == [first, second])
    // One folder fits two new ones, or two folders fit one. The other pair still counts.
    #expect(try certain(first, pair(2, "Oslo"), second) == [second])
    #expect(try certain(first, pair(4, "Rome"), second) == [second])
    #expect(try certain(first, pair(2, "Paris"), pair(3, "Rome"), second) == [])
}

@Test func foldersWithoutContentAreAllAlike() throws {
    #expect(try certain(pair(2, "Rome", files: 0)) == [])
    // The first could be either.
    #expect(try certain(pair(2, "Rome"), pair(2, "Paris", files: 0)) == [])
}

/// It could be the right one for any of them.
@Test(arguments: [FolderPairOutcome.unknown, .unreadable])
func noPairCountsIfOneCouldNotBeCompared(outcome: FolderPairOutcome) throws {
    let fitting = FolderPairOutcome.fits(try pair(2, "Rome"))
    #expect(LikeFolders.certain(among: [fitting, outcome]) == [])
    #expect(LikeFolders.certain(among: [outcome, fitting]) == [])
}
