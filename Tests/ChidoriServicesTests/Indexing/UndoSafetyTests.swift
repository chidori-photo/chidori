// Covers "Moved and missing photos get back what they had" and the scenarios after it
// in features/labeling/undo.feature, with real rescans.
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

private func rome() throws -> [KeywordChoice] {
    [.new(KeywordPath(try KeywordName("Rome")), inside: nil)]
}

private extension MoveLibrary {
    func makeChanges() -> UndoableChanges {
        UndoableChanges(
            store: catalog.database, keywords: catalog.database, writer: catalog.database, newlyAnnotated: { _ in })
    }

    /// A photo in the inbox that a scheduled rescan has fingerprinted.
    static func withPhoto() async throws -> MoveLibrary {
        let library = try MoveLibrary()
        library.nas.addFolders("Library/Inbox", "Library/Archive")
        library.nas.addPhoto(inbox, "a")
        try await library.indexEverything()
        try await library.rescanAll()
        return library
    }
}

@Test(arguments: ["moved", "missing", "replaced"])
func undoFindsAPhotoWhereverItIsNow(what: String) async throws {
    let library = try await MoveLibrary.withPhoto()
    let changes = library.makeChanges()
    let old = try library.item(inbox)
    _ = try await changes.setColorLabels([old], label: .red)
    _ = try await changes.addKeywords(rome(), to: [old])
    switch what {
    case "moved": library.nas.move(inbox, to: archive)
    case "missing": library.nas.remove(inbox)
    default: library.nas.addPhoto(inbox, "b")
    }
    try await library.rescanAll()
    func now() throws -> MediaItem { try #require(try library.catalog.database.mediaItems(ids: [old.id]).first) }
    #expect(try now().isMissing == (what != "moved"))
    #expect(try now().colorLabel == .red && now().hasKeywords)

    for _ in 1...2 { #expect(try await changes.undo()?.undone.leftOutCount == 0) }
    #expect(try !now().isAnnotated)
    #expect(try library.keywords.all().keywords.isEmpty)
    for _ in 1...2 { #expect(try await changes.redo()?.undone.leftOutCount == 0) }
    #expect(try now().colorLabel == .red)
    #expect(try library.names(now()) == ["Rome"])
    if what == "replaced" { #expect(try !library.present(inbox).isAnnotated) }
}

/// Without a label or keywords, the item takes over the new photo.
@Test(arguments: ReplacementCheck.allCases)
func undoGivesNothingToThePhotoThatReplacedMine(check: ReplacementCheck) async throws {
    let library = try await MoveLibrary.withPhoto()
    let changes = library.makeChanges()
    _ = try await changes.setColorLabels([library.item(inbox)], label: .red)
    _ = try await changes.addKeywords(rome(), to: [library.item(inbox)])
    let keyword = try #require(try library.keywords.all().keywords.first)
    _ = try await changes.setColorLabels([library.item(inbox)], label: nil)
    _ = try await changes.removeKeyword(keyword.id, from: [library.item(inbox)])
    let old = try library.item(inbox)
    library.nas.addPhoto(inbox, "b")
    try await library.run(check)
    #expect(try library.item(inbox).id == old.id)

    for _ in 1...4 { #expect(try await changes.undo()?.undone.leftOutCount == 1) }
    #expect(try !library.item(inbox).isAnnotated)
}

@Test func aPhotoThatAMatchRemovedIsLeftOut() async throws {
    let library = try await MoveLibrary.withPhoto()
    let changes = library.makeChanges()
    let old = try library.item(inbox)
    library.nas.move(inbox, to: archive)
    _ = try await library.rescan("Library/Archive", policy: .folderOpen)
    let new = try library.item(archive)
    _ = try await changes.setColorLabels([new], label: .blue)
    _ = try await changes.addKeywords(rome(), to: [new])
    try await library.rescanAll()
    #expect(try library.item(archive).id == old.id)

    for _ in 1...2 {
        let undone = try #require(try await changes.undo())
        #expect(undone.undone.leftOutCount == 1)
        #expect(undone.undone.change.isEmpty)
    }
    #expect(try library.labels(archive) == [.blue])
    #expect(try library.names(archive) == [["Rome"]])
    #expect(await changes.state == .init())
}

/// A photo in the archive that was moved there from the inbox, before chidori has noticed
/// that: `old` is the missing item and `new` the one at the new place.
private struct MovedPhoto {
    let library: MoveLibrary
    let changes: UndoableChanges
    let old: Int64
    let new: Int64

    init() async throws {
        library = try await MoveLibrary.withPhoto()
        changes = library.makeChanges()
        old = try library.item(inbox).id
        library.nas.move(inbox, to: archive)
        _ = try await library.rescan("Library/Archive", policy: .folderOpen)
        new = try library.item(archive).id
    }

    func item(_ id: Int64) throws -> [MediaItem] { try library.catalog.database.mediaItems(ids: [id]) }

    func label(_ id: Int64, _ label: Label?) async throws {
        _ = try await changes.setColorLabels(item(id), label: label)
    }

    /// Gives an item Rome, or takes it away.
    func rome(_ id: Int64, _ isAdded: Bool = true) async throws {
        if isAdded {
            let known = try library.keywords.all().keywords.first
            _ = try await changes.addKeywords(known.map { [.existing($0.id)] } ?? ChidoriServicesTests.rome(), to: item(id))
        } else {
            let known = try #require(try library.keywords.all().keywords.first)
            _ = try await changes.removeKeyword(known.id, from: item(id))
        }
    }

    func match() async throws {
        try await library.rescanAll()
        #expect(try library.item(archive).id == old)
        #expect(try item(new).isEmpty)
    }

    /// What the photo has now.
    func has(_ label: Label?, _ names: Set<String>) throws -> Bool {
        try library.labels(archive) == [label] && library.names(archive) == [names]
    }
}

/// The user gave green to the new item and never took that back.
@Test func undoLeavesALabelThatAMatchBrought() async throws {
    let photo = try await MovedPhoto()
    try await photo.label(photo.old, .red)
    try await photo.label(photo.new, .green)
    try await photo.label(photo.old, nil)
    try await photo.match()
    for _ in 1...3 {
        let undone = try #require(try await photo.changes.undo())
        #expect(undone.undone.leftOutCount == 1)
        #expect(undone.undone.change.isEmpty)
        #expect(try photo.has(.green, []))
    }
}

/// Both items got the same label, so the photo looks as if the match had brought nothing.
/// If the new one got it in an earlier session, only the match knows about that.
@Test(arguments: [false, true])
func undoLeavesTheSameLabelFromBothItems(isEarlier: Bool) async throws {
    let photo = try await MovedPhoto()
    if isEarlier {
        _ = try photo.library.catalog.database.setMediaItemColorLabels(photo.item(photo.new), label: .red)
    } else {
        try await photo.label(photo.new, .red)
    }
    try await photo.label(photo.old, .red)
    try await photo.match()
    #expect(try await photo.changes.undo()?.undone.leftOutCount == 1)
    #expect(try photo.has(.red, []))
}

@Test(arguments: [false, true])
func undoLeavesAKeywordThatAMatchBroughtToo(isEarlier: Bool) async throws {
    let photo = try await MovedPhoto()
    if isEarlier {
        _ = try photo.library.keywords.add(rome(), to: photo.item(photo.new))
    } else {
        try await photo.rome(photo.new)
    }
    try await photo.rome(photo.old)
    try await photo.match()
    #expect(try await photo.changes.undo()?.undone.leftOutCount == 1)
    #expect(try photo.has(nil, ["Rome"]))
}

/// The keywords that only this step gave are taken away, and the photo counts once.
@Test func undoTakesAwayTheOtherKeywordsOfTheSamePhoto() async throws {
    let photo = try await MovedPhoto()
    let names = try ["Rome", "Family", "Beach"].map { KeywordChoice.new(KeywordPath(try KeywordName($0)), inside: nil) }
    _ = try await photo.changes.addKeywords(Array(names.prefix(2)), to: photo.item(photo.new))
    _ = try await photo.changes.addKeywords(names, to: photo.item(photo.old))
    try await photo.match()
    let undone = try #require(try await photo.changes.undo())
    #expect(undone.undone.leftOutCount == 1)
    #expect(undone.undone.change.itemIDs == [photo.old])
    #expect(try photo.has(nil, ["Rome", "Family"]))
    #expect(try await photo.changes.redo()?.undone.leftOutCount == 0)
    #expect(try photo.has(nil, ["Rome", "Family", "Beach"]))
}

/// A match between undo and redo: redo would clear the label and take Rome away again.
@Test func redoLeavesWhatAMatchBrought() async throws {
    let photo = try await MovedPhoto()
    try await photo.label(photo.new, .red)
    try await photo.rome(photo.new)
    try await photo.label(photo.old, .red)
    try await photo.rome(photo.old)
    try await photo.label(photo.old, nil)
    try await photo.rome(photo.old, false)
    _ = try await photo.changes.undo()
    _ = try await photo.changes.undo()
    try await photo.match()
    #expect(try await photo.changes.redo()?.undone.leftOutCount == 1)
    #expect(try await photo.changes.redo()?.undone.leftOutCount == 1)
    #expect(try photo.has(.red, ["Rome"]))
}

/// The match brought Rome before the deletion, and it comes back as "Rome 2".
@Test func undoLeavesAKeywordThatAMatchBroughtBeforeItWasDeleted() async throws {
    let photo = try await MovedPhoto()
    try await photo.rome(photo.new)
    try await photo.rome(photo.old)
    try await photo.match()
    let known = try photo.library.item("Library/Other/known.jpg")
    let deleted = try #require(try photo.library.keywords.all().keywords.first)
    _ = try await photo.changes.deleteKeyword(deleted.id)
    // Not through the history, so it is there for good.
    _ = try photo.library.keywords.add(rome(), to: [known])
    #expect(try await photo.changes.undo()?.undone.newNames.map(\.keywordID) == [deleted.id])
    #expect(try await photo.changes.undo()?.undone.leftOutCount == 1)
    #expect(try photo.has(nil, ["Rome 2"]))
    #expect(try photo.library.names(known) == ["Rome"])
}

/// From then on, what the match brought is like anything else that the photo has.
@Test func changesAfterAMatchAreUndoneAsUsual() async throws {
    let photo = try await MovedPhoto()
    try await photo.label(photo.new, .green)
    try await photo.rome(photo.new)
    try await photo.match()
    try await photo.label(photo.old, nil)
    try await photo.rome(photo.old, false)
    try await photo.label(photo.old, .green)
    try await photo.rome(photo.old)
    let states: [(Label?, Set<String>)] = [(.green, []), (nil, []), (nil, ["Rome"]), (.green, ["Rome"])]
    for _ in 1...2 {
        for expected in states {
            #expect(try await photo.changes.undo()?.undone.leftOutCount == 0)
            #expect(try photo.has(expected.0, expected.1))
        }
        for _ in 1...4 { #expect(try await photo.changes.redo()?.undone.leftOutCount == 0) }
        #expect(try photo.has(.green, ["Rome"]))
    }
}

@Test func quittingEndsUndoButKeepsTheChanges() async throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-undo-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appendingPathComponent("catalog.sqlite").path
    do {
        let catalog = try CatalogDatabase(path: path)
        let root = try catalog.addRootFolder(AddRootFolderCommand(
            volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
            rootPath: try RelativePath("Library")
        ))
        try catalog.upsertMediaItems([MediaItemDraft(
            volumeID: root.volumeID, folderID: root.id, kind: .photo, path: RelativePath("Library/a.jpg"),
            metadata: .photo(PhotoMetadata(width: 1, height: 1)), fileSize: 1, modifiedAt: 1, dateAdded: 1
        )])
        let changes = UndoableChanges(
            store: catalog, keywords: catalog, writer: catalog, newlyAnnotated: { _ in })
        let shown = try catalog.mediaItems(ids: [1])
        _ = try await changes.setColorLabels(shown, label: .red)
        _ = try await changes.addKeywords(rome(), to: shown)
        _ = try await changes.setColorLabels(shown, label: nil)
        _ = try await changes.undo()
    }
    let reopened = try CatalogDatabase(path: path)
    let changes = UndoableChanges(
        store: reopened, keywords: reopened, writer: reopened, newlyAnnotated: { _ in })
    #expect(await changes.state == .init())
    #expect(try await changes.undo() == nil)
    #expect(try await changes.redo() == nil)
    let item = try #require(try reopened.mediaItems(ids: [1]).first)
    #expect(item.colorLabel == .red && item.hasKeywords)
    #expect(try reopened.keywordTree().keywords.map(\.name.text) == ["Rome"])
}
