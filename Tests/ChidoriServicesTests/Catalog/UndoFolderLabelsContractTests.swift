// Covers features/labeling/undo-folder-labels.feature.
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

/// Trip, which is red, with Day in it, and Other. `changes` goes into the history, and what `catalog` changes
/// itself doesn't.
private struct UndoFolderLabels {
    let test: UndoTest
    let trip, day, other: Int64

    var catalog: CatalogDatabase { test.catalog }
    var changes: UndoableChanges { test.changes }

    init() throws {
        test = try UndoTest()
        let (catalog, root) = (test.catalog, test.root)
        trip = try catalog.seedFolder(parentID: root.id, path: "Library/Trip", indexState: .indexed).id
        day = try catalog.seedFolder(parentID: trip, path: "Library/Trip/Day", indexState: .indexed).id
        other = try catalog.seedFolder(parentID: root.id, path: "Library/Other", indexState: .indexed).id
        _ = try catalog.setFolderColorLabel(folderID: trip, label: .red)
    }

    /// Those of Trip, Day and Other. One that is gone from the catalog has none.
    func labels() throws -> [Label?] { try [trip, day, other].map { try catalog.folder(id: $0)?.colorLabel } }

    /// Undoes the newest change, and returns how many folders got another label and how many were left out.
    func undo() async throws -> [Int] {
        let undone = try #require(try await changes.undo()).undone
        guard case .folderLabels(let change) = undone.change else { return [] }
        return [change.folders.count, undone.leftOutCount]
    }
}

@Test func eachFolderGetsBackTheLabelThatItHad() async throws {
    let world = try UndoFolderLabels()
    try await world.test.label(.blue, 1)
    let given = try await world.changes.setFolderLabels([world.trip, world.other], label: .green)
    #expect(given.count == 2 && given.failure == nil)
    for _ in 1...2 {
        #expect(try world.labels() == [.green, nil, .green])
        #expect(await world.changes.state == .init(undo: .labelFolders(.green, count: 2)))
        #expect(try await world.undo() == [2, 0])
        #expect(try world.labels() == [.red, nil, nil])
        #expect(await world.changes.state == .init(undo: .setLabel(.blue), redo: .labelFolders(.green, count: 2)))
        _ = try await world.changes.redo()
    }
}

/// What a folder has already isn't part of the step, so undo doesn't take it away.
@Test func undoLeavesAFolderThatHadTheLabelAlready() async throws {
    let world = try UndoFolderLabels()
    #expect(try await world.changes.setFolderLabels([world.trip, world.day], label: .red).count == 2)
    #expect(await world.changes.state.undo == .labelFolders(.red, count: 1))
    #expect(try await world.changes.setFolderLabels([world.trip], label: .red).change.folders.isEmpty)
    #expect(await world.changes.state == .init(undo: .labelFolders(.red, count: 1), isAfterEmptyChange: true))
    #expect(try await world.undo() == [1, 0])
    #expect(try world.labels() == [.red, nil, nil])
}

@Test func aFolderWithAnotherLabelByNowIsLeftOut() async throws {
    let world = try UndoFolderLabels()
    _ = try await world.changes.setFolderLabels([world.trip, world.day, world.other], label: .green)
    _ = try world.catalog.setFolderColorLabel(folderID: world.trip, label: .yellow)
    // It has what it had before, so there is nothing to do.
    _ = try world.catalog.setFolderColorLabel(folderID: world.day, label: nil)
    #expect(try await world.undo() == [1, 1])
    #expect(try world.labels() == [.yellow, nil, nil])
    _ = try await world.changes.redo()
    #expect(try world.labels() == [.yellow, nil, .green], "redo does only what undo did")
}

@Test func aFolderThatIsGoneIsLeftOutAndNotInTheWay() async throws {
    let world = try UndoFolderLabels()
    _ = try world.catalog.setFolderColorLabel(folderID: world.other, label: .blue)
    try await world.test.label(.blue, 1)
    _ = try await world.changes.setFolderLabels([world.trip, world.other], label: nil)
    // chidori itself never does that today.
    try world.catalog.write { try $0.execute(sql: "DELETE FROM folders WHERE id = \(world.other)") }
    #expect(try await world.undo() == [1, 1])
    #expect(try world.labels() == [.red, nil, nil])
    #expect(await world.changes.state.undo == .setLabel(.blue))
}

/// It is still in the catalog with its label, so it is treated like the others.
@Test func aMissingFolderGetsItsLabelBack() async throws {
    let world = try UndoFolderLabels()
    _ = try await world.changes.setFolderLabels([world.trip], label: .green)
    _ = try world.catalog.markFolderMissing(folderID: world.trip)
    #expect(try await world.undo() == [1, 0])
    let folder = try #require(try world.catalog.folder(id: world.trip))
    #expect(folder.isMissing && folder.colorLabel == .red)
    let found = try world.catalog.upsertFolder(
        volumeID: folder.volumeID, parentID: folder.parentID, path: folder.path, foundBy: .other)
    #expect(found.id == world.trip && !found.isMissing && found.colorLabel == .red)
}

@Test func aFolderWithAnotherNameGetsItsLabelBack() async throws {
    let world = try UndoFolderLabels()
    _ = try await world.changes.setFolderLabels([world.trip, world.day], label: .green)
    let renamed = try world.catalog.renameFolder(
        world.trip, from: RelativePath("Library/Trip"), to: RelativePath("Library/Rome"), compared: [:], absent: [])
    try #require(renamed == .renamed(folderIDs: [world.trip, world.day], newestCollectionID: 0))
    #expect(try await world.undo() == [2, 0])
    #expect(try world.labels() == [.red, nil, nil])
    #expect(try world.catalog.folder(id: world.trip)?.path.displayPath == "Library/Rome")
}

/// Undo does all of it or nothing, so that it can be tried again.
@Test func anUndoOfFolderLabelsThatCannotBeWrittenCanBeTriedAgain() async throws {
    let world = try UndoFolderLabels()
    _ = try await world.changes.setFolderLabels([world.trip, world.other], label: .green)
    try world.catalog.write { try $0.execute(sql: """
        CREATE TRIGGER fail BEFORE UPDATE OF color_label ON folders WHEN OLD.id = \(world.other)
        BEGIN SELECT RAISE(ABORT, 'test'); END
        """) }
    await #expect(throws: CatalogError.storageFailure) { try await world.changes.undo() }
    #expect(try world.labels() == [.green, nil, .green])
    try world.catalog.write { try $0.execute(sql: "DROP TRIGGER fail") }
    #expect(try await world.undo() == [2, 0])
    #expect(try world.labels() == [.red, nil, nil])
}

/// The folders before the one that fails have the label, and only those are undone.
@Test func aFailureAfterSomeFoldersLeavesAStepForThose() async throws {
    let world = try UndoFolderLabels()
    let given = try await world.changes.setFolderLabels([world.trip, 999, world.other], label: .green)
    #expect(given.count == 1 && given.failure as? CatalogError == .folderNotFound(999))
    #expect(try world.labels() == [.green, nil, nil])
    await #expect(throws: CatalogError.folderNotFound(999)) {
        _ = try await world.changes.setFolderLabels([999, world.other], label: .blue)
    }
    #expect(await world.changes.state == .init(undo: .labelFolders(.green, count: 1)))
    #expect(try await world.undo() == [1, 0])
    #expect(try world.labels() == [.red, nil, nil])
}
