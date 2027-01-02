// Covers "An index job is in the log" and "A backup is in the log" in
// features/app/event-log.feature: in the app as it is put together, and not with services of the
// test's own.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

@MainActor
@Test func theAppsIndexJobsAreInTheLog() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FakeEventLogStore()
    let log = EventLog(clock: FakeClock(), failed: { _ in }, openStore: { _ in store })
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: FakeFileSystem(["/Volumes/Test/Library": []]),
        eventLog: log)
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexScope.execute(.everything)

    #expect(try await environment.indexer.runNextJob() != nil)
    await log.waitUntilSaved()

    #expect(store.events.map(\.kind) == ["check.index"])
    #expect(store.events.map(\.state) == [.done])
}

@MainActor
@Test func theAppsBackupsAreInTheLog() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FakeEventLogStore()
    let log = EventLog(clock: FakeClock(), failed: { _ in }, openStore: { _ in store })
    // What stands for iCloud Drive.
    try FileManager.default.createDirectory(
        at: directory.appendingPathComponent("icloud"), withIntermediateDirectories: false)
    let environment = try AppEnvironment.open(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        thumbnailCacheDirectoryURL: nil,
        observeMemoryPressure: { _ in 0 },
        backupStores: CatalogBackupStores.inside(directory, isSignedIn: true),
        eventLog: log)
    try addLibraryRoot(to: environment)
    let backups = try #require(environment.catalogBackups)
    await backups.setCopiesToICloud(true)

    #expect(await backups.backUp())
    await log.waitUntilSaved()

    #expect(store.events.map(\.kind) == ["backup.icloud"])
    #expect(store.events.map(\.state) == [.done])
}
