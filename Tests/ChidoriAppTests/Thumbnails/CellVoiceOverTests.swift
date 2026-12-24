// Scenario: VoiceOver reads a photo once in features/thumbnails/thumbnail-cells.feature.
#if DEBUG
import AppKit
import Testing
@testable import ChidoriApp

extension WindowTests {
    @Test func voiceOverReadsEachPhotoOfTheGridAndTheFilmstripOnce() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: 1_440, height: 848))
        defer { app.close() }
        for photos in [try app.grid(), try #require(app.filmstrip)] {
            // The list itself has a name too.
            let read = ExposedElement(photos).children.flatMap(\.all).map(\.text).filter { !$0.isEmpty }
            #expect(read == [
                "beach.jpg, Photo, Red label", "clip.mkv, Video, Purple label",
                "forest.jpg, Photo, Blue label", "harbor.jpg, Photo, Green label",
                "missing.jpg, Missing", "notes.xyz, Unsupported", "sunset.jpg, Photo, Yellow label",
            ])
            #expect(!ExposedElement(photos).all.contains { $0.role == NSAccessibility.Role.image.rawValue })
        }
    }
}
#endif
