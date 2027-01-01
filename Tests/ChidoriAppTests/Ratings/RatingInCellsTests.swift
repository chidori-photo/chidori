// Scenarios: features/labeling/rate-with-one-key.feature, features/thumbnails/thumbnail-cells.feature
import AppKit
import Testing
import ChidoriDomain
@testable import ChidoriApp

private let ratings: [Rating] = Rating.Stars.allCases.map(Rating.stars) + [.rejected]
private let appearances: [NSAppearance.Name] = [
    .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
]

/// A picture in a text is this character.
private let picture = "\u{FFFC}"

@MainActor
@Test(arguments: CellPlace.allCases)
func eachCellShowsItsRatingAtTheLeftAndItsLabelAtTheRight(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    let isGrid = place.layout == .grid
    func text(_ rating: Rating, label: ChidoriDomain.Label? = nil, kind: MediaKind = .photo, isMissing: Bool = false) throws -> String {
        shown.show(
            try cellItem(kind: kind, isMissing: isMissing, label: label, rating: rating), try loadedThumbnail(.square))
        // Both are as wide as the cell, so only this puts them at its two ends.
        for (field, side) in zip(shown.cell.texts.dropFirst(), [NSTextAlignment.left, .right])
        where !field.stringValue.isEmpty {
            let style = field.attributedStringValue.attribute(.paragraphStyle, at: 0, effectiveRange: nil)
            #expect((style as? NSParagraphStyle)?.alignment == side, "\(field.stringValue)")
        }
        return shown.cell.texts.dropFirst().map(\.stringValue).filter { !$0.isEmpty }.joined(separator: " | ")
    }
    #expect(try text(.unrated) == "")
    #expect(try text(.stars(.three)) == (isGrid ? "★★★" : "★3"))
    #expect(try text(.stars(.five), label: .red) == (isGrid ? "★★★★★ | ● Red" : "★5 | ● Red"))
    #expect(try text(.stars(.one), label: .red, isMissing: true) == (isGrid ? "★ · Missing | ● Red" : "★1 · Missing | ● Red"))
    #expect(try text(.stars(.two), isMissing: true) == (isGrid ? "★★ · Missing" : "★2 · Missing"))
    #expect(try text(.rejected) == "\(picture) Rejected")
    #expect(try text(.rejected, label: .blue) == "\(picture) Rejected | ● Blue")
    #expect(try text(.stars(.four), kind: .video) == (isGrid ? "★★★★" : "★4"))
    // The same cell for the next photo.
    #expect(try text(.unrated) == "")
}

@MainActor
@Test(arguments: CellPlace.allCases)
func aRatingChangesNoSize(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    func frames() -> [NSRect] { [shown.cell.view.frame] + shown.cell.view.subviews.map(\.frame) }
    shown.show(try cellItem(), try loadedThumbnail(.landscape))
    _ = try shown.picture()
    let expected = frames()
    for rating in ratings {
        for label in [nil, ChidoriDomain.Label.purple] {
            shown.show(try cellItem(label: label, rating: rating), try loadedThumbnail(.landscape))
            let picture = try shown.picture()
            #expect(frames() == expected, "\(rating)")
            // The last row of pixels above the hairline is empty, so nothing is cut off there.
            let last = CGRect(x: 1, y: place.cellSize.height - 1, width: place.cellSize.width - 2, height: 0.5)
            #expect(picture.colors(in: last).count == 1, "\(rating)")
        }
    }
}

/// Below the smallest photos too, rating and label can be read together.
@MainActor
@Test(arguments: [CellPlace.smallestInGrid, .filmstrip])
func ratingAndLabelFitBelowTheSmallestPhotoOrVideo(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    let fields = shown.cell.texts
    for (kind, rating) in [MediaKind.photo, .video].flatMap({ kind in ratings.map { (kind, $0) } }) {
        for label in ChidoriDomain.Label.allCases.map(Optional.some) + [nil] {
            shown.show(try cellItem(kind: kind, label: label, rating: rating), try loadedThumbnail(.square))
            _ = try shown.picture()
            #expect(!shown.cell.isLineCutOff, "\(kind): \(fields.map(\.stringValue))")
            #expect(label.map { fields[2].stringValue.contains(ColorLabelText.colors.name(for: $0)) } ?? true)
        }
    }
}

@MainActor
@Test(arguments: CellPlace.allCases, appearances)
func aRatingIsEasyToRead(place: CellPlace, appearance: NSAppearance.Name) throws {
    let shown = CellOnScreen(place, appearance: appearance)
    defer { shown.close() }
    for rating in ratings {
        for state in [ThumbnailCollectionItem.SelectionState.none, .active] {
            shown.show(try cellItem(rating: rating), try loadedThumbnail(.square))
            shown.cell.selectionState = state
            let picture = try shown.picture()
            let line = CGRect(
                x: 4, y: place.cellSize.height - 14, width: place.side, height: 11)
            let background = picture[line.minX + 1, line.minY + 1]
            let contrast = picture.colors(in: line).map { $0.contrast(to: background) }.max() ?? 1
            #expect(contrast >= 4.5, "\(rating), \(state): \(contrast)")
            // No color says it.
            #expect(picture.bounds(in: line) { $0.saturation > 0.4 } == nil, "\(rating)")
        }
    }
}

