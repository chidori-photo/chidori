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
                "beach.jpg, Photo, Red label, has keywords", "clip.mkv, Video, Purple label",
                "forest.jpg, Photo, Blue label, has keywords", "harbor.jpg, Photo, Green label",
                "missing.jpg, Missing", "notes.xyz, Unsupported",
                "sunset.jpg, Photo, Yellow label, has keywords",
            ])
            #expect(!ExposedElement(photos).all.contains { $0.role == NSAccessibility.Role.image.rawValue })
        }
    }

    /// The same cell, as the collection view uses it again for other photos.
    @Test(arguments: CellPlace.allCases)
    func voiceOverReadsAPhotoWithoutDetailsOnce(place: CellPlace) throws {
        let screen = CellOnScreen(place)
        defer { screen.close() }
        func read() -> [String] { ExposedElement(screen.cell.view).all.map(\.text) }
        screen.cell.configurePlaceholder(itemID: 1, layout: place.layout)
        #expect(read() == ["Loading media item"])
        screen.show(try cellItem())
        #expect(read() == ["beach.jpg, Photo"])
        screen.cell.configureUnavailable(itemID: 2, layout: place.layout)
        #expect(read() == ["Unavailable media item"])
        screen.cell.configurePlaceholder(itemID: 3, layout: place.layout)
        #expect(read() == ["Loading media item"])
    }
}
#endif
