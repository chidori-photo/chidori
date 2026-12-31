// Covers the first label of a twin in features/labeling/labels-and-moves.feature
// (decision 0017, section 8).
import Testing
@testable import ChidoriDomain

private func item(
    _ id: Int64,
    label: Label? = nil,
    rating: Rating = .unrated,
    hasKeywords: Bool = false,
    isMissing: Bool = false
) throws -> MediaItem {
    try MediaItem(
        id: id,
        volumeID: 1,
        folderID: 1,
        kind: .photo,
        path: try RelativePath("Library/\(id).jpg"),
        metadata: .photo(try PhotoMetadata(width: 10, height: 20)),
        fileSize: 100,
        modifiedAt: 1_000,
        dateAdded: 1,
        contentFingerprint: nil,
        isMissing: isMissing,
        colorLabel: label,
        rating: rating,
        hasKeywords: hasKeywords
    )
}

@Test func aFirstLabelRatingOrKeywordMakesAReadDue() throws {
    var due = DueReads()
    #expect(!due.isDue(1))

    due.give(try item(1))
    #expect(!due.isDue(1))

    due.give(try item(2), label: .red)
    #expect(due.isDue(2))

    due.give(try item(3), rating: .stars(.three))
    #expect(due.isDue(3))
    due.give(try item(4), rating: .unrated)
    #expect(!due.isDue(4))

    due.give(try item(5), keywordIDs: [10])
    #expect(due.isDue(5))
    due.give(try item(6), keywordIDs: [])
    #expect(!due.isDue(6))

    due.give(try item(7), label: .blue, rating: .rejected, keywordIDs: [11, 12])
    #expect(due.isDue(7))
    #expect(due.isDue(7, having: .blue, rating: .rejected, keywordIDs: [11, 12]))
    #expect(due.isDue(7, having: .blue, rating: .rejected, keywordIDs: [11]))
}

@Test func anAnnotatedItemWithoutAReadDueIsIgnoredAndOneWithItTakesMore() throws {
    var due = DueReads()
    due.give(try item(1, label: .red), label: .blue)
    #expect(!due.isDue(1))

    // A first label, and then another one even though the item now has one.
    due.give(try item(2), label: .red)
    due.give(try item(2, label: .red), label: .blue)
    #expect(due.isDue(2, having: .red, rating: .unrated, keywordIDs: []))
    #expect(due.isDue(2, having: .blue, rating: .unrated, keywordIDs: []))
}

@Test func givingToAMissingItemEndsItsReadAndRecordsNothing() throws {
    var due = DueReads()
    due.give(try item(1), label: .red)
    #expect(due.isDue(1))

    due.give(try item(1, isMissing: true), label: .blue)
    #expect(!due.isDue(1))
    #expect(!due.isDue(1, having: .red, rating: .unrated, keywordIDs: []))
}

@Test func aReadIsDueOnlyWhileTheItemHasNothingButWhatItGotSince() throws {
    var due = DueReads()
    #expect(!due.isDue(1, having: nil, rating: .unrated, keywordIDs: []))

    due.give(try item(1), label: .red, rating: .stars(.three), keywordIDs: [1, 2])
    #expect(due.isDue(1, having: .red, rating: .stars(.three), keywordIDs: [1, 2]))
    #expect(due.isDue(1, having: .red, rating: .stars(.three), keywordIDs: [1]))
    #expect(due.isDue(1, having: .red, rating: .stars(.three), keywordIDs: []))
    #expect(due.isDue(1, having: nil, rating: .stars(.three), keywordIDs: [1, 2]))
    #expect(due.isDue(1, having: .red, rating: .unrated, keywordIDs: [1, 2]))

    #expect(!due.isDue(1, having: .blue, rating: .stars(.three), keywordIDs: [1, 2]))
    #expect(!due.isDue(1, having: .red, rating: .stars(.two), keywordIDs: [1, 2]))
    #expect(!due.isDue(1, having: .red, rating: .stars(.three), keywordIDs: [1, 2, 3]))
    #expect(!due.isDue(1, having: .red, rating: .stars(.three), keywordIDs: [9]))

    due.end([1])
    #expect(!due.isDue(1))
    #expect(!due.isDue(1, having: .red, rating: .stars(.three), keywordIDs: [1, 2]))
}
