// Scenarios: features/thumbnails/badges.feature
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// What can give a photo or video a badge, in the order of the badges from the corner to the left.
private struct Marks: Hashable {
    var hasKeywords = false
    var isVideo = false
    var isMissing = false

    static let all = [false, true].flatMap { hasKeywords in
        [false, true].flatMap { isVideo in
            [false, true].map { Marks(hasKeywords: hasKeywords, isVideo: isVideo, isMissing: $0) }
        }
    }

    func item(rating: Rating = .unrated) throws -> MediaItem {
        try cellItem(kind: isVideo ? .video : .photo, isMissing: isMissing, rating: rating, hasKeywords: hasKeywords)
    }
}

@MainActor
private extension CellOnScreen {
    /// Where the badges for keywords, for a video and for a missing photo are.
    func badges() throws -> [CGRect?] {
        [try frame { $0.keywordBadge }, try frame { $0.videoBadge }, try frame { $0.missingBadge }]
    }
}

@MainActor
@Test(arguments: CellPlace.allCases)
func theBadgesStandInARowWithoutGaps(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    // The same cell for all, as while scrolling.
    for marks in Marks.all {
        for shape in PhotoShape.allCases {
            shown.show(try marks.item(), try loadedThumbnail(shape))
            let (width, height) = (Double(shape.pixels.width), Double(shape.pixels.height))
            let scale = place.side / max(width, height)
            let expected = [marks.hasKeywords, marks.isVideo, marks.isMissing]
            // All three with their margins are wider than an upright one in the smallest filmstrip.
            // There they are in its middle.
            let rowWidth = Double(expected.count { $0 }) * 18 - 2
            let right = 4 + place.side / 2 + max(width * scale / 2 - 4, rowWidth / 2)
            let bottom = 4 + (place.side + height * scale) / 2
            var count = 0
            for (isExpected, badge) in zip(expected, try shown.badges()) {
                #expect((badge != nil) == isExpected, "\(marks)")
                guard isExpected, let badge else { continue }
                #expect(badge.size == CGSize(width: 16, height: 16))
                #expect(abs(right - Double(count) * 18 - badge.maxX) <= 1, "\(marks), \(shape): \(badge)")
                #expect(abs(bottom - 4 - badge.maxY) <= 1, "\(marks), \(shape): \(badge)")
                count += 1
            }
        }
    }
}

@MainActor
@Test(arguments: CellPlace.allCases)
func aVideoHasItsBadgeWithoutAThumbnailToo(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    let corner = CGRect(x: 4 + place.side - 20, y: 4 + place.side - 20, width: 16, height: 16)
    func badge() throws -> CGRect? { try shown.frame { $0.videoBadge } }
    for state in [nil, .loading, .unavailable] as [ThumbnailState?] {
        for isMissing in [false, true] {
            shown.show(try cellItem(kind: .video, isMissing: isMissing), state)
            #expect(try badge() == corner, "missing: \(isMissing)")
            shown.show(try cellItem(isMissing: isMissing), state)
            #expect(try badge() == nil, "missing: \(isMissing)")
        }
    }
    let photo = try loadedThumbnail(.square)
    // The same cell for what isn't known to be a video.
    let others: [() throws -> Void] = [
        { shown.show(try cellItem(kind: .unsupported)) },
        { shown.cell.configurePlaceholder(itemID: 2, layout: place.layout) },
        { shown.cell.configureUnavailable(itemID: 3, layout: place.layout) },
    ]
    for show in others {
        shown.show(try cellItem(kind: .video), photo)
        #expect(try badge() == corner)
        try show()
        #expect(try badge() == nil)
    }
}

/// Without looking at the frames: there is a camera, and nothing else over the thumbnail.
@MainActor
@Test(arguments: CellPlace.allCases, [NSAppearance.Name.aqua, .darkAqua])
func aVideoLooksDifferentFromAPhotoOnlyInItsBadge(place: CellPlace, appearance: NSAppearance.Name) throws {
    let shown = CellOnScreen(place, appearance: appearance)
    defer { shown.close() }
    let thumbnail = try loadedThumbnail(.square)
    shown.show(try cellItem(hasKeywords: true), thumbnail)
    let photo = try shown.picture()
    let corner = try #require(try shown.badges()[0])
    shown.show(try cellItem(kind: .video), thumbnail)
    let video = try shown.picture()
    let badge = try #require(try shown.badges()[1])
    #expect(badge == corner)
    #expect(video.showsSameThumbnail(as: photo, aboveBadges: true))
    let gray = photo[corner.minX - 2, corner.midY]
    let covered = try #require(video.bounds(in: video.thumbnail) { $0 != gray })
    #expect(badge.contains(covered), "\(covered)")
    // The camera is wider than high, white, and has room around it.
    let symbol = try #require(video.bounds(in: badge) { $0.luminance > 0.9 })
    #expect(symbol.width > symbol.height && symbol.height >= 6, "\(symbol)")
    #expect(badge.insetBy(dx: 1, dy: 1).contains(symbol), "\(symbol) in \(badge)")
    #expect(abs(symbol.midX - badge.midX) <= 0.5 && abs(symbol.midY - badge.midY) <= 1, "\(symbol) in \(badge)")
}

