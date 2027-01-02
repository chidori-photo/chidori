// Covers "Only smart collections that find fewer photos are named" in features/indexing/missing-files-and-folders.feature.
import Testing
@testable import ChidoriDomain

private func change(_ id: Int64, _ from: String, _ to: String) throws -> FolderPathChange {
    FolderPathChange(folderID: id, from: try RelativePath(from), to: try RelativePath(to))
}

private func collection(_ id: Int64) -> CollectionReference {
    CollectionReference(id: id, name: nil)
}

@Test func aCollectionIsNamedIfItFindsFewerPhotosOverAllRenamedFolders() {
    var count = CollectionLossCount()
    count.add(collection(1), in: 10, before: 5, after: 0)
    count.add(collection(1), in: 11, before: 0, after: 1)
    // As many as before, in other folders.
    count.add(collection(2), in: 12, before: 3, after: 0)
    count.add(collection(2), in: 13, before: 0, after: 3)
    count.add(collection(3), in: 10, before: 2, after: 2)
    // More than before.
    count.add(collection(4), in: 11, before: 0, after: 7)
    count.add(collection(5), in: 11, before: 2, after: 1)
    // A folder whose new name changes nothing is no reason for the message.
    count.add(collection(5), in: 14, before: 1, after: 1)
    #expect(count.losses == CollectionLosses(
        collections: [.init(reference: collection(1), count: 4), .init(reference: collection(5), count: 1)],
        folderIDs: [10, 11]))
}

@Test func aFolderThatIsRenamedTwiceKeepsItsFirstName() throws {
    let changes = try [change(1, "L/A", "L/B")].adding(change(1, "L/B", "L/C"))
    #expect(try changes == [change(1, "L/A", "L/C")])
}

/// Its old path has the old names of the folders above it, and later names of those apply to its new path.
@Test func renamesOfAFolderAndOneInsideItAreBothOldAndNewAsAWhole() throws {
    let parentFirst = try [change(1, "L/A", "L/B")].adding(change(2, "L/B/x", "L/B/y"))
    #expect(try parentFirst == [change(1, "L/A", "L/B"), change(2, "L/A/x", "L/B/y")])
    let childFirst = try [change(2, "L/A/x", "L/A/y")].adding(change(1, "L/A", "L/B"))
    #expect(try childFirst == [change(2, "L/A/x", "L/B/y"), change(1, "L/A", "L/B")])
    // A name that only begins with the renamed one.
    let besides = try [change(2, "L/AB/x", "L/AB/y")].adding(change(1, "L/A", "L/C"))
    #expect(try besides == [change(2, "L/AB/x", "L/AB/y"), change(1, "L/A", "L/C")])
}

@Test func theNearestRenamedFolderAboveGivesTheOldNames() throws {
    let changes = try [change(1, "L/A", "L/B")]
        .adding(change(2, "L/B/x", "L/B/y"))
        .adding(change(3, "L/B/y/z", "L/B/y/w"))
    #expect(try changes.last == change(3, "L/A/x/z", "L/B/y/w"))
}

/// The catalog respells a folder that only changed its case or Unicode form without telling anybody, so the next
/// rename spells a name above differently than the changes from before do.
@Test func aNameAboveThatWasRespelledInBetweenIsStillTheSameOne() throws {
    let childFirst = try [change(2, "L/Rome/x", "L/Rome/y")].adding(change(1, "L/ROME", "L/Italy"))
    #expect(try childFirst == [change(2, "L/Rome/x", "L/Italy/y"), change(1, "L/ROME", "L/Italy")])
    let parentFirst = try [change(1, "L/A", "L/Caf\u{E9}")].adding(change(2, "L/CAF\u{C9}/x", "L/CAF\u{C9}/y"))
    #expect(try parentFirst.last == change(2, "L/A/x", "L/CAF\u{C9}/y"))
    // Also when it leaves out what the user has seen.
    let later = try [change(1, "L/A", "L/Rome")].adding(change(1, "L/ROME", "L/Italy"))
    #expect(try later.removing([change(1, "L/A", "L/Rome")]) == [change(1, "L/Rome", "L/Italy")])
    let inside = try [change(2, "L/rome/x", "L/rome/y")]
    #expect(try inside.adding(change(1, "L/ROME", "L/Italy")).removing(inside) == [change(1, "L/ROME", "L/Italy")])
}

@Test func whatTheUserHasSeenIsToldOnlyFromTheNameThatHeSawLast() throws {
    let shown = try [change(1, "L/A", "L/B"), change(2, "L/C", "L/D")]
    let all = try shown
        .adding(change(1, "L/B", "L/E"))
        .adding(change(3, "L/B/x", "L/B/y"))
        .adding(change(4, "L/F", "L/G"))
    // Folder 1 was renamed to B first, so the one inside it was renamed in E.
    let later = try shown.adding(change(1, "L/B", "L/E")).adding(change(3, "L/E/x", "L/E/y"))
    #expect(try later.removing(shown) == [change(1, "L/B", "L/E"), change(3, "L/B/x", "L/E/y")])
    #expect(all.removing(all).isEmpty)
    // Also inside a folder that he has seen, whichever was renamed there.
    let inside = try [change(1, "L/A", "L/B"), change(2, "L/A/x", "L/B/y")]
    #expect(try inside.adding(change(3, "L/B/y/z", "L/B/y/w")).removing(inside) == [change(3, "L/B/y/z", "L/B/y/w")])
}

