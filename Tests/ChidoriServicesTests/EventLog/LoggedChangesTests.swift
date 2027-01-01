// Covers my changes in features/app/event-log.feature, with the real catalog.
import Testing
import TestSupport
import ChidoriDomain
@testable import ChidoriServices

private let minute: Int64 = 60 * 1_000

/// Photos 1 to 4 are in Library, 5 and 6 in Library/Harbor.
private struct ChangesTest {
    let log = LogTest()
    let photos: UndoTest
    var changes: UndoableChanges { photos.changes }

    init() throws {
        photos = try UndoTest(eventLog: log.log)
        let harbor = try photos.catalog.seedHarbor(in: photos.root)
        for name in ["e", "f"] {
            try photos.catalog.upsertMediaItems([MediaItemDraft(
                volumeID: photos.root.volumeID, folderID: harbor, kind: .photo,
                path: RelativePath("Library/Harbor/\(name).jpg"), metadata: .photo(PhotoMetadata(width: 10, height: 20)),
                fileSize: 100, modifiedAt: 1_000, dateAdded: 1)])
        }
    }

    var library: LoggedFolder { LoggedFolder(path: "Library", id: photos.root.id) }

    func rate(_ rating: Rating, in view: PhotoSource? = .folder(1), _ ids: Int64...) async throws {
        let shown = try photos.catalog.mediaItems(ids: ids)
        _ = try await changes.make(in: view) { try $0.setRatings(shown, rating: rating) }
    }

    func label(_ label: Label?, in view: PhotoSource? = .folder(1), _ ids: Int64...) async throws {
        let shown = try photos.catalog.mediaItems(ids: ids)
        _ = try await changes.make(in: view) { try $0.setColorLabels(shown, label: label) }
    }
}

private extension CatalogWriter {
    func seedHarbor(in root: RootFolder) throws -> Int64 {
        try upsertFolder(
            volumeID: root.volumeID, parentID: root.id, path: RelativePath("Library/Harbor"), foundBy: .indexJob).id
    }
}

private func changed(
    _ action: UndoHistory.Action?, _ photoCount: Int, _ folder: LoggedFolder?, _ first: Int, to last: Int? = nil,
    changes: Int = 1, keyword: String? = nil, newName: String? = nil
) -> ChangedPhotos {
    ChangedPhotos(
        action: action.map(LoggedAction.init), photoCount: photoCount, changeCount: changes, folder: folder,
        firstChange: first, lastChange: last ?? first, keyword: keyword, newName: newName)
}

private let threeStars = Rating.stars(.three)

