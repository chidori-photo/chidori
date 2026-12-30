// Covers features/labeling/undo.feature.
import Testing
import ChidoriDomain

private func change(_ itemIDs: ClosedRange<Int64>, before: Label? = nil, after: Label? = .red) -> AnnotationChange {
    .colorLabels(ColorLabelChange(photos: itemIDs.map {
        .init(itemID: $0, fileSize: 1, modifiedAt: 1, before: before, after: after)
    }, matchCount: 0))
}

/// Undoing `change(_:)` of these photos, if none is left out.
private func inverse(_ itemIDs: ClosedRange<Int64>) -> UndoneChange {
    UndoneChange(change: change(itemIDs, before: .red, after: nil), leftOutCount: 0)
}

private let nothing = AnnotationChange.colorLabels(ColorLabelChange(photos: [], matchCount: 0))

@Test func undoAndRedoGoThroughTheChangesInOrder() throws {
    var history = UndoHistory()
    #expect(history.state == .init())
    #expect(history.undo { _ in inverse(1...1) } == nil)
    #expect(history.redo { _ in inverse(1...1) } == nil)
    history.record(.setLabel(.red), change(1...1))
    history.record(.addKeywords(count: 2), change(2...2))
    #expect(history.state == .init(undo: .addKeywords(count: 2)))

    var given: [AnnotationChange] = []
    let undone = try #require(history.undo { given.append($0); return inverse(2...2) })
    #expect(undone.action == .addKeywords(count: 2))
    #expect(undone.undone == inverse(2...2))
    #expect(history.state == .init(undo: .setLabel(.red), redo: .addKeywords(count: 2)))

    // Redo takes back what undo did, not what the user did first.
    _ = history.redo { given.append($0); return UndoneChange(change: change(2...2), leftOutCount: 0) }
    #expect(given == [change(2...2), inverse(2...2).change])
    #expect(history.state == .init(undo: .addKeywords(count: 2)))
}

/// Whoever offers to undo one change must not undo another one.
@Test func eachStepHasANumberOfItsOwn() throws {
    var history = UndoHistory()
    #expect(history.newestStep == nil)
    history.record(.setLabel(.red), change(1...1))
    let first = try #require(history.newestStep)
    history.record(.setLabel(.red), nothing)
    #expect(history.newestStep == first, "that left no step")
    history.record(.setLabel(.red), change(1...1))
    let second = try #require(history.newestStep)
    #expect(second != first)
    _ = history.undo { _ in inverse(1...1) }
    #expect(history.newestStep == first)
    // Done again, it is another change.
    _ = history.redo { _ in UndoneChange(change: change(1...1), leftOutCount: 0) }
    #expect(![first, second].contains(history.newestStep))
}

@Test func onlyARealChangeEndsRedo() {
    var history = UndoHistory()
    history.record(.removeLabel, change(1...1))
    _ = history.undo { _ in inverse(1...1) }
    history.record(.setLabel(.blue), nothing)
    #expect(history.state == .init(redo: .removeLabel, isAfterEmptyChange: true))
    history.record(.removeKeyword, change(2...2))
    #expect(history.state == .init(undo: .removeKeyword))
}

/// The user can take it for the last change, so whoever undoes has to say which one it was.
@Test func theHistoryKnowsThatAnEmptyChangeCameLast() throws {
    var history = UndoHistory()
    history.record(.setLabel(.red), change(1...1))
    history.record(.setLabel(.blue), change(2...2))
    history.record(.setLabel(.green), nothing)
    #expect(history.state == .init(undo: .setLabel(.blue), isAfterEmptyChange: true))
    #expect(throws: CatalogError.storageFailure) { try history.undo { _ in throw CatalogError.storageFailure } }
    #expect(history.state.isAfterEmptyChange)
    #expect(history.undo { _ in inverse(2...2) }?.action == .setLabel(.blue))
    // Now the undo is what the user did last.
    #expect(!history.state.isAfterEmptyChange)

    history.record(.removeKeyword, nothing)
    #expect(history.state.isAfterEmptyChange)
    #expect(history.redo { UndoneChange(change: $0, leftOutCount: 0) }?.action == .setLabel(.blue))
    #expect(!history.state.isAfterEmptyChange)
    history.record(.removeKeyword, nothing)
    history.record(.removeLabel, change(3...3))
    #expect(history.state == .init(undo: .removeLabel))
}

