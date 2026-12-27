// Covers the filmstrip in features/thumbnails/filmstrip.feature.
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private func video(isMissing: Bool = false, label: ChidoriDomain.Label? = nil) throws -> MediaItem {
    try MediaItem(
        id: 1, volumeID: 1, folderID: 1, kind: .video, path: try RelativePath("Library/clip.mov"),
        metadata: .video(try VideoMetadata(durationMilliseconds: 1_000)),
        fileSize: 100, modifiedAt: 1_000, dateAdded: 1_000, contentFingerprint: nil,
        isMissing: isMissing, colorLabel: label)
}

/// The texts that can be seen.
@MainActor
private func shownTexts(_ shown: CellOnScreen) -> [NSTextField] {
    shown.cell.view.subviews.compactMap { $0 as? NSTextField }
        .filter { !$0.isHidden && !$0.stringValue.isEmpty }
}

@MainActor
private func isCutOff(_ text: NSTextField) -> Bool {
    text.cell?.expansionFrame(withFrame: text.bounds, in: text) != .zero
}

@MainActor
@Test(arguments: CellPlace.filmstrips)
func theFilmstripHasNoNamesButVoiceOverReadsThem(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    let photo = try loadedThumbnail(.square)
    shown.show(try cellItem(), photo)
    #expect(shownTexts(shown).isEmpty)

    let cases: [(MediaItem, ThumbnailState?, spoken: String)] = [
        (try cellItem(label: .red), photo, "beach.jpg, Photo, Red label"),
        (try cellItem(isMissing: true, label: .blue), nil, "beach.jpg, Missing, Blue label"),
        (try cellItem(), .unavailable, "beach.jpg, Photo, Unavailable"),
        (try video(label: .green), photo, "clip.mov, Video, Green label"),
    ]
    for (item, state, spoken) in cases {
        shown.show(item, state)
        #expect(shownTexts(shown).allSatisfy { !$0.stringValue.contains(item.displayName) }, "\(spoken)")
        #expect(shown.cell.view.accessibilityLabel() == spoken)
    }
    shown.cell.selectionState = .active
    #expect(shown.cell.view.isAccessibilitySelected())
    #expect(shown.cell.view.accessibilityValue() as? String == "Active")
}

@MainActor
@Test(arguments: CellPlace.filmstrips)
func theFilmstripSaysWhatHasNoThumbnail(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    let cases: [(String, () throws -> Void)] = [
        ("Missing", { shown.show(try cellItem(isMissing: true)) }),
        ("Unsupported", { shown.show(try cellItem(kind: .unsupported)) }),
        ("Unavailable", { shown.show(try cellItem(), .unavailable) }),
        ("Loading", { shown.cell.configurePlaceholder(itemID: 2, layout: .filmstrip) }),
        ("Unavailable", { shown.cell.configureUnavailable(itemID: 3, layout: .filmstrip) }),
    ]
    for (state, show) in cases {
        try show()
        _ = try shown.picture()
        #expect(shownTexts(shown).map(\.stringValue) == [state])
        #expect(shownTexts(shown).allSatisfy { !isCutOff($0) }, "\(state)")
    }
}

/// The badge tells it from a photo, so nothing takes room in the line from the rest.
@MainActor
@Test(arguments: CellPlace.filmstrips)
func theLineBelowAVideoIsTheSameAsBelowAPhoto(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    let thumbnail = try loadedThumbnail(.square)
    let field = try #require(shown.cell.view.subviews.compactMap { $0 as? NSTextField }.last)
    for selection in [ThumbnailCollectionItem.SelectionState.none, .active] {
        shown.cell.selectionState = selection
        for (isMissing, state) in [(false, thumbnail), (false, .loading), (false, .unavailable), (true, thumbnail)] {
            for (label, rating) in [(nil, .unrated), (.purple, .stars(.five)), (.blue, .rejected)] as [(ChidoriDomain.Label?, Rating)] {
                func line(_ kind: MediaKind) throws -> String {
                    shown.show(try cellItem(kind: kind, isMissing: isMissing, label: label, rating: rating), state)
                    return field.stringValue
                }
                #expect(try line(.video) == line(.photo), "\(selection)")
            }
        }
    }
}

/// The blue label's dot has almost the color of the fill.
@MainActor
@Test func theActivePhotoStillShowsItsLabelInTheFilmstrip() throws {
    let shown = CellOnScreen(.filmstrip)
    defer { shown.close() }
    let state = try loadedThumbnail(.square)
    shown.cell.selectionState = .active
    shown.show(try cellItem(), state)
    let fill = try shown.picture()[shown.nameFrame.minX + 1, shown.nameFrame.minY + 1]
    for label in ChidoriDomain.Label.allCases {
        shown.show(try cellItem(label: label), state)
        let picture = try shown.picture()
        let line = shown.nameFrame
        shown.cell.selectionState = .none
        let plain = try shown.picture()
        let dot = try #require(plain.bounds(in: line) { $0.saturation > 0.4 })
        // White is right at the dot's edge, and not only in the name after it.
        let white = try #require(picture.bounds(in: line) { $0.saturation < 0.3 && $0.contrast(to: fill) >= 3 })
        #expect(white.minX <= dot.minX + 1, "\(label): \(white)")
        // Inside is the label's color, as on a photo that isn't active.
        #expect(plain[dot.midX, dot.midY] == picture[dot.midX, dot.midY], "\(label)")
        shown.cell.selectionState = .active
    }
}

extension WindowTests {
    /// How many thumbnails are whole between the toolbars, without their texts.
    private func wholeThumbnails(_ app: HostedApp) throws -> (grid: Int, filmstrip: Int) {
        let area = try app.uncoveredGridFrame()
        let grid = try app.grid().indexPathsForVisibleItems().filter { path in
            let cell = try app.cellFrame(ofItem: path.item)
            let margin = ThumbnailGridMetrics.margin
            return area.contains(NSRect(
                x: cell.minX + margin, y: cell.maxY - margin - (cell.width - 2 * margin),
                width: cell.width - 2 * margin, height: cell.width - 2 * margin))
        }
        let strip = try #require(app.filmstrip)
        let band = strip.convert(strip.visibleRect, to: nil)
        let photos = try strip.indexPathsForVisibleItems().filter {
            band.contains(try app.cellFrame(ofItem: $0.item, in: strip))
        }
        return (grid.count, photos.count)
    }

    /// The window of 1440 by 900 points has 848 below its toolbar.
    @Test func theFilmstripIsHalfAsHighAndShowsTwiceAsManyPhotos() async throws {
        for (size, inGrid, inFilmstrip) in [
            (NSSize(width: 1_440, height: 848), 18, 12), (HostedApp.smallest, 3, 6),
        ] {
            let app = await HostedApp(PreviewFixtures.makeModel(), size: size)
            defer { app.close() }
            try await app.showPhotos(200)
            let strip = try #require(app.filmstrip?.enclosingScrollView, "in \(size)")
            let bar = strip.scrollerStyle == .legacy
                ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
            // It was 198 points high.
            #expect(strip.frame.height - bar == 104, "in \(size)")
            // A permanent scroll bar lies below the photos and not over them.
            #expect(strip.contentView.frame.height >= 104, "in \(size)")
            let whole = try wholeThumbnails(app)
            #expect(whole.grid >= inGrid, "in \(size)")
            #expect(whole.filmstrip >= inFilmstrip, "in \(size)")
            #expect(try app.showsFullRow(), "in \(size)")
        }
    }
}
#endif
