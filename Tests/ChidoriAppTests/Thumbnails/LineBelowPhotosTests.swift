// Scenarios: features/thumbnails/thumbnail-cells.feature, features/labeling/own-label-names.feature
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Whether AppKit cuts off the text of a field: then it offers a larger frame.
@MainActor
private func cutsOffItsText(_ field: NSTextField) throws -> Bool {
    try #require(field.cell).expansionFrame(withFrame: field.bounds, in: field) != .zero
}

/// The line below the photo once the cell has its size, and whether it is cut off.
@MainActor
private func line(of shown: CellOnScreen) throws -> (text: NSAttributedString, isCutOff: Bool) {
    shown.cell.view.layoutSubtreeIfNeeded()
    let field = try #require(shown.cell.line)
    return (field.attributedStringValue, try cutsOffItsText(field))
}

@MainActor
private extension CellOnScreen {
    /// As when the user chooses another size of the thumbnails in the grid.
    func resize(side: Double) {
        cell.view.setFrameSize(ThumbnailGridMetrics.gridCellSize(side: side))
    }
}

private func naming(_ label: ChidoriDomain.Label, _ name: String) throws -> ColorLabelText {
    ColorLabelText(names: try LabelNames().naming(label, LabelName(name)))
}

@MainActor
@Test(arguments: CellPlace.allCases)
func theLineBelowAPhotoIsLargerInTheGridThanInTheFilmstrip(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    for item in [
        try cellItem(label: .purple), try cellItem(rating: .stars(.five)), try cellItem(label: .red, rating: .rejected),
        try cellItem(isMissing: true, label: .blue, rating: .stars(.two)), try cellItem(kind: .unsupported),
    ] {
        shown.show(item, try loadedThumbnail(.square))
        let text = try line(of: shown).text
        var sizes: Set<CGFloat> = []
        text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { font, _, _ in
            sizes.insert((font as? NSFont)?.pointSize ?? 0)
        }
        #expect(sizes == [place.layout == .grid ? 11 : 10], "\(text.string)")
    }
}

@MainActor
@Test func starsGiveWayToTheNameOfALabel() throws {
    let shown = CellOnScreen(.smallestInGrid)
    defer { shown.close() }
    for label in ChidoriDomain.Label.allCases {
        let name = ColorLabelText.colors.name(for: label)
        for stars in Rating.Stars.allCases {
            shown.show(try cellItem(label: label, rating: .stars(stars)), try loadedThumbnail(.square))
            let (text, isCutOff) = try line(of: shown)
            #expect(!isCutOff, "\(text.string)")
            #expect(
                ["\(RatingText.stars(stars)) ● \(name)", "\(RatingText.short(stars)) ● \(name)"].contains(text.string),
                "\(text.string)")
        }
    }
    func text(_ label: ChidoriDomain.Label?, _ stars: Rating.Stars) throws -> String {
        shown.show(try cellItem(label: label, rating: .stars(stars)), try loadedThumbnail(.square))
        return try line(of: shown).text.string
    }
    // Only where they have no room.
    #expect(try text(.red, .five) == "★★★★★ ● Red")
    #expect(try text(.purple, .four) == "★★★★ ● Purple")
    #expect(try text(nil, .five) == "★★★★★")
    #expect(try text(.purple, .five) == "★5 ● Purple")

    // The same cell with other sizes of the thumbnails, 160 points as at first and back.
    shown.cell.view.frame.size.width = ThumbnailGridMetrics.gridCellSize(side: ThumbnailGridMetrics.defaultSide).width
    #expect(try line(of: shown).text.string == "★★★★★ ● Purple")
    shown.cell.view.frame.size.width = CellPlace.smallestInGrid.cellSize.width
    #expect(try line(of: shown).text.string == "★5 ● Purple")
}

/// What a line can say after the rating and the label, with a photo or file that does.
private func photosInEachState(
    _ label: ChidoriDomain.Label?, _ rating: Rating
) throws -> [(state: String, item: MediaItem, thumbnail: ThumbnailState?)] {
    [
        ("", try cellItem(label: label, rating: rating), nil),
        ("Missing", try cellItem(isMissing: true, label: label, rating: rating), nil),
        ("Unsupported", try cellItem(kind: .unsupported, label: label, rating: rating), nil),
        ("Unavailable", try cellItem(label: label, rating: rating), .unavailable),
    ]
}

