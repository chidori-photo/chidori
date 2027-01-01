// Covers what an undo leaves out in features/labeling/undo.feature.
import Testing
import ChidoriDomain

private func item(
    size: Int64 = 100, modifiedAt: Int64 = 1_000, label: Label? = nil, canGetKeywords: Bool = true
) -> UndoRule.Item {
    .init(fileSize: size, modifiedAt: modifiedAt, colorLabel: label, rating: .unrated, canGetKeywords: canGetKeywords)
}

private func labeled(_ id: Int64, before: Label? = nil, after: Label? = .red) -> ColorLabelChange.Photo {
    .init(itemID: id, fileSize: 100, modifiedAt: 1_000, before: before, after: after)
}

private func photo(_ id: Int64, _ keywordIDs: Int64...) -> KeywordChange.Photo {
    .init(itemID: id, fileSize: 100, modifiedAt: 1_000, keywordIDs: keywordIDs)
}

/// A match that brought item 1 this.
private func match(_ label: Label?, _ keywordIDs: Int64...) -> MatchHistory {
    var matches = MatchHistory()
    matches.add(toItem: 1, label: label, rating: .unrated, keywordIDs: keywordIDs)
    return matches
}

@Test func everyPhotoGetsBackTheLabelItHad() {
    let rule = UndoRule(items: [1: item(label: .red), 2: item(label: .red), 3: item()], matches: MatchHistory())
    let answer = rule.undo(ColorLabelChange(photos: [
        labeled(3, before: .blue, after: nil), labeled(1), labeled(2, before: .green),
    ], matchCount: 0))
    // What it returns is the change that redo takes back.
    #expect(answer.restored == [
        labeled(3, before: nil, after: .blue), labeled(1, before: .red, after: nil),
        labeled(2, before: .red, after: .green),
    ])
    #expect(answer.leftOut.isEmpty)
}

@Test(arguments: [
    (nil, MatchHistory(), UndoRule.Reason.itemIsGone),
    (item(size: 200, label: .red), MatchHistory(), .anotherFile),
    (item(modifiedAt: 2_000, label: .red), MatchHistory(), .anotherFile),
    // Another file, although the label is the one from before.
    (item(size: 200), MatchHistory(), .anotherFile),
    (item(label: .green), MatchHistory(), .changedSince),
    (item(label: .red), match(.red), .broughtByMatch),
    (item(label: .green), match(.green), .broughtByMatch),
] as [(UndoRule.Item?, MatchHistory, UndoRule.Reason)])
func aPhotoKeepsItsLabel(now: UndoRule.Item?, matches: MatchHistory, reason: UndoRule.Reason) {
    var items = [Int64(2): item(label: .red)]
    items[1] = now
    let answer = UndoRule(items: items, matches: matches).undo(ColorLabelChange(photos: [labeled(1), labeled(2)], matchCount: 0))
    #expect(answer.leftOut == [1: reason])
    #expect(answer.restored.map(\.itemID) == [2])
}

/// It isn't left out either, because nobody misses anything.
@Test(arguments: [MatchHistory(), match(.blue)])
func aPhotoThatHasItsOldLabelNeedsNothing(matches: MatchHistory) {
    let answer = UndoRule(items: [1: item(label: .blue)], matches: matches)
        .undo(ColorLabelChange(photos: [labeled(1, before: .blue)], matchCount: 0))
    #expect(answer.restored.isEmpty)
    #expect(answer.leftOut.isEmpty)
}

/// The user saw what the match brought before making the change.
@Test func onlyAMatchAfterTheChangeCounts() {
    let rule = UndoRule(items: [1: item(label: .red)], matches: match(.red, 7))
    #expect(rule.undo(ColorLabelChange(photos: [labeled(1)], matchCount: 1)).leftOut.isEmpty)
    let keywords = KeywordChange(.added, photos: [photo(1, 7)], matchCount: 1)
    #expect(rule.undo(keywords, existing: [7]).leftOut.isEmpty)
}

@Test func matchCountSaysWhichMatchesHappenedAfterTheChange() {
    let rule = UndoRule(items: [1: item(label: .red)], matches: match(.red, 7))
    #expect(rule.undo(ColorLabelChange(photos: [labeled(1)], matchCount: 0)).leftOut == [1: .broughtByMatch])
    #expect(rule.undo(ColorLabelChange(photos: [labeled(1)], matchCount: 1)).leftOut.isEmpty)
    #expect(rule.undo(
        KeywordChange(.added, photos: [photo(1, 7)], matchCount: 0), existing: [7]
    ).leftOut == [1: .broughtByMatch])
    #expect(rule.undo(
        KeywordChange(.added, photos: [photo(1, 7)], matchCount: 1), existing: [7]
    ).leftOut.isEmpty)
}

