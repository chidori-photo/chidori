// Covers what belongs to which of two twins in features/labeling/labels-and-moves.feature.
import Testing
import ChidoriDomain

private func divide(_ given: GivenAnnotations, _ now: Annotations) -> [Annotations] {
    let (first, inFile) = given.divide(now)
    return [first, inFile]
}

@Test func whatWasGivenSinceTheReadIsForThePhotoInTheFile() {
    let none = Annotations()
    var given = GivenAnnotations(hadAny: true)
    #expect(divide(given, Annotations(label: .red, keywordIDs: [1])) == [Annotations(label: .red, keywordIDs: [1]), none])
    // The first photo gets back the label that was replaced.
    given.give(.green, replacing: .red)
    given.give(keywordIDs: [2])
    #expect(divide(given, Annotations(label: .green, keywordIDs: [1, 2]))
        == [Annotations(label: .red, keywordIDs: [1]), Annotations(label: .green, keywordIDs: [2])])
    given.give(.blue, replacing: .green)
    #expect(divide(given, Annotations(label: .blue)) == [Annotations(label: .red), Annotations(label: .blue)])
    // Both have red then: one had it before, and the other one got it.
    given.give(.red, replacing: .blue)
    #expect(divide(given, Annotations(label: .red)) == [Annotations(label: .red), Annotations(label: .red)])
    // The user took all of it away.
    #expect(divide(given, none) == [none, none])
    given.give(.green, replacing: nil)
    #expect(divide(given, Annotations(label: .green)) == [none, Annotations(label: .green)])
}

/// What undo brings back belongs to the photo that had it.
@Test func undoTakesGiftsBackInTheirOrder() {
    let red = Annotations(label: .red, keywordIDs: [1])
    var given = GivenAnnotations(hadAny: true)
    given.give(.green, replacing: .red)
    given.give(.red, replacing: .green)
    // The user had removed the keyword and gave it again, twice.
    given.give(keywordIDs: [1])
    given.give(keywordIDs: [1])
    #expect(divide(given, red) == [Annotations(label: .red), red])
    given.takeBack(.red)
    given.takeBack(keywordIDs: [1])
    #expect(divide(given, Annotations(label: .green, keywordIDs: [1]))
        == [Annotations(label: .red), Annotations(label: .green, keywordIDs: [1])])
    given.takeBack(.green)
    given.takeBack(keywordIDs: [1])
    #expect(divide(given, red) == [red, Annotations()])
    // These were given before the last read.
    given.takeBack(.red)
    given.takeBack(keywordIDs: [1])
    #expect(given == GivenAnnotations(hadAny: true))
}

@Test func undoKnowsWhichChangesWereForAnotherPhoto() {
    var history = MatchHistory()
    let early = history.count
    history.startUnread([1, 2, 3])
    let late = history.count
    #expect([1, 4].map { history.isUnread($0, since: late) } == [true, false])
    #expect(!history.isUnread(1, since: early))
    history.foundOtherPhoto(inPlaceOf: 1, keepsFirstPhoto: true)
    history.foundOtherPhoto(inPlaceOf: 2, keepsFirstPhoto: false)
    history.endUnread(3)
    #expect(![1, 2, 3].contains { history.isUnread($0, since: late) })
    // This one was unread before chidori was started, so all changes were for the other photo.
    history.foundOtherPhoto(inPlaceOf: 4, keepsFirstPhoto: true)
    history.foundOtherPhoto(inPlaceOf: 5, keepsFirstPhoto: false)
    #expect([1, 2, 3, 4, 5, 6].map { history.wasForOtherPhoto($0, madeAt: early) } == [false, true, false, true, false, false])
    #expect([1, 2, 3, 4, 5, 6].map { history.wasForOtherPhoto($0, madeAt: late) } == [true, false, false, true, false, false])
    #expect(!(1...5).contains { history.wasForOtherPhoto($0, madeAt: history.count) })
}
