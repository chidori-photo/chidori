// Scenario: VoiceOver says that the NAS is gone or back in
// features/indexing/volume-status.feature.
#if DEBUG
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Chooses Check Volume Again, and returns once the library was read again.
@MainActor
private func check(_ model: AppModel) async throws {
    try #require(model.canPerform(.checkVolume))
    // The action doesn't wait for the answer, but a refresh counts this up at its start.
    let before = model.mediaActionRevision
    model.perform(.checkVolume)
    await waitUntil { model.mediaActionRevision > before && model.pendingRefresh.isEmpty }
}

extension WindowTests {
    @Test(arguments: [false, true])
    func voiceOverSaysThatTheVolumeIsGoneOrBack(isBackAtTheCheck: Bool) async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let resolver = MutableMountResolver("/Volumes/Test")
        let environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: FakeFileSystem(["/Volumes/Test/Library": []]),
            mountResolver: resolver
        )
        try addLibraryRoot(to: environment)
        let model = AppModel(openEnvironment: { environment }, scheduledRescansEnabled: false)
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        let app = await HostedApp(model)
        defer { app.close() }
        await waitUntil { model.currentSnapshot?.volumeStatus?.availability == .available }
        #expect(await announcements.said(in: app) == [], "it is there when chidori opens")
        let gone = LibrarySummaryText.volumeText(.unavailable)

        resolver.setPath(nil)
        await model.refreshLibrary()
        #expect(await announcements.said(in: app) == [gone])
        await model.refreshLibrary()
        #expect(await announcements.said(in: app) == [])

        try await check(model)
        #expect(await announcements.said(in: app) == [gone])

        resolver.setPath("/Volumes/Test")
        if isBackAtTheCheck {
            try await check(model)
        } else {
            await model.refreshLibrary()
        }
        #expect(await announcements.said(in: app) == ["Volume available"])
        await model.refreshLibrary()
        #expect(await announcements.said(in: app) == [])

        // A try that fails because of it says both at once.
        resolver.setPath(nil)
        await model.indexEverything()
        let error = try #require(model.indexingError).userMessage
        let said = await announcements.said(in: app)
        #expect(said.count == 1)
        #expect(said.joined().contains(gone) && said.joined().contains(error))
    }
}
#endif
