// Covers failed folders and abandoning in features/indexing/indexing-flow.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let rootPath = "/Volumes/Test/Library"

/// An opened library with the folders `Bad1` to `Bad5` and `Good`.
@MainActor
private struct OpenedLibrary {
    let model: AppModel
    let fileSystem: FakeFileSystem
    let environment: AppEnvironment

    init(directory: URL, failing names: [String], error: FileSystemError) async throws {
        let folders = (1...5).map { "Bad\($0)" } + ["Good"]
        var listing = [
            rootPath: folders.map { FileEntry(name: $0, kind: .directory, modifiedAt: 1_000) },
        ]
        for name in folders {
            listing[rootPath + "/" + name] = [
                FileEntry(name: "photo.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            ]
        }
        fileSystem = FakeFileSystem(listing)
        for name in names {
            fileSystem.setFailure(error, at: rootPath + "/" + name)
        }
        let environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: fileSystem
        )
        self.environment = environment
        try addLibraryRoot(to: environment)
        model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
        await model.start()
    }

    var coverage: IndexCoverage? {
        guard case .ready(let snapshot) = model.libraryState else {
            return nil
        }
        return snapshot.coverage
    }

    var failedNames: [String]? { coverage?.failedFolders.map(\.displayName) }
}

@MainActor
@Test func failedFoldersAreShownAndCanBeRetried() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = try await OpenedLibrary(
        directory: directory,
        failing: ["Bad2"],
        error: .permissionDenied
    )

    await library.model.indexEverything()
    #expect(library.model.indexingError == nil)
    #expect(library.coverage?.activeJob == nil)
    #expect(library.failedNames == ["Bad2"])
    #expect(library.coverage?.failedFolders.first?.failure == .permissionDenied)
    #expect(library.coverage?.indexedFolderCount == 6)

    library.fileSystem.setFailure(nil, at: rootPath + "/Bad2")
    library.fileSystem.resetCalls()
    await library.model.retryFailedFolders()
    #expect(library.fileSystem.listedPaths == [rootPath + "/Bad2"])
    #expect(library.failedNames == [])
    #expect(library.coverage?.isComplete == true)
}

@MainActor
@Test func oneFolderCanBeTriedAgainWhereItIsShown() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = try await OpenedLibrary(
        directory: directory,
        failing: ["Bad2", "Bad4"],
        error: .permissionDenied
    )
    await library.model.indexEverything()
    let failed = try #require(library.coverage?.failedFolders.first)
    await library.model.selectFolder(failed.id)
    let shown = try #require(library.model.folderContents)
    #expect(LibrarySummaryText.folderStateText(shown.folder) == "Couldn't be read")

    library.fileSystem.setFailure(nil, at: rootPath + "/Bad2")
    library.fileSystem.resetCalls()
    await library.model.retryFolder(failed.id)
    #expect(library.fileSystem.listedPaths == [rootPath + "/Bad2"])
    #expect(library.failedNames == ["Bad4"])
    #expect(library.model.folderContents?.folder.indexState == .indexed)
}

@Test(arguments: [
    (FolderFailure.permissionDenied, "permission"),
    (.unreadable, "damaged"),
    (.timedOut, "too long"),
])
func failedFolderSaysWhyAndWhatToDo(failure: FolderFailure, reason: String) {
    let text = LibrarySummaryText.failureNotice(failure, showsItems: false)
    #expect(text.contains(reason))
    #expect(text.contains("try again"))
    #expect(!text.contains("earlier"))
    // Photos from an earlier time stay visible, so the notice explains them.
    #expect(LibrarySummaryText.failureNotice(failure, showsItems: true).contains("earlier"))
}

@Test func missingFolderIsNotCalledUnreadable() throws {
    func text(isMissing: Bool) throws -> String {
        LibrarySummaryText.folderStateText(Folder(
            id: 2,
            volumeID: 1,
            parentID: 1,
            path: try RelativePath("Library/A"),
            indexState: .stale,
            failure: .timedOut,
            isMissing: isMissing
        ))
    }
    #expect(try text(isMissing: true) == "Missing")
    #expect(try text(isMissing: false) == "Couldn't be read")
}

@MainActor
@Test func pausedJobCanBeAbandonedToIndexAnotherFolder() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = try await OpenedLibrary(
        directory: directory,
        failing: (1...5).map { "Bad\($0)" },
        error: .permissionDenied
    )
    let model = library.model
    await model.indexEverything()
    #expect(model.indexingError == .tooManyFolderFailures)
    #expect(library.coverage?.activeJob?.status == .interrupted)
    #expect(library.failedNames?.count == 5)

    await model.abandonIndexing()
    #expect(model.indexingError == nil)
    #expect(library.coverage?.activeJob == nil)
    #expect(library.coverage?.indexedFolderCount == 1)

    let good = try #require(model.folderRows.first { $0.folder.displayName == "Good" })
    #expect(good.folder.indexState == .notIndexed)
    await model.indexFolder(good.folder.id)
    #expect(model.indexingError == nil)
    #expect(library.coverage?.indexedFolderCount == 2)
}

@Test func failedFolderTextNamesTheFolderAndTheReason() throws {
    #expect(LibrarySummaryText.failedFoldersText(count: 1) == "1 folder couldn't be read")
    #expect(LibrarySummaryText.failedFoldersText(count: 2) == "2 folders couldn't be read")
    let reasons = FolderFailure.allCases.map(LibrarySummaryText.failureText)
    #expect(Set(reasons).count == FolderFailure.allCases.count)

    let folder = Folder(
        id: 2,
        volumeID: 1,
        parentID: 1,
        path: try RelativePath("Library/A"),
        indexState: .notIndexed,
        failure: .permissionDenied
    )
    #expect(LibrarySummaryText.failedFolderLabel(folder) == "Library/A. No permission to open it.")
}
