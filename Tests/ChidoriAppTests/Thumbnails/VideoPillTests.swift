// Scenarios: features/thumbnails/badges.feature
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// What can give a photo or video a badge.
private struct Marks: Hashable {
    var hasKeywords = false
    var isVideo = false
    var isMissing = false

    static let all = [false, true].flatMap { hasKeywords in
        [false, true].flatMap { isVideo in
            [false, true].map { Marks(hasKeywords: hasKeywords, isVideo: isVideo, isMissing: $0) }
        }
    }

    func item(
        milliseconds: Int64? = 42_000, pixels: (width: Int, height: Int)? = nil, rating: Rating = .unrated
    ) throws -> MediaItem {
        try cellItem(
            kind: isVideo ? .video : .photo, milliseconds: milliseconds, pixels: pixels, isMissing: isMissing,
            rating: rating, hasKeywords: hasKeywords)
    }
}

@MainActor
private extension CellOnScreen {
    /// Where the badges for keywords and for a missing photo are, from the corner to the left.
    func badgesAtRight() throws -> [CGRect?] {
        [try frame { $0.keywordBadge }, try frame { $0.missingBadge }]
    }

    func pill() throws -> CGRect? { try frame { $0.videoPill } }
}

/// In milliseconds, from one that nobody knows to the widest usual text.
private let lengths: [Int64?] = [nil, 42_000, 725_000, 3_753_000]

// MARK: - The length as text

@Test(arguments: [
    (1, "0:01", "1 second"), (499, "0:01", "1 second"), (9_499, "0:09", "9 seconds"), (42_000, "0:42", "42 seconds"),
    (59_500, "1:00", "1 minute"), (725_000, "12:05", "12 minutes, 5 seconds"),
    (3_599_499, "59:59", "59 minutes, 59 seconds"), (3_599_500, "1:00:00", "1 hour"),
    (3_753_000, "1:02:33", "1 hour, 2 minutes, 33 seconds"), (36_000_000, "10:00:00", "10 hours"),
] as [(Int64, String, String)])
func aLengthReadsAsOnAPlayer(milliseconds: Int64, text: String, words: String) throws {
    let length = try #require(VideoLength(milliseconds: milliseconds))
    #expect(length.text == text)
    #expect(length.words == words)
}

@Test func withoutALengthThereIsNoText() {
    #expect(VideoLength(milliseconds: nil) == nil)
    #expect(VideoLength(milliseconds: 0) == nil, "nobody films nothing: the file doesn't say it")
    #expect(VideoLength(milliseconds: .max) != nil, "whatever a file says")
}

// MARK: - Where the pill is

@MainActor
@Test(arguments: CellPlace.allCases)
func thePillIsAtTheLeftAndTheBadgesAreAtTheRight(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    // The same cell for all, as while scrolling.
    for marks in Marks.all {
        for shape in PhotoShape.allCases {
            shown.show(try marks.item(), try loadedThumbnail(shape))
            let (width, height) = (Double(shape.pixels.width), Double(shape.pixels.height))
            let scale = place.side / max(width, height)
            let photo = CGRect(x: 4, y: 4, width: place.side, height: place.side)
                .insetBy(dx: (place.side - width * scale) / 2, dy: (place.side - height * scale) / 2)
            // All three with their margins are wider than an upright one in the smallest filmstrip.
            // There they are in its middle.
            let count = [marks.hasKeywords, marks.isVideo, marks.isMissing].count { $0 }
            let margin = min(4, (photo.width - Double(count) * 18 + 2) / 2)
            let pill = try shown.pill()
            #expect((pill != nil) == marks.isVideo, "\(marks)")
            if let pill {
                #expect(abs(pill.minX - photo.minX - margin) <= 1, "\(marks), \(shape): \(pill)")
                #expect(abs(photo.maxY - 4 - pill.maxY) <= 1 && pill.height == 16, "\(marks), \(shape): \(pill)")
            }
            var right = photo.maxX - margin
            for (isExpected, badge) in zip([marks.hasKeywords, marks.isMissing], try shown.badgesAtRight()) {
                #expect((badge != nil) == isExpected, "\(marks)")
                guard isExpected, let badge else { continue }
                #expect(badge.size == CGSize(width: 16, height: 16))
                #expect(abs(right - badge.maxX) <= 1, "\(marks), \(shape): \(badge)")
                #expect(abs(photo.maxY - 4 - badge.maxY) <= 1, "\(marks), \(shape): \(badge)")
                #expect(pill?.intersects(badge) != true, "\(marks), \(shape)")
                right -= 18
            }
        }
    }
}

