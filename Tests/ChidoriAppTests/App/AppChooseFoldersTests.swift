// Covers the folder choice in features/indexing/indexing-flow.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

private let rootPath = "/Volumes/Test/Library"

private func photo(_ name: String) -> FileEntry {
    FileEntry(name: name, kind: .regularFile, fileSize: 100, modifiedAt: 1_000)
}

/// A library with a root folder, where the picker returns `names` inside it.
@MainActor
private func openLibrary(
    in directory: URL,
    choosing names: [String],
    mountPath: String? = "/Volumes/Test"
) async throws -> (model: AppModel, picker: FakeFolderPicker) {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    var outcomes: [String: Result<FolderLocation, FolderLocationError>] = [:]
    var listing: [String: [FileEntry]] = [:]
    for name in names {
        let path = "\(rootPath)/\(name)"
        outcomes[path] = .success(FolderLocation(
            volumeIdentity: identity,
            relativePath: try RelativePath("Library/\(name)")
        ))
        listing[path] = [photo("\(name).jpg")]
    }
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: FakeFileSystem(listing),
        mountResolver: FakeMountResolver(path: mountPath),
        folderLocationResolver: FakeFolderLocationResolver(outcomes: outcomes)
    )
    try addLibraryRoot(to: environment)
    let picker = FakeFolderPicker(multiple: [
        names.map { URL(fileURLWithPath: "\(rootPath)/\($0)", isDirectory: true) },
    ])
    let model = AppModel(
        openEnvironment: { environment },
        folderPicker: picker,
        pollInterval: .milliseconds(5)
    )
    await model.start()
    return (model, picker)
}

@MainActor
@Test func choosingFoldersStartsInTheRootFolder() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let (model, picker) = try await openLibrary(in: directory, choosing: ["Trip"])

    await model.chooseFoldersToIndex()
    #expect(picker.rootURLs.map(\.path) == [rootPath])
}

@MainActor
@Test func choosingFoldersWithoutTheVolumeExplainsItInstead() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let (model, picker) = try await openLibrary(in: directory, choosing: ["Trip"], mountPath: nil)

    await model.chooseFoldersToIndex()
    #expect(picker.multipleCallCount == 0)
    #expect(model.indexingError == .volumeUnavailable)
    #expect(!model.isChoosingIndexFolders)
}

@MainActor
@Test func firstChosenFolderOpensSoItsPhotosAppear() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    // They are indexed in the order of the tree, whatever order the picker returns.
    let (model, _) = try await openLibrary(in: directory, choosing: ["Trip", "Archive"])
    #expect(model.folderContents?.folder?.displayName == "Library")

    await model.chooseFoldersToIndex()
    #expect(model.indexingError == nil)
    #expect(model.folderContents?.folder?.displayName == "Archive")
    #expect(model.folderContents?.items.map(\.displayName) == ["Archive.jpg"])
}

/// Holds up the scope choice until the test calls `finish`.
private final class HeldLocationResolver: FolderLocationResolver, Sendable {
    private let gate = ReadGate()
    private let result: FolderLocation

    init(_ result: FolderLocation) {
        self.result = result
    }

    var hasStarted: Bool { gate.didEnter }

    func finish() {
        gate.release()
    }

    func location(forFolderAtPath path: String) throws -> FolderLocation {
        gate.pass()
        return result
    }
}

@MainActor
@Test func folderOpenedInTheMeantimeStaysOpen() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let resolver = HeldLocationResolver(FolderLocation(
        volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
        relativePath: try RelativePath("Library/Trip")
    ))
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: FakeFileSystem(["\(rootPath)/Trip": [photo("Trip.jpg")]]),
        folderLocationResolver: resolver
    )
    try addLibraryRoot(to: environment)
    let picker = FakeFolderPicker(multiple: [
        [URL(fileURLWithPath: "\(rootPath)/Trip", isDirectory: true)],
    ])
    let model = AppModel(
        openEnvironment: { environment },
        folderPicker: picker,
        pollInterval: .milliseconds(5)
    )
    await model.start()
    let rootID = try #require(model.selectedFolderID)

    let choosing = Task { await model.chooseFoldersToIndex() }
    await waitUntil { resolver.hasStarted }
    await model.selectFolder(rootID)
    resolver.finish()
    await choosing.value
    #expect(model.indexingError == nil)
    #expect(model.folderRows.contains { $0.folder.displayName == "Trip" })
    #expect(model.folderContents?.folder?.id == rootID)
}

