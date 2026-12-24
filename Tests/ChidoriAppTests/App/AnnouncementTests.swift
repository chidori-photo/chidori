// Rule: VoiceOver says at once what belongs together in features/app/voiceover.feature.
#if DEBUG
import Testing
@testable import ChidoriApp

extension WindowTests {
    @Test func whatHappensTogetherIsSaidAtOnce() async throws {
        var said: [String] = []
        Announcement.flush()
        Announcement.onPost = { said.append($0) }
        defer { Announcement.onPost = nil }
        func select(_ name: String) { Announcement.post("\(name) selected", isLast: true) }

        select("beach.jpg")
        Announcement.post("Filter shows 1 of 7 photos")
        // As while an arrow key is held down.
        select("sunset.jpg")
        Announcement.post("Couldn't save it.")
        await waitUntil { !said.isEmpty }
        #expect(said == ["Filter shows 1 of 7 photos. Couldn't save it. sunset.jpg selected."])
        // The next one is on its own.
        select("clip.mkv")
        await waitUntil { said.count > 1 }
        #expect(said.last == "clip.mkv selected")
    }

    @Test func voiceOverSaysTheFilterAndTheSelectionAtOnce() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel())
        defer { app.close() }
        try await app.select("beach.jpg")
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        app.model.toggleFilterLabel(.yellow)
        await app.model.waitForFilter()
        #expect(await announcements.said(in: app) == ["Filter shows 1 of 7 photos. sunset.jpg selected."])
    }
}
#endif
