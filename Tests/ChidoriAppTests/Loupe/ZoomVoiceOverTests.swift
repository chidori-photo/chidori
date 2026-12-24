// Scenario: What VoiceOver reads in features/browsing/loupe-view.feature.
#if DEBUG
import Testing
@testable import ChidoriApp

extension WindowTests {
    @Test func voiceOverSaysHowThePhotoIsZoomed() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel())
        defer { app.close() }
        try await app.select("beach.jpg")
        app.model.openLoupe()
        await waitUntil { app.largePhoto?.accessibilityLabel()?.hasPrefix("beach.jpg") == true }
        let photo = try #require(app.largePhoto)
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        _ = await announcements.said(in: app)
        func value() -> String? { ExposedElement(photo).value }
        #expect(value() == "Zoomed to fit")

        #expect(photo.accessibilityPerformPress())
        #expect(await announcements.said(in: app) == ["Zoomed to 100%"])
        #expect(value() == "Zoomed to 100%")
        app.model.toggleLoupeZoom()
        #expect(await announcements.said(in: app) == ["Zoomed to fit"])
        #expect(value() == "Zoomed to fit")

        // A video has no zoom.
        try await app.select("clip.mkv")
        #expect(value() == nil)
        _ = await announcements.said(in: app)
        app.model.toggleLoupeZoom()
        #expect(await announcements.said(in: app) == [])
    }
}
#endif
