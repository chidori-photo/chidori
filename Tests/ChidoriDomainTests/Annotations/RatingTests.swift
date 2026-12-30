// Covers features/labeling/ratings.feature.
import Testing
import ChidoriDomain

@Test func onlyOneToFiveStarsExist() {
    #expect((-2...7).compactMap(Rating.Stars.init(rawValue:)) == [.one, .two, .three, .four, .five])
    #expect(Rating.Stars.two < .three)
}

private func item(_ id: Int64, _ rating: Rating, isMissing: Bool = false) throws -> MediaItem {
    try MediaItem(
        id: id, volumeID: 1, folderID: 1, kind: .photo, path: RelativePath("Library/\(id).jpg"),
        metadata: .photo(PhotoMetadata(width: 10, height: 20)), fileSize: 100, modifiedAt: 1_000,
        dateAdded: 1,
        contentFingerprint: try ContentFingerprint(fileSize: 100, sha256: String(repeating: "a", count: 64)),
        isMissing: isMissing, rating: rating)
}

/// If rejected didn't count, another photo could take over the item, and the mark with it.
@Test func aRatedOrRejectedItemIsAnnotated() throws {
    #expect(try !item(1, .unrated).isAnnotated)
    #expect(try item(1, .rejected).isAnnotated && item(1, .stars(.one)).isAnnotated)
}

@Test func whatTheUserGaveIncludesTheRating() throws {
    #expect(try item(1, .stars(.two)).withAnnotations(of: item(2, .rejected)).rating == .rejected)
    #expect(try item(1, .stars(.two)).withAnnotations(of: nil).rating == .unrated)
}

@Test(arguments: [
    (.unrated, .unrated, .unrated), (.rejected, .unrated, .rejected), (.unrated, .stars(.four), .stars(.four)),
    (.stars(.two), .stars(.two), .stars(.two)), (.rejected, .rejected, .rejected),
    // They contradict each other.
    (.stars(.two), .stars(.three), nil), (.rejected, .stars(.one), nil), (.stars(.five), .rejected, nil),
] as [(Rating, Rating, Rating?)])
func aMovedPhotoHasTheRatingOfEither(missing: Rating, new: Rating, expected: Rating?) throws {
    #expect(try item(1, missing, isMissing: true).takingOver(item(2, new))?.rating == expected)
}

private func now(_ rating: Rating, size: Int64 = 100, canGetKeywords: Bool = true) -> UndoRule.Item {
    .init(fileSize: size, modifiedAt: 1_000, colorLabel: nil, rating: rating, canGetKeywords: canGetKeywords)
}

private func rated(_ id: Int64, before: Rating, after: Rating) -> RatingChange.Photo {
    .init(itemID: id, fileSize: 100, modifiedAt: 1_000, before: before, after: after)
}

private func match(_ rating: Rating) -> MatchHistory {
    var matches = MatchHistory()
    matches.add(toItem: 1, label: nil, rating: rating, keywordIDs: [])
    return matches
}

@Test func rejectingIsUndoneToTheStarsThatEachPhotoHad() {
    let rule = UndoRule(items: [1: now(.rejected), 2: now(.rejected)], matches: MatchHistory())
    let answer = rule.undo(RatingChange(photos: [
        rated(2, before: .unrated, after: .rejected), rated(1, before: .stars(.three), after: .rejected),
    ], matchCount: 0))
    #expect(answer.restored == [
        rated(2, before: .rejected, after: .unrated), rated(1, before: .rejected, after: .stars(.three)),
    ])
    #expect(answer.leftOut.isEmpty)
}

@Test(arguments: [
    (nil, MatchHistory(), UndoRule.Reason.itemIsGone, 0),
    (now(.stars(.four), size: 200, canGetKeywords: false), MatchHistory(), .anotherFile, 1),
    (now(.rejected), MatchHistory(), .changedSince, 0),
    (now(.stars(.four)), match(.stars(.four)), .broughtByMatch, 0),
    (now(.rejected), match(.rejected), .broughtByMatch, 0),
] as [(UndoRule.Item?, MatchHistory, UndoRule.Reason, Int)])
func aPhotoKeepsItsRating(now item: UndoRule.Item?, matches: MatchHistory, reason: UndoRule.Reason, others: Int) {
    var items = [Int64(2): now(.stars(.four))]
    items[1] = item
    let answer = UndoRule(items: items, matches: matches).undo(RatingChange(
        photos: [1, 2].map { rated($0, before: .unrated, after: .stars(.four)) }, matchCount: 0))
    #expect(answer.leftOut == [1: reason])
    #expect(answer.leftOutOtherCount == others)
    #expect(answer.restored.map(\.itemID) == [2])
}

@Test func onlyChangesBeforeAMatchAskWhichRatingItBrought() {
    var matches = match(.unrated)
    #expect(matches.count == 0)
    matches.add(toItem: 1, label: nil, rating: .rejected, keywordIDs: [])
    #expect(matches.broughtRating(toItem: 1, after: 0) && !matches.broughtRating(toItem: 1, after: 1))
    #expect(!matches.broughtLabel(toItem: 1, after: 0))
}
