// Covers features/browsing/sort-order.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

private func makeDateModifiedStore() throws -> (FolderSortPreferenceStore, UserDefaults, String) {
    let suite = "chidori.date-modified-sort.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    return (FolderSortPreferenceStore(defaults: defaults), defaults, suite)
}

@MainActor
private func indexedDateModifiedLibrary(
    sortStore: FolderSortPreferenceStore
) async throws -> (environment: AppEnvironment, model: AppModel, directory: URL) {
    let directory = try makeTemporaryDirectory()
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library": [
            FileEntry(name: "old.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            FileEntry(name: "new.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 9_000),
            FileEntry(name: "middle.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 5_000),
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
        sortPreferenceStore: sortStore
    )
    await model.start()
    await model.selectFolder(1)
    return (environment, model, directory)
}

@MainActor
@Test func dateModifiedPreferenceSortsByTheFilesModificationDate() async throws {
    let (store, defaults, suite) = try makeDateModifiedStore()
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("dateModified", forKey: FolderSortPreferenceStore.defaultsKey)
    let (_, model, directory) = try await indexedDateModifiedLibrary(sortStore: store)
    defer { try? FileManager.default.removeItem(at: directory) }

    #expect(model.folderSortOrder.rawValue == "dateModified")
    #expect(model.folderContents?.items.map(\.displayName) == ["new.jpg", "middle.jpg", "old.jpg"])
}

@MainActor
@Test func appModelChoosesDateModifiedAndKeepsIt() async throws {
    let (store, defaults, suite) = try makeDateModifiedStore()
    defer { defaults.removePersistentDomain(forName: suite) }
    let (environment, model, directory) = try await indexedDateModifiedLibrary(sortStore: store)
    defer { try? FileManager.default.removeItem(at: directory) }
    #expect(model.folderSortOrder == .filename)

    await model.setFolderSortOrder(.dateModified)
    #expect(model.sortError == nil)
    #expect(model.folderSortOrder == .dateModified)
    #expect(store.load() == .dateModified)
    #expect(model.folderContents?.items.map(\.displayName) == ["new.jpg", "middle.jpg", "old.jpg"])

    let reopened = AppModel(openEnvironment: { environment }, sortPreferenceStore: store)
    await reopened.start()
    #expect(reopened.folderSortOrder == .dateModified)
    #expect(reopened.folderContents?.items.map(\.displayName) == ["new.jpg", "middle.jpg", "old.jpg"])
}