/// Long and short names of the user's own, wide letters, other scripts, and pictures, which are
/// letters too.
private let ownNames = [
    "Print large and matt for Italy", "Print", "OK", "W", "WWW", "x", "字幕を付ける写真", "ภาพถ่ายที่ชายหาด",
    "صور للطباعة", "Щётка", "🖼️🖼️🖼️", "👨‍👩‍👧‍👦 Oma", "🇮🇹",
]

/// The states that are cut off beside a color, although only its first letter is left: for each
/// size of the thumbnails, the number of stars. 0 is no rating, and 6 is rejected.
private let cutOffBesideAColor: [Double: [String: ClosedRange<Int>]] = [
    96: ["Unsupported": 0...6, "Unavailable": 1...6],
    104: ["Unsupported": 1...6, "Unavailable": 2...5],
    110: ["Unsupported": 2...5],
]

/// Every combination of rating, label and state at one size of the thumbnails.
@MainActor
@Test(arguments: [96.0, 104, 110, 120, 160, 320])
func whatGivesWayBelowAPhotoDoesSoInItsOrder(side: Double) throws {
    let shown = CellOnScreen(.smallestInGrid)
    defer { shown.close() }
    let field = try #require(shown.cell.line)
    let labels: [(ChidoriDomain.Label?, ColorLabelText)] = try [(nil, .colors)]
        + ChidoriDomain.Label.allCases.map { ($0, .colors) } + ownNames.map { (.blue, try naming(.blue, $0)) }
    let ratings = [Rating.unrated] + Rating.Stars.allCases.map(Rating.stars) + [.rejected]
    for (label, names) in labels {
        let name = label.map(names.name(for:))
        for (number, rating) in ratings.enumerated() {
            let (longRating, shortRating) = switch rating {
            case .unrated: ("", "")
            case .stars(.one): ("★", "★")
            case .stars(let stars): (RatingText.stars(stars), "★\(stars.rawValue)")
            // A picture in a text is this character.
            case .rejected: (label == nil ? "\u{FFFC} Rejected" : "\u{FFFC}", "\u{FFFC}")
            }
            for (state, item, thumbnail) in try photosInEachState(label, rating) {
                shown.show(item, thumbnail, labels: names)
                shown.resize(side: 640)
                let whole = try line(of: shown).text
                #expect(whole.string.hasPrefix(longRating), "\(whole.string) has all the room it wants")
                shown.resize(side: side)
                let (text, isCutOff) = try line(of: shown)
                let what: Comment = "\(text.string), for \(name ?? "no label")"

                // Rating, name and state are there, each of them whole or shorter.
                let isRatingLong = text.string.hasPrefix(longRating)
                #expect(isRatingLong || text.string.hasPrefix(shortRating), what)
                #expect(text.string.hasSuffix(state), what)
                var isNameLong = true
                var letterCount = 0
                if let name {
                    let start = try #require(text.string.range(of: "● "), what).upperBound
                    let end = state.isEmpty ? text.string.endIndex : try #require(text.string.range(of: " · \(state)"), what).lowerBound
                    let word = String(text.string[start..<end])
                    isNameLong = word.hasPrefix(name)
                    letterCount = isNameLong ? name.count : word.count - 1
                    #expect(isNameLong || word.hasSuffix("…") && letterCount > 0 && name.hasPrefix(word.dropLast()), what)
                }

                // One gives way after the other, and nothing does as long as there is room for it.
                let space = narrowestSpace(in: text)
                #expect(space == 0 || !isRatingLong || longRating == shortRating, what)
                #expect(isNameLong || !isRatingLong || longRating == shortRating, what)
                if text.string != whole.string || space < 0 {
                    field.attributedStringValue = whole
                    #expect(try cutsOffItsText(field), "\(whole.string) has room at \(side)")
                }
                // The spaces can be seen, but may be gone beside a single letter if that makes the state
                // whole. "O…" is no narrower than "OK".
                let isNameShortest = name == nil || letterCount == 1 || isNameLong && letterCount == 2
                #expect(space > -2.4 || isNameShortest && !isCutOff, what)
                #expect(name != "OK" || isNameLong, what)
                #expect(!isCutOff || isNameShortest && (!isRatingLong || longRating == shortRating), what)
                if names == .colors {
                    // "G" is the widest first letter of a color.
                    let range = side == 110 && label == .green && state == "Unsupported"
                        ? 1...6 : cutOffBesideAColor[side]?[state]
                    #expect(isCutOff == (label != nil && range?.contains(number) == true), what)
                } else {
                    #expect(!isCutOff || !["", "Missing"].contains(state), what)
                }
            }
        }
    }
}