@MainActor
@Test(arguments: CellPlace.allCases, [300, 60, 8])
func allBadgesOfAPanoramaStayInItsSquare(place: CellPlace, shortSide: Int) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    let square = CGRect(x: 4, y: 4, width: place.side, height: place.side)
    for (width, height) in [(512, shortSide), (shortSide, 512)] {
        shown.show(
            try Marks(hasKeywords: true, isVideo: true, isMissing: true).item(),
            try busyThumbnail(width: width, height: height))
        let badges = try shown.badges().compactMap(\.self)
        try #require(badges.count == 3)
        for (one, next) in zip(badges, badges.dropFirst()) {
            #expect(next == one.offsetBy(dx: -18, dy: 0))
        }
        let row = badges[0].union(badges[2])
        #expect(square.contains(row), "\(row)")
        // In the corner with its margins, or in the middle without room for them.
        let (drawnWidth, drawnHeight) = (
            place.side * Double(width) / 512, place.side * Double(height) / 512)
        let right = drawnWidth < 60 ? square.midX + 26 : square.midX + drawnWidth / 2 - 4
        let bottom = drawnHeight < 24 ? square.midY + 8 : square.midY + drawnHeight / 2 - 4
        #expect(abs(row.maxX - right) <= 1 && abs(row.maxY - bottom) <= 1, "\(row)")
        for badge in badges {
            let (symbol, contrast) = try badgeContrast(in: badge, of: shown.picture())
            #expect(symbol > 0.99 && contrast >= 3, "\(contrast)")
        }
    }
}

/// A video is dimmed when it is rejected or missing, but its badge isn't.
@MainActor
@Test(arguments: CellPlace.allCases, [NSAppearance.Name.aqua, .darkAqua])
func theBadgeOfAPaleVideoIsAsStrongAsOthers(place: CellPlace, appearance: NSAppearance.Name) throws {
    for color in [NSColor.white, .black] {
        let photo = try loadedThumbnail(.square, color: color)
        // Both for a cell that already had the badge, and for a new one.
        for isUsed in [false, true] {
            let shown = CellOnScreen(place, appearance: appearance)
            defer { shown.close() }
            for item in [
                try Marks(isVideo: true).item(rating: .rejected),
                try Marks(isVideo: true, isMissing: true).item(),
            ] {
                if isUsed { shown.show(try cellItem(kind: .video), photo) }
                shown.show(item, photo)
                let badge = try #require(try shown.badges()[1])
                let (symbol, contrast) = try badgeContrast(in: badge, of: shown.picture())
                #expect(symbol > 0.99 && contrast >= 3, "\(contrast)")
            }
        }
    }
}

@MainActor
@Test(arguments: CellPlace.allCases)
func theBadgeOfAVideoSaysInWordsWhatItMeans(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    let photo = try loadedThumbnail(.square)
    for (marks, state, spoken) in [
        (Marks(isVideo: true), photo, "beach.jpg, Video"),
        (Marks(isVideo: true), .loading, "beach.jpg, Video, Loading"),
        (Marks(isVideo: true), .unavailable, "beach.jpg, Video, Unavailable"),
        (Marks(hasKeywords: true, isVideo: true), photo, "beach.jpg, Video, has keywords"),
        (Marks(hasKeywords: true, isVideo: true, isMissing: true), photo, "beach.jpg, Video, Missing, has keywords"),
    ] as [(Marks, ThumbnailState, String)] {
        shown.show(try marks.item(), state)
        _ = try shown.picture()
        let badge = try #require(shown.cell.videoBadge)
        #expect(badge.toolTip == "Video", "macOS asks the badge")
        let middle = shown.cell.view.convert(NSPoint(x: badge.bounds.midX, y: badge.bounds.midY), from: badge)
        #expect(shown.cell.tooltip(at: middle) == "Video", "or the cell behind it")
        #expect(badge.accessibilityLabel() == "Video")
        #expect(ExposedElement(shown.cell.view).all.map(\.text) == [spoken], "and nothing else")
    }
}
#endif
