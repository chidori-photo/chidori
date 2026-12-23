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
        UndoableChanges(store: catalog.database, keywords: catalog.database, writer: catalog.database)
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

/// The label came from another item, so no step of this one knows it.
@Test func redoGivesBackALabelThatAMatchBroughtAlong() async throws {
    let library = try await MoveLibrary.withPhoto()
    let changes = library.makeChanges()
    _ = try await changes.setColorLabels([library.item(inbox)], label: .red)
    _ = try await changes.setColorLabels([library.item(inbox)], label: nil)
    library.nas.move(inbox, to: archive)
    _ = try await library.rescan("Library/Archive", policy: .folderOpen)
    try library.label(archive, .blue)
    try await library.rescanAll()
    #expect(try library.labels(archive) == [.blue])

    _ = try await changes.undo()
    #expect(try library.labels(archive) == [.red])
    _ = try await changes.redo()
    #expect(try library.labels(archive) == [.blue])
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
        let changes = UndoableChanges(store: catalog, keywords: catalog, writer: catalog)
        let shown = try catalog.mediaItems(ids: [1])
        _ = try await changes.setColorLabels(shown, label: .red)
        _ = try await changes.addKeywords(rome(), to: shown)
        _ = try await changes.setColorLabels(shown, label: nil)
        _ = try await changes.undo()
    }
    let reopened = try CatalogDatabase(path: path)
    let changes = UndoableChanges(store: reopened, keywords: reopened, writer: reopened)
    #expect(await changes.state == .init())
    #expect(try await changes.undo() == nil)
    #expect(try await changes.redo() == nil)
    let item = try #require(try reopened.mediaItems(ids: [1]).first)
    #expect(item.colorLabel == .red && item.hasKeywords)
    #expect(try reopened.keywordTree().keywords.map(\.name.text) == ["Rome"])
}
