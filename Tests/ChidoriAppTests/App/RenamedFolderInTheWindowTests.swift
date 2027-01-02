// Covers "The open folder gets its new name in place", "chidori says which smart collections a rename changes",
// "The message about smart collections tells only what is new and still true" and "A smart collection that I make
// after a rename has lost nothing to it" in features/indexing/missing-files-and-folders.feature.
import Foundation
import Synchronization
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

/// Opening the folder only makes it wait. The window then has to start the check that compares it, show what that
/// found, and save the new path for the next launch.
@MainActor
@Test func theOpenFolderGetsItsNewNameInPlace() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = "/Volumes/Test/Library"
    func photo(_ name: String) -> FileEntry {
        FileEntry(name: name, kind: .regularFile, fileSize: 100, modifiedAt: 1_000)
    }
    let photos = ["a.jpg", "b.jpg"].map(photo)
    let nas = FakeFileSystem([
        root: [photo("r.jpg"), FileEntry(name: "Trip", kind: .directory)], root + "/Trip": photos,
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("catalog.sqlite"), fileSystem: nas, decoder: FakeDecoder())
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexScope.execute(.everything)
    _ = try await environment.indexer.runNextJob()
    let trip = try #require(try environment.catalogStore.folders().first { $0.path.displayPath == "Library/Trip" })
    let item = try #require(try environment.catalogStore.mediaItems(inFolder: trip.id).first { $0.displayName == "b.jpg" })

    let store = BrowserStateStore.ephemeral()
    func start() async -> AppModel {
        let model = AppModel(
            openEnvironment: { environment }, browserStateStore: store, browserStateSaveDelay: .milliseconds(1))
        await model.start()
        return model
    }
    let model = await start()
    await model.selectFolder(trip.id)
    model.selectItem(item.id)
    model.recordScrollAnchor(BrowserScrollAnchor(itemID: item.id, offsetX: 0, offsetY: 7), for: .grid)

    nas.setListing([photo("r.jpg"), FileEntry(name: "Rome", kind: .directory)], at: root)
    nas.setListing(photos, at: root + "/Rome")
    nas.setFailure(.notFound, at: root + "/Trip")
    await model.selectFolder(trip.id)
    await waitUntil { model.openName == "Rome" }

    #expect(model.openName == "Rome")
    #expect(model.selectedFolderID == trip.id)
    #expect(model.selectedItemID == item.id)
    #expect(model.folderContents?.items.map(\.isMissing) == [false, false])
    #expect(model.folderRows.map(\.folder.displayName) == ["Library", "Rome"])
    #expect(model.rescanError == nil)
    await waitUntil { store.load()?.folderCanonicalKey == "library/rome" }

    let next = await start()
    #expect(next.openName == "Rome")
    #expect(next.selectedItemID == item.id)
    #expect(next.gridScrollRestore?.anchor.offsetY == 7)
}

/// The user dismisses the message at the end.
@MainActor
@Test func chidoriSaysWhichSmartCollectionsARenameChanges() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = "/Volumes/Test/Library"
    let photos = ["a.jpg", "b.jpg"].map { FileEntry(name: $0, kind: .regularFile, fileSize: 100, modifiedAt: 1_000) }
    func listing(_ name: String) -> [FileEntry] {
        [FileEntry(name: "r.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
         FileEntry(name: name, kind: .directory)]
    }
    let nas = FakeFileSystem([root: listing("Rome 2019"), root + "/Rome 2019": photos])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("catalog.sqlite"), fileSystem: nas, decoder: FakeDecoder())
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexScope.execute(.everything)
    _ = try await environment.indexer.runNextJob()
    let folder = try #require(
        try environment.catalogStore.folders().first { $0.path.displayPath == "Library/Rome 2019" })
    let collections = try #require(environment.smartCollections)
    let rules = try RuleTree(.pathContains(try #require(PathText("Rome"))))
    let saved = try collections.save(rules, as: CollectionName("Trips to Rome"))
    let rome = try collections.collection(saved.id).reference
    let model = AppModel(openEnvironment: { environment }, browserStateStore: .ephemeral())
    await model.start()
    await model.selectFolder(folder.id)
    nas.setListing(listing("Italy 2019"), at: root)
    nas.setListing(photos, at: root + "/Italy 2019")
    nas.setFailure(.notFound, at: root + "/Rome 2019")
    await model.selectFolder(folder.id)
    await waitUntil { model.renamedCollectionsMessage != nil }

    #expect(model.renamedCollectionsMessage == RenamedCollectionsMessage(
        text: "“Rome 2019” is now called “Italy 2019”. "
            + "The smart collection “Trips to Rome” finds 2\u{A0}fewer\u{A0}photos now.",
        collections: [rome]))
    #expect(try collections.collection(rome.id).rules == rules)

    model.collections.renamed.dismiss()

    #expect(model.renamedCollectionsMessage == nil)
}