@MainActor
@Test(arguments: CellPlace.allCases)
func aVideoHasItsPillWithoutAThumbnailToo(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    let corner = CGPoint(x: 8, y: 4 + place.side - 20)
    for state in [nil, .loading, .unavailable] as [ThumbnailState?] {
        for isMissing in [false, true] {
            shown.show(try cellItem(kind: .video, isMissing: isMissing), state)
            #expect(try shown.pill()?.origin == corner, "missing: \(isMissing)")
            shown.show(try cellItem(isMissing: isMissing), state)
            #expect(try shown.pill() == nil, "missing: \(isMissing)")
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
        #expect(try shown.pill()?.origin == corner)
        try show()
        #expect(try shown.pill() == nil)
    }
}

/// A photo never gets a view for it.
@MainActor
@Test func aPhotoHasNoPill() throws {
    let shown = CellOnScreen(.smallestInGrid)
    defer { shown.close() }
    shown.show(try cellItem(isMissing: true, hasKeywords: true), try loadedThumbnail(.square))
    _ = try shown.picture()
    #expect(shown.cell.pictureView?.subviews.contains { $0 is VideoPill } == false)
}

// MARK: - Where the length gives way

/// At each width of an upright video, with each length.
@MainActor
@Test(arguments: CellPlace.allCases)
func theLengthShowsWhereItFitsBesideOneBadge(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    for length in lengths {
        /// The width of the pill with the length, once it was seen.
        var whole: Double?
        for width in stride(from: 1_000, through: 20, by: -20) {
            let drawn = place.side * Double(width) / 1_000
            for marks in Marks.all where marks.isVideo {
                shown.show(try marks.item(milliseconds: length, pixels: (width, 1_000)), .loading)
                let frame = try #require(try shown.pill())
                let showsLength = try #require(shown.cell.videoPill).showsLength
                if showsLength { whole = whole ?? frame.width }
                // The margins, and one badge also if there is none.
                let badges = marks.hasKeywords && marks.isMissing ? 34.0 : 16
                let hasRoom = whole.map { drawn >= $0 + 12 + badges } ?? false
                #expect(showsLength == hasRoom, "\(marks) at \(drawn), \(String(describing: length))")
                let expectedWidth: CGFloat = showsLength ? whole ?? 0 : 16
                #expect(frame.width == expectedWidth, "never cut off")
                for badge in try shown.badgesAtRight().compactMap(\.self) {
                    #expect(frame.maxX + (showsLength ? 3 : 1) <= badge.minX, "\(drawn): \(frame) and \(badge)")
                }
            }
        }
        if length == nil { #expect(whole == nil) }
        // So the rule was tried with a length that shows.
        if length == 42_000, place != .filmstrip { #expect(whole != nil) }
    }
}

/// As from a phone, at the usual size of the grid. Only both badges at the right take the room.
@MainActor
@Test(arguments: [42_000, 725_000] as [Int64])
func aKeywordLeavesAnUprightVideoItsLength(milliseconds: Int64) {
    let pill = VideoPill()
    pill.length = VideoLength(milliseconds: milliseconds)
    let shown = (0...2).map { count in
        pill.fit(onPhotoOfWidth: ThumbnailGridMetrics.defaultSide * 9 / 16, badgesAtRight: count, .small)
        return pill.showsLength
    }
    #expect(shown == [true, true, false])
}

/// As after a check that could read the details for the first time.
@MainActor
@Test(arguments: CellPlace.allCases)
func theTriangleStaysWhenTheLengthArrives(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    let photo = try loadedThumbnail(.landscape)
    func triangle() throws -> CGRect? {
        let corner = try #require(try shown.pill()).origin
        return try shown.picture().bounds(in: CGRect(origin: corner, size: CGSize(width: 13, height: 16))) {
            $0.luminance > 0.9
        }
    }
    shown.show(try cellItem(kind: .video, milliseconds: nil, pixels: (512, 340)), photo)
    let before = try #require(try triangle())
    #expect(before.height >= 6, "\(before)")
    shown.show(try cellItem(kind: .video, pixels: (512, 340)), photo)
    #expect(try triangle() == before)
}

// MARK: - What it looks like

/// Without looking at the frames: there is a pill, and nothing else over the thumbnail.
@MainActor
@Test(arguments: CellPlace.allCases, [NSAppearance.Name.aqua, .darkAqua])
func aVideoLooksDifferentFromAPhotoOnlyInItsPill(place: CellPlace, appearance: NSAppearance.Name) throws {
    let shown = CellOnScreen(place, appearance: appearance)
    defer { shown.close() }
    let thumbnail = try loadedThumbnail(.square)
    shown.show(try cellItem(), thumbnail)
    let photo = try shown.picture()
    for length in lengths {
        shown.show(try cellItem(kind: .video, milliseconds: length), thumbnail)
        let video = try shown.picture()
        let pill = try #require(try shown.pill())
        #expect(video.showsSameThumbnail(as: photo, aboveBadges: true))
        let gray = photo[pill.midX, pill.midY]
        let covered = try #require(video.bounds(in: video.thumbnail) { $0 != gray })
        #expect(covered == pill, "\(covered)")
        // Only that with the length is round.
        let showsLength = shown.cell.videoPill?.showsLength == true
        #expect((video[pill.minX, pill.minY] == gray) == showsLength)
        // What is white has room around it, so nothing is cut off.
        let white = try #require(video.bounds(in: pill) { $0.luminance > 0.5 })
        #expect(pill.insetBy(dx: 4, dy: 3).contains(white), "\(white) in \(pill)")
        #expect(abs(white.midY - pill.midY) <= 0.5, "\(white) in \(pill)")
        #expect(abs(white.midX - pill.midX) <= 1, "\(white) in \(pill)")
    }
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
        let pill = try #require(try shown.pill())
        let badges = [pill] + (try shown.badgesAtRight().compactMap(\.self)).reversed()
        try #require(badges.count == 3)
        for (one, next) in zip(badges, badges.dropFirst()) {
            #expect(next.minX - one.maxX >= 2 && next.minY == one.minY)
        }
        let row = badges[0].union(badges[2])
        #expect(square.contains(row), "\(row)")
        // In the corners with their margins, or in the middle without room for them.
        let (drawnWidth, drawnHeight) = (
            place.side * Double(width) / 512, place.side * Double(height) / 512)
        let halfRow = max(drawnWidth / 2 - 4, 26)
        let bottom = drawnHeight < 24 ? square.midY + 8 : square.midY + drawnHeight / 2 - 4
        #expect(abs(row.maxX - square.midX - halfRow) <= 1 && abs(square.midX - row.minX - halfRow) <= 1, "\(row)")
        #expect(abs(row.maxY - bottom) <= 1, "\(row)")
        for badge in badges {
            let (symbol, contrast) = try badgeContrast(in: badge, of: shown.picture())
            #expect(symbol > 0.99 && contrast >= 3, "\(contrast)")
        }
    }
}

/// A video is dimmed when it is rejected or missing, but its pill isn't.
@MainActor
@Test(arguments: CellPlace.allCases, [NSAppearance.Name.aqua, .darkAqua])
func thePillOfAPaleVideoIsAsStrongAsOthers(place: CellPlace, appearance: NSAppearance.Name) throws {
    for color in [NSColor.white, .black] {
        let photo = try loadedThumbnail(.square, color: color)
        // Both for a cell that already had the pill, and for a new one.
        for isUsed in [false, true] {
            let shown = CellOnScreen(place, appearance: appearance)
            defer { shown.close() }
            for item in [
                try Marks(isVideo: true).item(rating: .rejected),
                try Marks(isVideo: true, isMissing: true).item(),
            ] {
                if isUsed { shown.show(try cellItem(kind: .video), photo) }
                shown.show(item, photo)
                let pill = try #require(try shown.pill())
                let (symbol, contrast) = try badgeContrast(in: pill, of: shown.picture())
                #expect(symbol > 0.99 && contrast >= 4.5, "\(contrast)")
            }
        }
    }
}

@MainActor
@Test(arguments: CellPlace.allCases)
func thePillSaysInWordsWhatItMeans(place: CellPlace) throws {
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
        let pill = try #require(shown.cell.videoPill)
        #expect(pill.view(pill, stringForToolTip: 0, point: .zero, userData: nil) == "Video, 42 seconds", "macOS asks the pill")
        #expect(shown.cell.tooltip(over: pill) == "Video, 42 seconds", "or the cell behind it")
        // Where macOS asks for it, also after the pill grew.
        #expect(pill.trackingAreas.map(\.rect) == [pill.bounds])
        #expect(ExposedElement(shown.cell.view).all.map(\.text) == [spoken], "and nothing else")
    }
    shown.show(try cellItem(kind: .video, milliseconds: nil), photo)
    let videoPill: NSView = try #require(shown.cell.videoPill)
    #expect(shown.cell.tooltip(over: videoPill) == "Video")
}
#endif
