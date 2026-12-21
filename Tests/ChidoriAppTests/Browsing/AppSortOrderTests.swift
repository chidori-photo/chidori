import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private func makeSortStore() throws -> (FolderSortPreferenceStore, UserDefaults, String) {
    let suite = "chidori.sort-order.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    return (FolderSortPreferenceStore(defaults: defaults), defaults, suite)
}

@Test func folderSortTextNamesAndPreferenceStoreRoundTrip() throws {
    #expect(FolderSortText.name(for: .filename) == "Filename")
    #expect(FolderSortText.name(for: .captureDate) == "Capture Date")
    #expect(FolderSortText.name(for: .dateAdded) == "Date Added")
    #expect(FolderSortText.name(for: .random) == "Random")

    let (store, defaults, suite) = try makeSortStore()
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(store.load() == .filename)
    store.save(.dateAdded)
    #expect(store.load() == .dateAdded)
    defaults.set("bogus", forKey: FolderSortPreferenceStore.defaultsKey)
    #expect(store.load() == .filename)
}

@MainActor
private func indexedSortLibrary(
    sortStore: FolderSortPreferenceStore
) async throws -> (
    environment: AppEnvironment,
    model: AppModel,
    itemIDs: [Int64],
    directory: URL
) {
    let directory = try makeTemporaryDirectory()
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library": [
            FileEntry(name: "z.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            FileEntry(name: "b.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexScope.execute(.everything)
    _ = try await environment.indexer.runNextJob()
    let model = AppModel(
        openEnvironment: { environment },
        sortPreferenceStore: sortStore,
        reshuffleSeedProvider: { 42 }
    )
    await model.start()
    await model.selectFolder(1)
    let ids = try environment.catalogStore.mediaItemIDs(inFolder: 1, sortedBy: .filename)
    return (environment, model, ids, directory)
}

@MainActor
@Test func appModelChangesAndPersistsSortOrderPreservingSelection() async throws {
    let (store, defaults, suite) = try makeSortStore()
    defer { defaults.removePersistentDomain(forName: suite) }
    let (environment, model, itemIDs, directory) = try await indexedSortLibrary(sortStore: store)
    defer { try? FileManager.default.removeItem(at: directory) }

    #expect(model.folderSortOrder == .filename)
    let names = try #require(model.folderContents?.items.map(\.displayName))
    #expect(names == ["a.jpg", "b.jpg", "z.jpg"])
    #expect(model.folderContents?.snapshot.itemIDs == itemIDs)

    let selectedID = try #require(itemIDs.dropFirst().first)
    model.selectItem(selectedID)
    await model.setFolderSortOrder(.random)
    #expect(model.sortError == nil)
    #expect(model.folderSortOrder == .random)
    #expect(store.load() == .random)
    let expectedRandom = try environment.catalogStore.mediaItemIDs(inFolder: 1, sortedBy: .random)
    #expect(model.folderContents?.snapshot.itemIDs == expectedRandom)
    #expect(model.folderContents?.items.map(\.id) == expectedRandom)
    #expect(model.selectedItemID == selectedID)
    #expect(model.folderContents?.items.contains { $0.id == selectedID } == true)

    let reopened = AppModel(openEnvironment: { environment }, sortPreferenceStore: store)
    await reopened.start()
    #expect(reopened.folderSortOrder == .random)
    #expect(reopened.folderContents?.snapshot.itemIDs == expectedRandom)
}

@MainActor
@Test func appModelReshuffleAssignsNewKeysWithoutChangingIdentity() async throws {
    let (store, defaults, suite) = try makeSortStore()
    defer { defaults.removePersistentDomain(forName: suite) }
    let (environment, model, itemIDs, directory) = try await indexedSortLibrary(sortStore: store)
    defer { try? FileManager.default.removeItem(at: directory) }

    let before = Dictionary(
        uniqueKeysWithValues: try environment.catalogStore.mediaItems(ids: itemIDs)
            .map { ($0.id, $0.randomKey) }
    )
    let selectedID = try #require(itemIDs.first)
    model.selectItem(selectedID)

    await model.reshuffleCurrentFolder()
    #expect(model.sortError == nil)
    #expect(model.folderSortOrder == .random)
    #expect(store.load() == .random)
    #expect(model.selectedItemID == selectedID)

    let after = try environment.catalogStore.mediaItems(ids: itemIDs)
    #expect(Set(after.map(\.id)) == Set(itemIDs))
    #expect(after.allSatisfy { $0.randomKey != before[$0.id] })
    let expectedOrder = try environment.catalogStore.mediaItemIDs(inFolder: 1, sortedBy: .random)
    #expect(model.folderContents?.snapshot.itemIDs == expectedOrder)
    #expect(model.folderContents?.items.map(\.id) == expectedOrder)
}