/// Otherwise the message would say that "x" is now called "x".
@Test func aFolderWhoseOwnNameIsTheSameAsBeforeIsNotRenamed() throws {
    let childFirst = try [change(2, "L/A/x", "L/A/y")]
    #expect(try childFirst.adding(change(1, "L/A", "L/B")).removing(childFirst) == [change(1, "L/A", "L/B")])
    let andBack = try childFirst.adding(change(1, "L/A", "L/B")).adding(change(2, "L/B/y", "L/B/x"))
    #expect(try andBack.removing([]) == [change(1, "L/A", "L/B")])
    #expect(try childFirst.adding(change(2, "L/A/y", "L/A/x")).removing([]).isEmpty)
    // But it is if it has got its old name back after the message.
    #expect(try childFirst.adding(change(2, "L/A/y", "L/A/x")).removing(childFirst) == [change(2, "L/A/y", "L/A/x")])
}

private func step(_ name: FolderPathChange, _ from: String, _ to: String) throws -> FolderRenameStep {
    FolderRenameStep(name: name, from: try RelativePath(from), to: try RelativePath(to))
}

@Test func aFolderInsideRenamedOnesGetsItsNewPathOneNameAtATime() throws {
    let cam = try change(3, "L/Rome/Day/Cam", "L/Italy/Tag/Foto")
    let changes = try [change(2, "L/Rome/Day", "L/Italy/Tag"), cam, change(1, "L/Rome", "L/Italy")]
    #expect(try changes.steps(to: cam) == [
        step(change(1, "L/Rome", "L/Italy"), "L/Rome/Day/Cam", "L/Italy/Day/Cam"),
        step(change(2, "L/Italy/Day", "L/Italy/Tag"), "L/Italy/Day/Cam", "L/Italy/Tag/Cam"),
        step(change(3, "L/Italy/Tag/Cam", "L/Italy/Tag/Foto"), "L/Italy/Tag/Cam", "L/Italy/Tag/Foto"),
    ])
}

/// Such as one that only has another path because of the folder above it, or a name in another case.
@Test func aNameThatStaysTheSameIsNoStep() throws {
    let inside = try change(2, "L/Rome/x", "L/Italy/X")
    let above = try change(1, "L/Rome", "L/Italy")
    #expect(try [above, inside].steps(to: inside) == [step(above, "L/Rome/x", "L/Italy/x")])
}

/// "Rome" got another name, and then a new folder took the one that became free.
@Test func aNewFolderWithAnOldNameIsNotTheRenamedOne() throws {
    let rome = try change(1, "L/Rome", "L/Italy")
    let day = try change(6, "L/Rome/Day", "L/Rome/Tag")
    let changes = [rome].adding(day)
    #expect(changes == [rome, day])
    #expect(try changes.steps(to: day) == [step(day, "L/Rome/Day", "L/Rome/Tag")])
    // Also if the user had seen the first name only.
    #expect(changes.removing([rome]) == [day])
    #expect(changes.removing([]) == [rome, day])
}

@Test func renamesSinceACollectionWasMadeAreKeptApartFromThoseBefore() throws {
    let rome = try change(1, "L/Rome", "L/Italy")
    let oslo = try change(2, "L/Oslo", "L/Norway")
    // No collection was made since the first name, not even if the newest one was deleted.
    let first = [FolderRenames]().adding([rome], newestCollectionID: 4).adding([], newestCollectionID: 3)
    #expect(first == [FolderRenames(newestCollectionID: 4, changes: [rome])])

    let both = first.adding([oslo], newestCollectionID: 6)

    #expect(both == [
        FolderRenames(newestCollectionID: 4, changes: [rome, oslo]),
        FolderRenames(newestCollectionID: 6, changes: [oslo]),
    ])
    #expect(both.changes(for: 4) == [rome, oslo])
    #expect(both.changes(for: 5) == [oslo])
    #expect(both.changes(for: 7) == nil)
    #expect(both.folderChanges == [rome, oslo])
    // What the user has seen goes, also from the one that began after he saw it.
    #expect(both.removing(first) == [
        FolderRenames(newestCollectionID: 4, changes: [oslo]),
        FolderRenames(newestCollectionID: 6, changes: [oslo]),
    ])
}

/// Also if there were no collections at all.
@Test func aCollectionThatWasMadeAfterTheRenameHasNoNewNames() throws {
    let renames = [FolderRenames]().adding([try change(1, "L/Rome", "L/Italy")], newestCollectionID: 0)
    #expect(renames.changes(for: 1) == nil)
}