/// How many points the spaces between the parts are narrower than usual, as a negative number.
private func narrowestSpace(in text: NSAttributedString) -> CGFloat {
    var narrowest: CGFloat = 0
    text.enumerateAttribute(.kern, in: NSRange(location: 0, length: text.length)) { value, range, _ in
        if text.attributedSubstring(from: range).string == " ", let kern = value as? CGFloat {
            narrowest = min(narrowest, kern)
        }
    }
    return narrowest
}

/// At the smallest and the largest size, in the grid and in the filmstrip.
@MainActor
@Test(arguments: CellPlace.allCases)
func whyAPhotoFailedCanBeReadInFull(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    let reasons: [LargePhotoError] = [.missing, .disconnected, .tooSlow, .unreadable, .damaged, .unsupported, .tooLarge, .noMemory]
    for failure in reasons.map(ThumbnailFailure.photo) + [.noFFmpeg] {
        shown.cell.configure(
            item: try cellItem(kind: failure == .noFFmpeg ? .video : .photo), state: .unavailable, failure: failure,
            labels: .colors, layout: place.layout)
        let (text, isCutOff) = try line(of: shown)
        #expect(text.string == LoupeText.state(for: failure))
        #expect(!isCutOff, "\(text.string)")
    }
}

@MainActor
@Test func aStateGetsTheRoomThatTheOthersGiveUp() throws {
    let shown = CellOnScreen(.smallestInGrid)
    defer { shown.close() }
    for (side, label, rating, isMissing, expected) in [
        (96, .red, .stars(.one), true, "★ ● Red · Missing"),
        (96, .red, .stars(.five), true, "★5 ● Red · Missing"),
        (96, .purple, .unrated, true, "● Purple · Missing"),
        (96, .purple, .stars(.five), true, "★5 ● P… · Missing"),
        (96, nil, .stars(.five), true, "★5 · Missing"),
        (96, nil, .rejected, true, "\u{FFFC} · Missing"),
        (96, nil, .stars(.five), false, "★5 · Unsupported"),
        (110, .red, .unrated, false, "● Red · Unsupported"),
        (120, .purple, .unrated, false, "● Purple · Unsupported"),
        (320, .purple, .stars(.five), false, "★★★★★ ● Purple · Unsupported"),
        (320, nil, .rejected, true, "\u{FFFC} Rejected · Missing"),
    ] as [(Double, ChidoriDomain.Label?, Rating, Bool, String)] {
        shown.resize(side: side)
        shown.show(try cellItem(kind: isMissing ? .photo : .unsupported, isMissing: isMissing, label: label, rating: rating))
        let (text, isCutOff) = try line(of: shown)
        #expect(text.string == expected, "at \(side)")
        #expect(!isCutOff, "\(text.string) at \(side)")
    }
}

/// Nobody could read "Purple" anywhere else then.
@MainActor
@Test func theTooltipHasTheColorThatGotShorter() throws {
    let shown = CellOnScreen(.smallestInGrid)
    defer { shown.close() }
    shown.show(try cellItem(isMissing: true, label: .purple, rating: .stars(.five)))
    #expect(shown.cell.tooltip(over: shown.cell.line) == "Purple label")
    #expect(shown.cell.view.accessibilityLabel()?.contains("Purple label") == true)
    shown.show(try cellItem(isMissing: true, label: .purple))
    #expect(shown.cell.tooltip(over: shown.cell.line).hasPrefix("beach.jpg\n"), "it is whole there")
}