@Test func aFailedUndoOrRedoKeepsItsStep() {
    var history = UndoHistory()
    history.record(.setLabel(.red), change(1...1))
    #expect(throws: CatalogError.storageFailure) { try history.undo { _ in throw CatalogError.storageFailure } }
    #expect(history.state == .init(undo: .setLabel(.red)))
    _ = history.undo { _ in inverse(1...1) }
    #expect(throws: CatalogError.storageFailure) { try history.redo { _ in throw CatalogError.storageFailure } }
    #expect(history.state == .init(redo: .setLabel(.red)))
}

/// Otherwise the menu would offer to redo something, and nothing would happen.
@Test func anUndoThatLeftOutEveryPhotoCannotBeRedone() throws {
    var history = UndoHistory()
    history.record(.setLabel(.red), change(1...3))
    let result = try #require(history.undo { _ in UndoneChange(change: nothing, leftOutCount: 3) })
    #expect(result.undone.leftOutCount == 3)
    #expect(history.state == .init())
}

@Test func onlyTheNewestChangesAreKept() {
    func countOfSteps(_ sizes: [Int64], in history: UndoHistory) -> Int {
        var history = history
        for size in sizes { history.record(.removeLabel, change(1...size)) }
        var count = 0
        while history.undo({ UndoneChange(change: $0, leftOutCount: 0) }) != nil { count += 1 }
        return count
    }
    #expect(countOfSteps(Array(repeating: 1, count: 101), in: UndoHistory()) == 100)
    #expect(countOfSteps([4, 3, 3], in: UndoHistory(maxPhotos: 10)) == 3)
    #expect(countOfSteps([4, 4, 3], in: UndoHistory(maxPhotos: 10)) == 2)
    #expect(countOfSteps([1, 1, 11], in: UndoHistory(maxPhotos: 10)) == 1)
}

@Test func aChangeKnowsWhichPhotosGotSomething() throws {
    let labels = AnnotationChange.colorLabels(ColorLabelChange(photos: [
        .init(itemID: 1, fileSize: 1, modifiedAt: 1, before: .red, after: nil),
        .init(itemID: 2, fileSize: 1, modifiedAt: 1, before: nil, after: .red),
    ], matchCount: 0))
    #expect(labels.itemIDs == [1, 2])
    #expect(labels.itemIDsWithNewAnnotation == [2])
    let photo = KeywordChange.Photo(itemID: 3, fileSize: 1, modifiedAt: 1, keywordIDs: [7])
    #expect(AnnotationChange.keywords(KeywordChange(.added, photos: [photo], matchCount: 0)).itemIDsWithNewAnnotation == [3])
    let removed = AnnotationChange.keywords(KeywordChange(.removed, photos: [photo], matchCount: 0))
    #expect(removed.itemIDs == [3])
    #expect(removed.itemIDsWithNewAnnotation.isEmpty)
    // A keyword that was created or deleted without a photo is a change too.
    let rome = Keyword(id: 1, parentID: nil, name: try KeywordName("Rome"))
    #expect(!AnnotationChange.keywords(KeywordChange(.removed, deletedKeywords: [rome], matchCount: 0)).isEmpty)
    #expect(!AnnotationChange.keywords(KeywordChange(.added, newKeywords: [rome], matchCount: 0)).isEmpty)
    #expect(!AnnotationChange.keywords(KeywordChange(.added, moves: [.init(keywordID: 1, before: nil, after: 2)], matchCount: 0)).isEmpty)
}

/// Like everywhere else, only whole seconds count.
@Test func aPhotoHasTheSameFileWithTheSameSizeAndSecond() {
    let photo = ColorLabelChange.Photo(itemID: 1, fileSize: 5, modifiedAt: 1_200, before: nil, after: .red)
    #expect(photo.hasSameFile(size: 5, modifiedAt: 1_900))
    #expect(!photo.hasSameFile(size: 5, modifiedAt: 2_000))
    #expect(!photo.hasSameFile(size: 6, modifiedAt: 1_200))
}

@Test func onlyAnotherSpellingIsARename() throws {
    let rome = try KeywordName("rome")
    #expect(AnnotationChange.rename(KeywordRename(keywordID: 1, before: rome, after: rome)).isEmpty)
    let rename = AnnotationChange.rename(KeywordRename(keywordID: 1, before: rome, after: try KeywordName("Rome")))
    #expect(!rename.isEmpty)
    #expect(rename.itemIDs.isEmpty)
}