@MainActor
@Test(arguments: CellPlace.allCases, [NSAppearance.Name.aqua, .darkAqua])
func onlyThePhotoOfARejectedItemIsDimmed(place: CellPlace, appearance: NSAppearance.Name) throws {
    let shown = CellOnScreen(place, appearance: appearance)
    defer { shown.close() }
    let photo = try loadedThumbnail(.square, color: .orange)
    func middle(_ rating: Rating, selected: Bool = false) throws -> (photo: CellPicture.Pixel, outline: CellPicture.Pixel) {
        shown.show(try cellItem(rating: rating), photo)
        shown.cell.selectionState = selected ? .active : .none
        let picture = try shown.picture()
        let area = picture.thumbnail
        return (picture[area.midX, area.midY], picture[area.minX - 1, area.midY])
    }
    let (plain, _) = try middle(.unrated)
    let background = try shown.picture().cell
    #expect(try middle(.stars(.one)).photo == plain)
    let dimmed = try middle(.rejected).photo
    #expect(dimmed.contrast(to: background) < plain.contrast(to: background) * 0.75, "\(dimmed), \(plain)")
    #expect(dimmed.contrast(to: background) > 1.05, "it can still be seen")
    // It recedes into its own cell, whatever color that has.
    for state in [ThumbnailCollectionItem.SelectionState.none, .selected, .active] {
        shown.show(try cellItem(rating: .rejected), photo)
        shown.cell.selectionState = state
        let picture = try shown.picture()
        let pale = picture[picture.thumbnail.midX, picture.thumbnail.midY]
        let expected = 0.35 * Double(plain.green) + 0.65 * Double(picture.cell.green)
        #expect(abs(Double(pale.green) - expected) <= 5, "\(state): \(pale), \(picture.cell)")
    }
    // The outline of the active one is as strong as that of others.
    #expect(try middle(.rejected, selected: true).outline == middle(.unrated, selected: true).outline)
    #expect(try middle(.unrated).photo == plain, "the next photo in the same cell")

    // A symbol has to be seen as well as before, also in the cell of a rejected photo.
    shown.show(try cellItem(isMissing: true), nil)
    let missing = try shown.picture()
    _ = try middle(.rejected)
    shown.show(try cellItem(isMissing: true), nil)
    #expect(try shown.picture().showsSameThumbnail(as: missing))
    shown.show(try cellItem(isMissing: true, rating: .rejected), nil)
    #expect(try shown.picture().showsSameThumbnail(as: missing))
}

@MainActor
@Test func voiceOverSaysTheRatingWithThePhoto() throws {
    let shown = CellOnScreen(.smallestInGrid)
    defer { shown.close() }
    for (item, text) in [
        (try cellItem(rating: .stars(.one)), "beach.jpg, Photo, 1 star"),
        (try cellItem(label: .red, rating: .rejected), "beach.jpg, Photo, Rejected, Red label"),
        (try cellItem(isMissing: true, rating: .stars(.five)), "beach.jpg, Missing, 5 stars"),
        (try cellItem(kind: .unsupported, rating: .rejected), "beach.jpg, Unsupported, Rejected"),
        (try cellItem(), "beach.jpg, Photo"),
    ] {
        shown.show(item, try loadedThumbnail(.square))
        #expect(shown.cell.view.accessibilityLabel() == text)
    }
}

#if DEBUG
extension WindowTests {
    /// As macOS draws the window. One view can draw over others there.
    @Test(.enabled(if: PretendWindow.canBePictured, "The display sleeps"), arguments: [NSAppearance.Name.aqua, .darkAqua])
    func aRejectedPhotoChangesNothingAroundIt(appearance: NSAppearance.Name) async throws {
        let model = PreviewFixtures.makeModel()
        model.selectItem(try model.itemID("clip.mkv"))
        let app = await HostedApp(model, size: NSSize(width: 1_440, height: 850))
        defer { app.close() }
        app.window.appearance = NSAppearance(named: appearance)
        await app.settle()
        let filmstrip = try #require(app.filmstrip)
        let grid = try app.grid()
        // The name too, but not the line with the rating.
        let first = try app.cellFrame(ofItem: 0)
        let name = NSRect(x: first.minX, y: first.maxY - 19, width: first.width, height: 19)
        let photo = NSRect(x: first.midX - 20, y: first.midY, width: 40, height: 40)
        var others = [name, NSRect(x: first.minX, y: first.minY - 200, width: first.width, height: 200)]
        for index in 1..<5 {
            others.append(try app.cellFrame(ofItem: index, in: grid))
            others.append(try app.cellFrame(ofItem: index, in: filmstrip))
        }
        let before = try await app.window.picture(showing: [name])
        try model.seed(["beach.jpg": .rejected])
        await app.settle()
        let after = try await app.window.picture(showing: [name])
        #expect(after.largestDifference(from: before, in: photo) > 20)
        for frame in others {
            #expect(after.largestDifference(from: before, in: frame) <= 1, "\(frame)")
        }
    }
}
#endif