@Suite struct LoggedChangesTests {
    @Test func aChangeIsOneEntryWithItsFolder() async throws {
        let test = try ChangesTest()
        try await test.label(.red, 1, 2, 3)
        try await test.label(.blue, 4)
        test.log.clock.advance(by: 6 * minute)
        // One has the label already, so only the other one counts.
        try await test.label(.blue, 3, 4)
        #expect(await test.log.events() == [
            // Blue came right after red, in the same folder, so the first two are one entry.
            .labels(changed(nil, 4, test.library, 1, to: 2, changes: 2)),
            .labels(changed(.setLabel(.blue), 1, test.library, 3)),
        ])
    }

    @Test func whatChangedNothingOrWasRefusedIsNoEntry() async throws {
        let test = try ChangesTest()
        try await test.label(nil, 1, 2)
        let shown = try test.photos.items(1)
        try test.photos.rewrite(1, size: 200)
        await #expect(throws: (any Error).self) { try await test.changes.setColorLabels(shown, label: .red) }
        #expect(try await test.changes.undo() == nil)
        #expect(await test.log.events().isEmpty)
    }

    @Test func anUndoAndARedoNameTheirChange() async throws {
        let test = try ChangesTest()
        try await test.rate(threeStars, 5, 6)
        try await test.label(.red, 1, 2)
        try test.photos.rewrite(2, size: 200)
        _ = try await test.changes.undo()
        _ = try await test.changes.undo()
        _ = try await test.changes.redo()
        func taken(_ action: UndoHistory.Action, _ count: Int, leftOut: Int, _ folder: LoggedFolder, _ change: Int) -> TakenBackChange {
            TakenBackChange(
                action: LoggedAction(action), photoCount: count, leftOutCount: leftOut, changedNothing: false,
                folder: folder, change: change)
        }
        let harbor = LoggedFolder(path: "Library/Harbor", id: 2)
        #expect(await test.log.events() == [
            .ratings(changed(.rate(threeStars), 2, harbor, 1)), .labels(changed(.setLabel(.red), 2, test.library, 2)),
            .undo(taken(.setLabel(.red), 1, leftOut: 1, test.library, 2)),
            .undo(taken(.rate(threeStars), 2, leftOut: 0, harbor, 1)),
            .redo(taken(.rate(threeStars), 2, leftOut: 0, harbor, 1)),
        ])
    }

    /// features/collections/undo-collections.feature
    @Test func changesOfSmartCollectionsAreEntriesWithTheirNames() async throws {
        let test = try ChangesTest()
        let catalog = test.photos.catalog
        let id = try catalog.createSmartCollection(named: CollectionName("Italy"), rules: RuleTree(.label(.red))).id
        let rome = try CollectionName("Rome")
        _ = try await test.changes.changeCollections(.rename) { try catalog.renameSmartCollection(id, to: rome) }
        _ = try await test.changes.changeCollections(.delete) { try catalog.deleteSmartCollection(id) }
        _ = try await test.changes.undo()
        _ = try await test.changes.undo()
        _ = try catalog.createSmartCollection(named: rome, rules: RuleTree(.noKeyword))
        _ = try await test.changes.redo()
        func taken(_ action: UndoHistory.CollectionAction, _ name: String, _ change: Int, fits: Bool = true) -> TakenBackChange {
            TakenBackChange(
                action: LoggedAction(.collections(action, isFolder: false)), photoCount: 0, leftOutCount: 0,
                changedNothing: !fits, folder: nil, change: change, collection: name)
        }
        #expect(await test.log.events() == [
            .collections(ChangedCollection(
                action: .init(.collections(.rename, isFolder: false)), name: "Italy", newName: "Rome", change: 1)),
            .collections(ChangedCollection(action: .init(.collections(.delete, isFolder: false)), name: "Rome", change: 2)),
            .undo(taken(.delete, "Rome", 2)), .undo(taken(.rename, "Italy", 1)),
            .redo(taken(.rename, "Italy", 1, fits: false)),
        ])
    }

    /// features/labeling/undo-folder-labels.feature
    @Test func labelsOfFoldersAreEntriesWithTheirFolder() async throws {
        let test = try ChangesTest()
        let (library, harbor) = (test.photos.root.id, LoggedFolder(path: "Library/Harbor", id: 2))
        let (one, both) = (LoggedAction(.labelFolders(.red, count: 1)), LoggedAction(.labelFolders(nil, count: 2)))
        _ = try await test.changes.setFolderLabels([2], label: .red)
        _ = try test.photos.catalog.setFolderColorLabel(folderID: library, label: .blue)
        _ = try await test.changes.setFolderLabels([2, library], label: nil)
        // One that has no label already, and one that is gone.
        _ = try await test.changes.setFolderLabels([2], label: nil)
        await #expect(throws: CatalogError.folderNotFound(99)) {
            _ = try await test.changes.setFolderLabels([99], label: .red)
        }
        _ = try test.photos.catalog.setFolderColorLabel(folderID: library, label: .green)
        _ = try await test.changes.undo()
        _ = try await test.changes.undo()
        #expect(await test.log.events() == [
            .folderLabels(ChangedFolders(action: one, folder: harbor, change: 1)),
            .folderLabels(ChangedFolders(action: both, folder: test.library, change: 2)),
            .undo(TakenBackChange(
                action: both, photoCount: 0, folderCount: 1, leftOutCount: 1, changedNothing: false,
                folder: test.library, change: 2)),
            .undo(TakenBackChange(
                action: one, photoCount: 0, folderCount: 1, leftOutCount: 0, changedNothing: false,
                folder: harbor, change: 1)),
        ])
    }

    /// The folder that all of them share, in whatever order they come.
    @Test func labelsOfFoldersLeadToTheFolderAroundThem() async throws {
        let test = try ChangesTest()
        let library = test.photos.root.id
        _ = try await test.changes.setFolderLabels([2, library], label: .red)
        _ = try await test.changes.setFolderLabels([library, 2], label: .blue)
        let folders = await test.log.events().map { event -> LoggedFolder? in
            if case .folderLabels(let change) = event { change.folder } else { nil }
        }
        #expect(folders == [test.library, test.library])
    }

    @Test func changesOfKeywordsAreEntriesWithTheirNames() async throws {
        let test = try ChangesTest()
        let lake = try #require(try await test.photos.add("Lake", to: 1, 2).newKeywords.first)
        _ = try await test.changes.removeKeyword(lake.id, from: test.photos.items(1))
        _ = try await test.changes.renameKeyword(lake.id, to: "Sea")
        _ = try await test.changes.deleteKeyword(lake.id)
        _ = try await test.changes.undo()
        let events = await test.log.events()
        try #require(events.count == 4)
        #expect(events.first == .keywords(changed(nil, 2, test.library, 1, to: 2, changes: 2)))
        #expect(Array(events[1...2]) == [
            .keywords(changed(.renameKeyword, 0, nil, 3, keyword: "Lake", newName: "Sea")),
            .keywords(changed(.deleteKeyword, 1, nil, 4, keyword: "Sea")),
        ])
        #expect(events.last == .undo(TakenBackChange(
            action: LoggedAction(.deleteKeyword), photoCount: 1, leftOutCount: 0, changedNothing: false, folder: nil,
            change: 4, keyword: "Sea")))
    }

    // MARK: - One entry for many changes

    @Test func goingThroughPhotosIsOneEntryUntilTheyAreLeftAlone() async throws {
        let test = try ChangesTest()
        for (photo, stars) in [(1, .three), (2, .three), (2, .four), (3, .three)] as [(Int64, Rating.Stars)] {
            try await test.rate(.stars(stars), photo)
            // Saved in between, as in real life, or not.
            if photo != 2 { await test.log.log.waitUntilSaved() }
            test.log.clock.advance(by: 5 * minute)
        }
        #expect(await test.log.events() == [.ratings(changed(nil, 3, test.library, 1, to: 4, changes: 4))])
        let entry = try #require(test.log.store.events.first)
        #expect(entry.lastAt - entry.startedAt == 15 * minute && entry.endedAt == entry.lastAt)

        test.log.clock.advance(by: 1)
        try await test.rate(threeStars, 4)
        #expect(await test.log.events().last == .ratings(changed(.rate(threeStars), 1, test.library, 5)))
        // Nobody knows how long the pause was.
        test.log.clock.advance(by: -1)
        try await test.rate(threeStars, 5)
        #expect(await test.log.events().count == 3)
    }

    @Test func theSameActionStaysInTheEntry() async throws {
        let test = try ChangesTest()
        for photo in 1...3 as ClosedRange<Int64> { try await test.rate(.rejected, photo) }
        #expect(await test.log.events() == [
            .ratings(changed(.rate(.rejected), 3, test.library, 1, to: 3, changes: 3)),
        ])
    }

    @Test func anotherKindOrViewIsAnotherEntryAndBothGoOn() async throws {
        let test = try ChangesTest()
        for photo in 1...2 as ClosedRange<Int64> {
            try await test.rate(threeStars, photo)
            try await test.label(.red, photo)
            try await test.rate(.rejected, in: .collection(1), photo + 2)
        }
        #expect(await test.log.events() == [
            .ratings(changed(.rate(threeStars), 2, test.library, 1, to: 4, changes: 2)),
            .labels(changed(.setLabel(.red), 2, test.library, 2, to: 5, changes: 2)),
            .ratings(changed(.rate(.rejected), 2, test.library, 3, to: 6, changes: 2)),
        ])
    }

    @Test func photosOfManyFoldersAreOneEntryWithTheFolderAboveThem() async throws {
        let test = try ChangesTest()
        try await test.rate(threeStars, 5)
        await test.log.log.waitUntilSaved()
        try await test.rate(threeStars, 1)
        try await test.rate(threeStars, 6)
        #expect(await test.log.events() == [
            .ratings(changed(.rate(threeStars), 3, test.library, 1, to: 3, changes: 3)),
        ])
    }

    @Test func anUndoEndsTheEntry() async throws {
        let test = try ChangesTest()
        try await test.rate(threeStars, 1)
        _ = try await test.changes.undo()
        try await test.rate(threeStars, 1)
        #expect(await test.log.events().map { $0.map(\.kind) } == [.ratings, .undo, .ratings])
    }

    /// Or the big change would seem to be the last one, although labels came after it. The entry before
    /// it can be saved already or not.
    @Test(arguments: [false, true])
    func aChangeThatCantGrowEndsTheEntriesOfItsKind(isSavedBefore: Bool) async throws {
        let test = LogTest()
        func label(_ photo: Int64, in view: Int64, _ change: Int) {
            test.log.record(
                .labels(changed(.setLabel(.red), 1, nil, change)),
                growing: GrowingChange(view: .folder(view), itemIDs: [photo], folder: nil))
        }
        func rate(_ photo: Int64, _ change: Int) {
            test.log.record(
                .ratings(changed(.rate(threeStars), 1, nil, change)),
                growing: GrowingChange(view: .folder(1), itemIDs: [photo], folder: nil))
        }
        label(1, in: 1, 1)
        label(2, in: 2, 2)
        rate(1, 3)
        if isSavedBefore { await test.log.waitUntilSaved() }
        test.log.record(.labels(changed(.removeLabel, 2_000, nil, 4)))
        label(3, in: 1, 5)
        label(4, in: 2, 6)
        rate(2, 7)
        label(5, in: 1, 8)
        #expect(await test.events() == [
            .labels(changed(.setLabel(.red), 1, nil, 1)),
            .labels(changed(.setLabel(.red), 1, nil, 2)),
            // Another kind goes on.
            .ratings(changed(.rate(threeStars), 2, nil, 3, to: 7, changes: 2)),
            .labels(changed(.removeLabel, 2_000, nil, 4)),
            .labels(changed(.setLabel(.red), 2, nil, 5, to: 8, changes: 2)),
            .labels(changed(.setLabel(.red), 1, nil, 6)),
        ])
    }

    @Test func aChangeToVeryManyPhotosIsAnEntryOfItsOwn() {
        func growing(_ count: Int, _ action: UndoHistory.Action = .removeLabel) -> GrowingChange? {
            let photos = (0..<count).map {
                ColorLabelChange.Photo(itemID: Int64($0 + 1), fileSize: 1, modifiedAt: 1, before: .red, after: nil)
            }
            return GrowingChange(action, .colorLabels(ColorLabelChange(photos: photos, matchCount: 0)), view: nil, folder: nil)
        }
        #expect(growing(1_000)?.itemIDs.count == 1_000)
        #expect(growing(1_001) == nil)
        #expect(growing(0) == nil)
        #expect(growing(1, .deleteKeyword) == nil)
    }

    // MARK: - A log that doesn't work (S10)

    /// The same changes with and without a log give the same photos and the same history, and nobody waits:
    /// a log that hangs doesn't go on before the end.
    @Test(arguments: ["can't be opened", "can't be written", "hangs", "is damaged again and again"])
    func labelsAreSavedAndUndoneWhateverIsWrongWithTheLog(trouble: String) async throws {
        let test = try ChangesTest()
        switch trouble {
        case "can't be opened": test.log.failToOpen(.failed(code: "14"), .failed(code: "14"), .failed(code: "14"))
        case "can't be written": test.log.first.setError(.failed(code: "13"))
        case "hangs": test.log.first.hang()
        default: test.log.failToOpen(.damaged, .damaged, .damaged, .damaged)
        }
        // Before the first change, so that the trouble is there already.
        test.log.log.record(.quit)
        if trouble == "hangs" { await test.log.first.waitUntilItHangs() }
        let plain = try UndoTest()
        var states: [[[String]]] = [[], []]
        for (index, changes) in [plain.changes, test.changes].enumerated() {
            let catalog = index == 0 ? plain : test.photos
            func note() throws { states[index].append(Array(try catalog.state().prefix(4))) }
            _ = try await changes.setColorLabels(catalog.items(1, 2), label: .red)
            try note()
            _ = try await changes.setColorLabels(catalog.items(2, 3), label: .green)
            try note()
            _ = try await changes.setRatings(catalog.items(1), rating: .rejected)
            for _ in 1...3 { _ = try await changes.undo(); try note() }
            _ = try await changes.redo()
            try note()
        }
        #expect(states[0] == states[1])
        #expect(states[0].last == ["red", "red", "none", "none"])
        #expect(await plain.changes.state == test.changes.state)
        #expect(await plain.changes.newestStep == test.changes.newestStep)
        if trouble == "hangs" {
            // Only the log itself still waits.
            #expect(test.log.first.events.isEmpty)
            test.log.first.goOn()
            #expect(await test.log.events().map { $0.map(\.kind) } == [
                .quit, .labels, .ratings, .undo, .undo, .undo, .redo,
            ])
        } else {
            await test.log.log.waitUntilSaved()
            #expect(!test.log.failures.isEmpty)
        }
    }
}
