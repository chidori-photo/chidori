// Covers the window's part of features/indexing/name-conflicts.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

private let rootPath = "/Volumes/Test/Library"

private func directory(_ name: String) -> FileEntry {
    FileEntry(name: name, kind: .directory)
}

private func photo(_ name: String) -> FileEntry {
    FileEntry(name: name, kind: .regularFile, fileSize: 100, modifiedAt: 1_000)
}

@MainActor
private func openLibrary(in directory: URL, _ fileSystem: FakeFileSystem) async throws -> AppModel {
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem
    )
    try addLibraryRoot(to: environment)
    let model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
    await model.start()
    await model.indexEverything()
    return model
}

@MainActor
@Test func pairsAreShownUntilTheyAreFixed() async throws {
    let temporary = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: temporary) }
    let fileSystem = FakeFileSystem([
        rootPath: [directory("Trip"), directory("trip"), photo("IMG.jpg"), photo("img.jpg")],
        rootPath + "/Trip": [photo("a.jpg")],
    ])
    let model = try await openLibrary(in: temporary, fileSystem)

    #expect(model.indexingError == nil)
    #expect(model.currentSnapshot?.coverage?.isComplete == true)
    let conflicts = try #require(model.currentSnapshot?.coverage?.nameConflicts)
    #expect(conflicts.map(\.kind) == [.file, .folder])
    #expect(conflicts.map(\.otherName) == ["img.jpg", "trip"])

    // Opening the folder above them notices the fix.
    fileSystem.setListing([directory("Trip"), photo("IMG.jpg")], at: rootPath)
    let rootID = try #require(model.folderRows.first?.folder.id)
    await model.selectFolder(rootID)
    #expect(model.currentSnapshot?.coverage?.nameConflicts == [])
}

@MainActor
@Test func openFolderShowsItsNewName() async throws {
    let temporary = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: temporary) }
    let fileSystem = FakeFileSystem([
        rootPath: [directory("Trip"), directory("Other")],
        rootPath + "/Trip": [photo("a.jpg")],
    ])
    let model = try await openLibrary(in: temporary, fileSystem)
    let trip = try #require(model.folderRows.first { $0.folder.displayName == "Trip" })
    await model.selectFolder(trip.folder.id)
    let itemID = try #require(model.folderContents?.items.first?.id)

    // Something else than opening the folder notices the new name.
    fileSystem.setListing([directory("TRIP"), directory("Other")], at: rootPath)
    fileSystem.setListing([photo("a.jpg")], at: rootPath + "/TRIP")
    let environment = try #require(model.environment)
    _ = try await environment.indexer.rescanFolder(1)
    await model.loadLibrary(using: environment, refreshing: .folderList)

    #expect(model.selectedFolderID == trip.folder.id)
    #expect(model.folderContents?.folder?.displayName == "TRIP")
    #expect(model.folderContents?.items.map(\.id) == [itemID])
    #expect(model.folderContents?.items.first?.path.displayPath == "Library/TRIP/a.jpg")
}

@Test func pairTextNamesBothSpellings() throws {
    #expect(LibrarySummaryText.nameConflictsText(count: 1) == "1 name exists in two spellings")
    #expect(LibrarySummaryText.nameConflictsText(count: 2) == "2 names exist in two spellings")

    let trip = NameConflict(
        kind: .folder, path: try RelativePath("Library/Trip"), otherName: "trip"
    )
    #expect(LibrarySummaryText.otherNameText(trip) == "also “trip”")
    #expect(LibrarySummaryText.nameConflictLabel(trip)
        == "Folder Library/Trip. Its other spelling is trip.")

    let cafe = NameConflict(
        kind: .file, path: try RelativePath("Library/Caf\u{00E9}.jpg"), otherName: "Cafe\u{0301}.jpg"
    )
    #expect(LibrarySummaryText.otherNameText(cafe)
        == "also “Café.jpg”, which looks the same but is stored differently")
    #expect(LibrarySummaryText.nameConflictLabel(cafe)
        == "File Library/Café.jpg. Its other spelling is Café.jpg, which looks the same but is stored differently.")
}