@MainActor
@Test func starsGiveWayToALongNameOfALabel() throws {
    let shown = CellOnScreen(.smallestInGrid)
    defer { shown.close() }
    let labels = try naming(.blue, "Print large and matt for Italy")
    for isMissing in [false, true] {
        shown.show(try cellItem(isMissing: isMissing, label: .blue, rating: .stars(.five)), labels: labels)
        let (text, isCutOff) = try line(of: shown)
        #expect(text.string.hasPrefix("★5 ● Pr") && text.string.hasSuffix(isMissing ? "… · Missing" : "…"), "\(text.string)")
        #expect(!isCutOff, "\(text.string)")
    }

    // A short one beside stars that have room.
    shown.show(try cellItem(label: .blue, rating: .stars(.five)), labels: try naming(.blue, "Done"))
    let (text, isCutOff) = try line(of: shown)
    #expect(text.string == "★★★★★ ● Done" && !isCutOff)
}

/// Measuring takes time, and while the user scrolls, every cell gets a line.
@MainActor
@Test func cellsOfTheSameWidthShareALineThatWasMeasuredOnce() throws {
    /// What the text field got, which is the same object as long as nobody makes a copy.
    func text(_ shown: CellOnScreen) throws -> NSAttributedString {
        shown.cell.view.layoutSubtreeIfNeeded()
        return try #require(shown.cell.line?.objectValue as? NSAttributedString)
    }
    func sharesLines(_ isMissing: Bool, _ labels: ColorLabelText) throws -> Bool {
        // New ones each time: a text field that gets an equal text keeps the object it had.
        let cells = [CellOnScreen(.smallestInGrid), CellOnScreen(.smallestInGrid)]
        defer { cells.forEach { $0.close() } }
        for shown in cells {
            shown.show(try cellItem(isMissing: isMissing, label: .purple, rating: .stars(.five)), labels: labels)
        }
        let first = try text(cells[0])
        let isSharedAtOnce = try first === text(cells[1])
        cells[1].resize(side: 320)
        #expect(try first.string != text(cells[1]).string, "another width has a line of its own")
        cells[1].resize(side: 96)
        return try isSharedAtOnce && first === text(cells[1])
    }
    let long = try naming(.purple, "Print large and matt for Italy")
    for labels in [ColorLabelText.colors, long] {
        for isMissing in [false, true] {
            // Other tests fill the same store of lines, which is emptied when it is full. That can
            // happen here too, but not twice within so few lines.
            let isShared = try sharesLines(isMissing, labels) || sharesLines(isMissing, labels)
            #expect(isShared, "missing: \(isMissing)")
        }
    }
}

/// Compared by how much is drawn, because where a symbol lies between two pixels, its edges differ.
@MainActor
@Test func theSymbolOfARejectedPhotoIsLargerInTheGridToo() throws {
    func ink(_ place: CellPlace) throws -> Double {
        let shown = CellOnScreen(place)
        defer { shown.close() }
        shown.show(try cellItem(label: .red, rating: .rejected), try loadedThumbnail(.square))
        let picture = try shown.picture()
        let line = CGRect(x: 0, y: place.cellSize.height - 14, width: place.cellSize.width, height: 14)
        let dot = try #require(picture.bounds(in: line) { $0.saturation > 0.4 })
        let background = Double(picture[0, 0].green)
        return stride(from: line.minY, to: line.maxY, by: 0.5).reduce(0) { sum, y in
            stride(from: 0, to: dot.minX - 1, by: 0.5).reduce(sum) { $0 + 1 - Double(picture[$1, y].green) / background }
        }
    }
    // 10 points instead of 9, in both directions.
    #expect(try ink(.smallestInGrid) > ink(.filmstrip) * 1.1)
}

/// In the grid, the line reaches to the edges of the cell. In the filmstrip, it is filled.
@MainActor
@Test(arguments: CellPlace.filmstrips)
func theFilledLineInTheFilmstripIsAsWideAsThePhoto(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    shown.show(try cellItem(label: .red), try loadedThumbnail(.square))
    let background = try shown.picture()[0, 0]
    shown.cell.selectionState = .active
    let picture = try shown.picture()
    let middle = place.cellSize.height - ThumbnailGridMetrics.filmstripCaptionHeight / 2
    let photo = picture.thumbnail
    #expect(picture[photo.minX - 0.5, middle] == background)
    #expect(picture[photo.maxX, middle] == background)
    #expect(picture[photo.minX, middle] != background)
    #expect(picture[photo.maxX - 0.5, middle] != background)
}