@Test func manyFoldersAndCollectionsAreShortened() throws {
    func change(_ id: Int64, _ from: String) throws -> FolderPathChange {
        FolderPathChange(folderID: id, from: try RelativePath("L/" + from), to: try RelativePath("L/New " + from))
    }
    let collections = try (1...5).map { number in
        (reference: CollectionReference(id: Int64(number), name: try CollectionName("C\(number)")), count: number)
    }

    let message = RenamedCollectionsMessage(
        changes: try [change(1, "A"), change(2, "B"), change(3, "C")], collections: collections)

    #expect(message.text.replacing("\u{A0}", with: " ") == "“A” is now called “New A”, “B” is now called “New B”, "
        + "and 1 other folder has a new name. 5 smart collections find fewer photos now: “C1” (1 fewer photo), "
        + "“C2” (2 fewer photos), “C3” (3 fewer photos), and 2 more.")
    #expect(message.collections == collections.map(\.reference))
}

/// Each rename is found by a check of the library folder. The folder of the other files is no reason for a
/// message, and what the user dismissed doesn't come back. At the end he changes the rules.
@MainActor
@Test func theRenameMessageTellsOnlyWhatIsNewAndStillTrue() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = "/Volumes/Test/Library"
    func photo(_ name: String, _ size: Int64) -> FileEntry {
        FileEntry(name: name, kind: .regularFile, fileSize: size, modifiedAt: 1_000)
    }
    let folders = [[photo("a.jpg", 100)], [photo("b.jpg", 200)], [photo("c.jpg", 300)]]
    func listing(_ names: [String]) -> [FileEntry] {
        [photo("r.jpg", 50)] + names.map { FileEntry(name: $0, kind: .directory) }
    }
    let nas = FakeFileSystem([root: listing(["Rome", "Oslo", "Misc"])])
    for (name, files) in zip(["Rome", "Oslo", "Misc"], folders) { nas.setListing(files, at: root + "/" + name) }
    func rename(_ old: String, to new: String, _ files: Int, listed: [String]) {
        nas.setListing(listing(listed), at: root)
        nas.setListing(folders[files], at: root + "/" + new)
        nas.setFailure(.notFound, at: root + "/" + old)
    }
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("catalog.sqlite"), fileSystem: nas, decoder: FakeDecoder())
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexScope.execute(.everything)
    _ = try await environment.indexer.runNextJob()
    let library = try #require(try environment.catalogStore.folders().first { $0.parentID == nil })
    let collections = try #require(environment.smartCollections)
    var references: [CollectionReference] = []
    for text in ["Rome", "Oslo"] {
        let saved = try collections.save(
            try RuleTree(.pathContains(try #require(PathText(text)))), as: CollectionName("Trips to \(text)"))
        references.append(try collections.collection(saved.id).reference)
    }
    let model = AppModel(openEnvironment: { environment }, browserStateStore: .ephemeral())
    await model.start()
    await model.readCollections()

    rename("Rome", to: "Italy", 0, listed: ["Italy", "Oslo", "Misc"])
    rename("Misc", to: "Other", 2, listed: ["Italy", "Oslo", "Other"])
    await model.checkFolders([library.id])
    await waitUntil { model.renamedCollectionsMessage != nil }
    #expect(model.renamedCollectionsMessage?.text.hasPrefix("“Rome” is now called “Italy”. The smart") == true)
    model.collections.renamed.dismiss()

    rename("Oslo", to: "Norway", 1, listed: ["Italy", "Norway", "Other"])
    await model.checkFolders([library.id])
    await waitUntil { model.renamedCollectionsMessage != nil }
    #expect(model.renamedCollectionsMessage?.collections == [references[1]])
    #expect(model.renamedCollectionsMessage?.text.hasPrefix("“Oslo” is now called “Norway”. The smart") == true)

    await model.editRules(of: references[1])
    let editor = try #require(model.collections.editor)
    editor.setRule(DraftRule(.path("o")), of: try #require(editor.draft.lines().last).id)
    model.saveEditedCollection()
    await model.newestChange?.value
    await waitUntil { model.renamedCollectionsMessage == nil }
    #expect(model.renamedCollectionsMessage == nil)
}

/// Counts one photo fewer for each renamed folder, or none. It can fail, or wait at the gate.
private final class FakeLosses: CollectionLossCatalog {
    let failure = Mutex(false)
    let losesNothing = Mutex(false)
    let gate = Mutex<AppTestGate?>(nil)
    let asked = Mutex(0)

    func collectionLosses(of renames: [FolderRenames]) async throws -> CollectionLosses {
        let changes = renames.folderChanges
        asked.withLock { $0 += 1 }
        await gate.withLock { $0 }?.wait()
        if failure.withLock({ $0 }) { throw CancellationError() }
        if losesNothing.withLock({ $0 }) { return CollectionLosses() }
        return CollectionLosses(
            collections: [.init(reference: CollectionReference(id: 1, name: nil), count: changes.count)],
            folderIDs: Set(changes.map(\.folderID)))
    }
}

@MainActor
@Test func dismissingKeepsWhatIsNotCountedYet() async throws {
    func change(_ id: Int64, _ from: String, _ to: String) throws -> FolderPathChange {
        FolderPathChange(folderID: id, from: try RelativePath(from), to: try RelativePath(to))
    }
    let fake = FakeLosses()
    let find = FindLosingCollections(catalog: fake)
    let renamed = RenamedCollections()
    let rome = try change(1, "L/Rome", "L/Italy")
    renamed.add([FolderRenames(newestCollectionID: 1, changes: [rome])], using: find) { _ in }
    await waitUntil { !renamed.losses.isEmpty }

    // Names and numbers change together, so a count that fails leaves both as they were.
    fake.failure.withLock { $0 = true }
    renamed.add([FolderRenames(newestCollectionID: 1, changes: [try change(1, "L/Italy", "L/Rome")])], using: find) { _ in }
    await waitUntil { fake.asked.withLock { $0 } == 2 }
    #expect(renamed.counted == [rome])

    fake.failure.withLock { $0 = false }
    let gate = AppTestGate()
    defer { gate.open() }
    fake.gate.withLock { $0 = gate }
    let oslo = try change(2, "L/Oslo", "L/Norway")
    renamed.add([FolderRenames(newestCollectionID: 1, changes: [oslo])], using: find) { _ in }
    renamed.dismiss()
    #expect(renamed.counted.isEmpty && renamed.losses.isEmpty)
    gate.open()
    await waitUntil { !renamed.losses.isEmpty }
    // Rome was renamed back after the message that the user dismissed.
    #expect(renamed.counted == [try change(1, "L/Italy", "L/Rome"), oslo])
}

/// The older count ends last, and knows only the first rename.
@MainActor
@Test func aCountThatANewerOneReplacedChangesNothing() async throws {
    let fake = FakeLosses()
    let gate = AppTestGate()
    defer { gate.open() }
    fake.gate.withLock { $0 = gate }
    let find = FindLosingCollections(catalog: fake)
    let renamed = RenamedCollections()
    let rome = FolderPathChange(folderID: 1, from: try RelativePath("L/Rome"), to: try RelativePath("L/Italy"))
    let oslo = FolderPathChange(folderID: 2, from: try RelativePath("L/Oslo"), to: try RelativePath("L/Norway"))
    renamed.add([FolderRenames(newestCollectionID: 1, changes: [rome])], using: find) { _ in }
    let older = renamed.counting
    await waitUntil { fake.asked.withLock { $0 } == 1 }

    fake.gate.withLock { $0 = nil }
    renamed.add([FolderRenames(newestCollectionID: 1, changes: [oslo])], using: find) { _ in }
    await renamed.counting?.value
    #expect(renamed.counted == [rome, oslo])
    gate.open()
    await older?.value

    #expect(renamed.counted == [rome, oslo])
}

@MainActor
@Test func aCollectionThatIMakeAfterTheRenameHasLostNothing() async throws {
    let fake = FakeLosses()
    fake.losesNothing.withLock { $0 = true }
    let renamed = RenamedCollections()
    let change = FolderPathChange(folderID: 1, from: try RelativePath("L/Rome"), to: try RelativePath("L/Italy"))
    let find = FindLosingCollections(catalog: fake)
    await withCheckedContinuation { counted in
        renamed.add([FolderRenames(newestCollectionID: 1, changes: [change])], using: find) { _ in counted.resume() }
    }

    fake.losesNothing.withLock { $0 = false }
    renamed.countAgain()
    // Counted after that one if it had been asked for.
    let oslo = FolderPathChange(folderID: 2, from: try RelativePath("L/Oslo"), to: try RelativePath("L/Norway"))
    renamed.add([FolderRenames(newestCollectionID: 1, changes: [oslo])], using: find) { _ in }
    await waitUntil { !renamed.losses.isEmpty }
    #expect(renamed.counted == [oslo])
}

/// "Rome or Oslo" is made between the two renames, so only the second one can take photos from it.
///
/// - Parameter isListRead: Whether the window had read the list of collections when the first rename was found.
@MainActor
@Test(arguments: [true, false])
func aCollectionThatIMakeAfterARenameIsNeverSaidToHaveLostPhotosToIt(isListRead: Bool) async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = "/Volumes/Test/Library"
    func photo(_ name: String, _ size: Int64) -> FileEntry {
        FileEntry(name: name, kind: .regularFile, fileSize: size, modifiedAt: 1_000)
    }
    let folders = [[photo("a.jpg", 100), photo("b.jpg", 150)], [photo("c.jpg", 200)]]
    func listing(_ names: [String]) -> [FileEntry] {
        [photo("r.jpg", 50)] + names.map { FileEntry(name: $0, kind: .directory) }
    }
    let nas = FakeFileSystem([root: listing(["Rome", "Oslo"])])
    for (name, files) in zip(["Rome", "Oslo"], folders) { nas.setListing(files, at: root + "/" + name) }
    func rename(_ old: String, to new: String, _ files: Int, listed: [String]) {
        nas.setListing(listing(listed), at: root)
        nas.setListing(folders[files], at: root + "/" + new)
        nas.setFailure(.notFound, at: root + "/" + old)
    }
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("catalog.sqlite"), fileSystem: nas, decoder: FakeDecoder())
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexScope.execute(.everything)
    _ = try await environment.indexer.runNextJob()
    let library = try #require(try environment.catalogStore.folders().first { $0.parentID == nil })
    let collections = try #require(environment.smartCollections)
    func save(_ name: String, _ texts: [String]) throws -> CollectionReference {
        let rules = try texts.map { CollectionRule.pathContains(try #require(PathText($0))) }
        let saved = try collections.save(try RuleTree(.any(rules)), as: CollectionName(name))
        return try collections.collection(saved.id).reference
    }
    let rome = try save("Trips to Rome", ["Rome"])
    let oslo = try save("Trips to Oslo", ["Oslo"])
    let model = AppModel(openEnvironment: { environment }, browserStateStore: .ephemeral())
    await model.start()
    if isListRead { await model.readCollections() }
    #expect((model.collections.tree != nil) == isListRead)

    rename("Rome", to: "Italy", 0, listed: ["Italy", "Oslo"])
    await model.checkFolders([library.id])
    await waitUntil { model.renamedCollectionsMessage != nil }
    model.duplicate(rome)
    await model.newestChange?.value
    await model.collections.renamed.counting?.value
    #expect(model.renamedCollectionsMessage?.collections == [rome])

    let either = try save("Rome or Oslo", ["Rome", "Oslo"])
    await model.readCollections()
    await model.collections.renamed.counting?.value
    #expect(model.renamedCollectionsMessage?.collections == [rome])

    rename("Oslo", to: "Norway", 1, listed: ["Italy", "Norway"])
    await model.checkFolders([library.id])
    await waitUntil { model.renamedCollectionsMessage?.text.contains("Norway") == true }

    #expect(model.renamedCollectionsMessage == RenamedCollectionsMessage(
        text: "“Rome” is now called “Italy” and “Oslo” is now called “Norway”. 3 smart collections find fewer "
            + "photos now: “Rome or Oslo” (1\u{A0}fewer\u{A0}photo), “Trips to Oslo” (1\u{A0}fewer\u{A0}photo), "
            + "and “Trips to Rome” (2\u{A0}fewer\u{A0}photos).",
        collections: [either, oslo, rome]))
}

/// What brings about the count that finds nothing after a rename.
enum CountThatFindsNothing: CaseIterable {
    /// The message is open, and the user changes the rules so that they find the photos again.
    case changedRules
    /// The list of collections is read again before the rename is counted.
    case overtakingRead
    /// The user dismisses the message before the rename is counted.
    case overtakingDismissal
}

/// A collection that the user makes later would otherwise count as having lost something.
@MainActor
@Test(arguments: CountThatFindsNothing.allCases)
func renamesThatTakeNoPhotosAreDoneWith(_ count: CountThatFindsNothing) async throws {
    let fake = FakeLosses()
    let renamed = RenamedCollections()
    let change = FolderPathChange(folderID: 1, from: try RelativePath("L/Rome"), to: try RelativePath("L/Italy"))
    let find = FindLosingCollections(catalog: fake)
    let add = { renamed.add([FolderRenames(newestCollectionID: 1, changes: [change])], using: find) { _ in } }
    if count == .changedRules {
        add()
        await renamed.counting?.value
        #expect(!renamed.losses.isEmpty)
    }
    fake.losesNothing.withLock { $0 = true }
    switch count {
    case .changedRules: renamed.countAgain()
    case .overtakingRead:
        add()
        renamed.countAgain()
    case .overtakingDismissal:
        add()
        renamed.dismiss()
    }
    await renamed.counting?.value

    fake.losesNothing.withLock { $0 = false }
    renamed.countAgain()
    await renamed.counting?.value

    #expect(renamed.losses.isEmpty && renamed.counted.isEmpty)
}
