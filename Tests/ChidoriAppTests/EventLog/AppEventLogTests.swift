// Covers "An index job is in the log" in features/app/event-log.feature: in the app as it is put
// together, and not with an indexer of the test's own.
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