@Test func pickerKeepsTheWayBackToTheRootOpen() {
    #expect(IndexFolderPosition.inside.isEnabledInPicker)
    #expect(IndexFolderPosition.root.isEnabledInPicker)
    #expect(IndexFolderPosition.above.isEnabledInPicker)
    #expect(!IndexFolderPosition.outside.isEnabledInPicker)

    #expect(IndexFolderPosition.inside.problem == nil)
    #expect(IndexFolderPosition.root.problem == .invalidSelection)
    #expect(IndexFolderPosition.above.problem == .notUnderRoot)
    #expect(IndexFolderPosition.outside.problem == .notUnderRoot)
}

@Test func onlyFoldersInsideTheRootCanBeChosen() {
    func position(_ path: String) -> IndexFolderPosition {
        IndexFolderPosition(
            of: URL(fileURLWithPath: path, isDirectory: true),
            root: URL(fileURLWithPath: rootPath, isDirectory: true)
        )
    }
    #expect(position("/Volumes/Test/Library/Trip/Day 1") == .inside)
    #expect(position("/volumes/test/library/Trip") == .inside)
    #expect(position("/Volumes/Test/Library") == .root)
    #expect(position("/Volumes/Test") == .above)
    #expect(position("/Volumes/Test/Library 2") == .outside)
    #expect(position("/Volumes/Other/Library/Trip") == .outside)
}

/// Without folders that couldn't be read, all that aren't indexed can be chosen.
private func coverage(indexed: Int, stale: Int = 0, notIndexed: Int = 0) throws -> IndexCoverage {
    try IndexCoverage(
        rootID: 1,
        indexedFolderCount: indexed,
        indexingFolderCount: 0,
        staleFolderCount: stale,
        notIndexedFolderCount: notIndexed,
        activeJob: nil,
        left: notIndexed > 0 ? .folders : stale > 0 ? .onlyProblems : .nothing
    )
}

@Test func selectionIsSuggestedUntilNothingInItIsLeft() throws {
    let left = LibraryIndexAction.indexFolders(FoldersToIndex(ids: [2], hasUnfinished: true))
    let done = LibraryIndexAction.indexFolders(FoldersToIndex(ids: [2], hasUnfinished: false))

    let fresh = LibraryIndexActions(coverage: try coverage(indexed: 0, notIndexed: 1), selection: left)
    #expect(fresh.primary == left)
    #expect(fresh.more == [.chooseFolders, .indexEverything])

    let partial = try coverage(indexed: 3, stale: 1, notIndexed: 1)
    let partialLeft = LibraryIndexActions(coverage: partial, selection: left)
    #expect(partialLeft.primary == left)
    #expect(partialLeft.more == [.chooseFolders, .checkForChanges, .indexRemaining, .reindexEverything])
    let partialDone = LibraryIndexActions(coverage: partial, selection: done)
    // Other folders are left.
    #expect(partialDone.primary == .chooseFolders)
    #expect(partialDone.more == [.checkForChanges, .indexRemaining, .reindexEverything])
    // chidori checks those that may have changed by itself, so nothing is left to choose.
    let changed = LibraryIndexActions(coverage: try coverage(indexed: 3, stale: 1), selection: done)
    #expect(changed.primary == nil)

    let complete = LibraryIndexActions(coverage: try coverage(indexed: 5), selection: done)
    #expect(complete.primary == nil)
    #expect(complete.more == [.chooseFolders, .checkForChanges, .reindexEverything])
}

/// The root folder is open until I open another one, and the library is indexed in
/// groups of folders (decision 0015). So the whole library is never suggested.
@Test func selectedRootFolderIsNotSuggested() throws {
    let fresh = LibraryIndexActions(
        coverage: try coverage(indexed: 0, notIndexed: 3), selection: .indexEverything
    )
    #expect(fresh.primary == .chooseFolders)
    #expect(fresh.more == [.indexEverything])
    let partial = LibraryIndexActions(
        coverage: try coverage(indexed: 1, notIndexed: 3), selection: .indexRemaining
    )
    #expect(partial.primary == .chooseFolders)
    #expect(partial.more == [.checkForChanges, .indexRemaining, .reindexEverything])
}

@Test func choosingFoldersIsSuggestedWhenOnlyAMissingFolderIsSelected() throws {
    let actions = LibraryIndexActions(coverage: try coverage(indexed: 0, notIndexed: 1))
    #expect(actions.primary == .chooseFolders)
    #expect(actions.more == [.indexEverything])
}

@Test func onlyActionsThatMayReadTheWholeLibraryAskFirst() {
    #expect(LibraryIndexAction.indexEverything.needsConfirmation)
    #expect(LibraryIndexAction.reindexEverything.needsConfirmation)
    #expect(LibraryIndexAction.indexRemaining.needsConfirmation)
    #expect(!LibraryIndexAction.chooseFolders.needsConfirmation)
    #expect(!LibraryIndexAction.checkForChanges.needsConfirmation)
}