@Test func everyPhotoGetsBackTheKeywordsItHad() {
    let rule = UndoRule(items: [1: item(), 2: item()], matches: MatchHistory())
    let photos = [photo(2, 7), photo(1, 7, 8)]
    for kind in [KeywordChange.Kind.added, .removed] {
        let answer = rule.undo(KeywordChange(kind, photos: photos, matchCount: 0), existing: [7, 8])
        #expect(answer.restored == photos)
        #expect(answer.leftOut.isEmpty)
    }
}

@Test(arguments: [
    (.added, nil, MatchHistory(), UndoRule.Reason.itemIsGone),
    (.added, item(size: 200), MatchHistory(), .anotherFile),
    (.removed, item(modifiedAt: 2_000), MatchHistory(), .anotherFile),
    (.added, item(), match(nil, 7), .broughtByMatch),
    (.removed, item(), MatchHistory(), .keywordIsGone),
] as [(KeywordChange.Kind, UndoRule.Item?, MatchHistory, UndoRule.Reason)])
func aPhotoKeepsItsKeywords(
    kind: KeywordChange.Kind, now: UndoRule.Item?, matches: MatchHistory, reason: UndoRule.Reason
) {
    var items = [Int64(2): item()]
    items[1] = now
    let change = KeywordChange(kind, photos: [photo(1, 7), photo(2, 8)], matchCount: 0)
    let answer = UndoRule(items: items, matches: matches).undo(change, existing: [8])
    #expect(answer.leftOut == [1: reason])
    #expect(answer.restored == [photo(2, 8)])
}

/// Nothing is given back or taken away twice, so neither of these is in the way: a keyword to
/// take away that is gone, and one to give back that a match brought.
@Test func whatIsDoneAlreadyLeavesNoPhotoOut() {
    let rule = UndoRule(items: [1: item()], matches: match(nil, 7))
    #expect(rule.undo(KeywordChange(.added, photos: [photo(1, 8)], matchCount: 0), existing: []).leftOut.isEmpty)
    #expect(rule.undo(KeywordChange(.removed, photos: [photo(1, 7)], matchCount: 0), existing: [7]).leftOut.isEmpty)
}

@Test func theOtherKeywordsOfAPhotoAreStillUndone() {
    let added = UndoRule(items: [1: item()], matches: match(nil, 7, 9))
        .undo(KeywordChange(.added, photos: [photo(1, 7, 8, 9)], matchCount: 0), existing: [7, 8, 9])
    #expect(added.restored == [photo(1, 8)])
    // It counts once.
    #expect(added.leftOut == [1: .broughtByMatch])
    let removed = UndoRule(items: [1: item()], matches: MatchHistory())
        .undo(KeywordChange(.removed, photos: [photo(1, 7, 8)], matchCount: 0), existing: [8])
    #expect(removed.restored == [photo(1, 8)])
    #expect(removed.leftOut == [1: .keywordIsGone])
}

/// Undo restores them like photos. Of an item that is gone, nobody knows what it was.
@Test func filesThatCannotGetKeywordsAreCountedAmongThoseLeftOut() {
    let rule = UndoRule(items: [
        1: item(canGetKeywords: false), 2: item(size: 200, canGetKeywords: false), 3: item(size: 200),
        5: item(canGetKeywords: false),
    ], matches: match(nil, 7))
    let answer = rule.undo(
        KeywordChange(.added, photos: [photo(1, 7), photo(2, 7), photo(3, 7), photo(4, 7), photo(5, 7)], matchCount: 0), existing: [7])
    #expect(answer.restored == [photo(5, 7)])
    #expect(answer.leftOut.count == 4)
    #expect(answer.leftOutOtherCount == 2)
}

/// Every label before, after and now, and a folder that is gone. Only one that still has the label of the change
/// gets back what it had.
@Test func aFolderGetsItsLabelBackOnlyIfItStillHasTheOneOfTheChange() {
    let labels: [Label?] = [nil, .red, .green]
    for before in labels {
        for after in labels where after != before {
            let change = FolderLabelChange(folders: [.init(folderID: 7, before: before, after: after)])
            for now in labels {
                let (restored, leftOutCount) = UndoRule.undo(change, now: [7: now, 8: after])
                #expect(restored.folders == (now == after ? [.init(folderID: 7, before: after, after: before)] : []))
                #expect(leftOutCount == (now == after || now == before ? 0 : 1))
            }
            let (restored, leftOutCount) = UndoRule.undo(change, now: [:])
            #expect(restored.folders.isEmpty && leftOutCount == 1)
        }
    }
}
