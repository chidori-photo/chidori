// Scenarios: features/thumbnails/thumbnail-cells.feature, features/labeling/own-label-names.feature
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Both ends of the line below the photo once the cell has its size, and whether they have room.
@MainActor
private func line(of shown: CellOnScreen) throws -> (text: String, isCutOff: Bool) {
    let isCutOff = shown.cell.isLineCutOff
    let ends = shown.cell.texts.dropFirst().map(\.stringValue).filter { !$0.isEmpty }
    return (ends.joined(separator: " | "), isCutOff)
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
        var sizes: Set<CGFloat> = []
        for text in shown.cell.texts.dropFirst().map(\.attributedStringValue) {
            text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { font, _, _ in
                sizes.insert((font as? NSFont)?.pointSize ?? 0)
            }
        }
        let text = try line(of: shown).text
        #expect(sizes == [place.layout == .grid ? 11 : 10], "\(text)")
    }
}

@MainActor
@Test func starsGiveWayToTheStateAndTheNameOfALabel() throws {
    let shown = CellOnScreen(.smallestInGrid)
    defer { shown.close() }
    for label in ChidoriDomain.Label.allCases {
        let name = ColorLabelText.colors.name(for: label)
        for stars in Rating.Stars.allCases {
            shown.show(try cellItem(label: label, rating: .stars(stars)), try loadedThumbnail(.square))
            let (text, isCutOff) = try line(of: shown)
            #expect(!isCutOff, "\(text)")
            #expect(text == "\(RatingText.stars(stars)) | ● \(name)", "they have room beside each color")
        }
    }
    shown.show(try cellItem(isMissing: true, label: .purple, rating: .stars(.five)))
    #expect(try line(of: shown).text == "★5 · Missing | ● Pur…")

    // The same cell with other sizes of the thumbnails, 160 points as at first and back.
    shown.cell.view.frame.size.width = ThumbnailGridMetrics.gridCellSize(side: ThumbnailGridMetrics.defaultSide).width
    #expect(try line(of: shown).text == "★★★★★ · Missing | ● Purple")
    shown.cell.view.frame.size.width = CellPlace.smallestInGrid.cellSize.width
    #expect(try line(of: shown).text == "★5 · Missing | ● Pur…")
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
    96: ["Unsupported": 1...6, "Unavailable": 2...5],
    104: ["Unsupported": 2...5],
]

/// Every combination of rating, label and state at one size of the thumbnails.
@MainActor
@Test(arguments: [96.0, 104, 110, 120, 160, 320])
func whatGivesWayBelowAPhotoDoesSoInItsOrder(side: Double) throws {
    let shown = CellOnScreen(.smallestInGrid)
    defer { shown.close() }
    let (start, end) = (try #require(shown.cell.line), try #require(shown.cell.labelText))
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
            case .rejected: ("\u{FFFC} Rejected", "\u{FFFC}")
            }
            for (state, item, thumbnail) in try photosInEachState(label, rating) {
                func line(_ rating: String) -> String { [rating, state].filter { !$0.isEmpty }.joined(separator: " · ") }
                shown.show(item, thumbnail, labels: names)
                shown.resize(side: 640)
                shown.cell.view.layoutSubtreeIfNeeded()
                #expect(start.stringValue == line(longRating), "it has all the room it wants")
                #expect(end.stringValue == (name.map { "● \($0)" } ?? ""))
                let widths = [start, end].map { $0.attributedStringValue.size().width }
                let wholeWidth = widths[0] + widths[1] + (widths.allSatisfy { $0 > 0 } ? 6 : 0)
                shown.resize(side: side)
                let isOverEdge = shown.cell.isLineCutOff
                let what: Comment = "\(start.stringValue) | \(end.stringValue), for \(name ?? "no label")"
                #expect(!isOverEdge, what)

                // Rating, name and state are there, each of them whole or shorter.
                let isRatingLong = start.stringValue == line(longRating)
                let isCutOff = !isRatingLong && start.stringValue != line(shortRating)
                if isCutOff {
                    #expect(start.stringValue.hasSuffix("…") && line(shortRating).hasPrefix(start.stringValue.dropLast()), what)
                }
                var isNameLong = true
                var letterCount = 0
                if let name {
                    let word = end.stringValue.dropFirst(2)
                    isNameLong = word == name
                    letterCount = isNameLong ? name.count : word.count - 1
                    #expect(isNameLong || word.hasSuffix("…") && letterCount > 0 && name.hasPrefix(word.dropLast()), what)
                }

                // One gives way after the other, and nothing does as long as there is room for it.
                let space = min(narrowestSpace(in: start.attributedStringValue), narrowestSpace(in: end.attributedStringValue))
                let isRatingShort = !isRatingLong || longRating == shortRating
                #expect(space == 0 || isRatingShort, what)
                #expect(isNameLong || isRatingShort, what)
                if isCutOff || !isRatingLong || !isNameLong || space < 0 {
                    #expect(wholeWidth > start.bounds.width - 4, "it has room at \(side): \(what)")
                }
                // The spaces can be seen, but may be gone beside a single letter if that makes the state
                // whole. "O…" is no narrower than "OK".
                let isNameShortest = name == nil || letterCount == 1 || isNameLong && letterCount == 2
                #expect(space > -2.4 || isNameShortest && !isCutOff, what)
                #expect(name != "OK" || isNameLong, what)
                #expect(!isCutOff || isNameShortest && isRatingShort, what)
                #expect(!isCutOff || !["", "Missing"].contains(state), what)
                if names == .colors {
                    let isExpected = label != nil && cutOffBesideAColor[side]?[state]?.contains(number) == true
                    #expect(isCutOff == isExpected, what)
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
        #expect(text == LoupeText.state(for: failure))
        #expect(!isCutOff, "\(text)")
    }
}

@MainActor
@Test func aStateGetsTheRoomThatTheOthersGiveUp() throws {
    let shown = CellOnScreen(.smallestInGrid)
    defer { shown.close() }
    for (side, label, rating, isMissing, expected) in [
        (96, .red, .stars(.one), true, "★ · Missing | ● Red"),
        (96, .red, .stars(.five), true, "★5 · Missing | ● Red"),
        (96, .purple, .unrated, true, "Missing | ● Purple"),
        (96, .purple, .stars(.five), true, "★5 · Missing | ● Pur…"),
        (96, nil, .stars(.five), true, "★★★★★ · Missing"),
        (96, nil, .rejected, true, "\u{FFFC} · Missing"),
        (96, nil, .stars(.five), false, "★5 · Unsupported"),
        (110, .red, .unrated, false, "Unsupported | ● Red"),
        (120, .purple, .unrated, false, "Unsupported | ● Purple"),
        (320, .purple, .stars(.five), false, "★★★★★ · Unsupported | ● Purple"),
        (320, nil, .rejected, true, "\u{FFFC} Rejected · Missing"),
    ] as [(Double, ChidoriDomain.Label?, Rating, Bool, String)] {
        shown.resize(side: side)
        shown.show(try cellItem(kind: isMissing ? .photo : .unsupported, isMissing: isMissing, label: label, rating: rating))
        let (text, isCutOff) = try line(of: shown)
        #expect(text == expected, "at \(side)")
        #expect(!isCutOff, "\(text) at \(side)")
    }
}

/// Nobody could read "Purple" anywhere else then.
@MainActor
@Test func theTooltipHasTheColorThatGotShorter() throws {
    let shown = CellOnScreen(.smallestInGrid)
    defer { shown.close() }
    shown.show(try cellItem(isMissing: true, label: .purple, rating: .stars(.five)))
    #expect(try shown.cell.tooltipOverLabel() == "Purple label")
    #expect(shown.cell.view.accessibilityLabel()?.contains("Purple label") == true)
    shown.show(try cellItem(isMissing: true, label: .purple))
    #expect(try shown.cell.tooltipOverLabel().hasPrefix("beach.jpg\n"), "it is whole there")
}

@MainActor
@Test func starsGiveWayToALongNameOfALabel() throws {
    let shown = CellOnScreen(.smallestInGrid)
    defer { shown.close() }
    let labels = try naming(.blue, "Print large and matt for Italy")
    for isMissing in [false, true] {
        shown.show(try cellItem(isMissing: isMissing, label: .blue, rating: .stars(.five)), labels: labels)
        let (text, isCutOff) = try line(of: shown)
        #expect(text.hasPrefix(isMissing ? "★5 · Missing | ● P" : "★5 | ● Pr") && text.hasSuffix("…"), "\(text)")
        #expect(!isCutOff, "\(text)")
    }

    // A short one beside stars that have room.
    shown.show(try cellItem(label: .blue, rating: .stars(.five)), labels: try naming(.blue, "Done"))
    let (text, isCutOff) = try line(of: shown)
    #expect(text == "★★★★★ | ● Done" && !isCutOff)
}

/// Measuring takes time, and while the user scrolls, every cell gets a line.
@MainActor
@Test func cellsOfTheSameWidthShareALineThatWasMeasuredOnce() throws {
    /// What the text field got, which is the same object as long as nobody makes a copy.
    func text(_ shown: CellOnScreen) throws -> NSAttributedString {
        shown.cell.view.layoutSubtreeIfNeeded()
        return try #require(shown.cell.labelText?.objectValue as? NSAttributedString)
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
        #expect(try first !== text(cells[1]), "another width has a line of its own")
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
        shown.show(try cellItem(isMissing: false, label: .purple, rating: .rejected), try loadedThumbnail(.square))
        let picture = try shown.picture()
        let line = picture.captions
        let background = Double(picture.cell.green)
        return stride(from: line.minY, to: line.maxY, by: 0.5).reduce(0) { sum, y in
            stride(from: 1, to: 20, by: 0.5).reduce(sum) { $0 + 1 - Double(picture[$1, y].green) / background }
        }
    }
    // 10 points instead of 9, in both directions.
    #expect(try ink(.smallestInGrid) > ink(.filmstrip) * 1.1)
}

@MainActor
@Test(arguments: CellPlace.filmstrips)
func theFilledLineInTheFilmstripHasRoomForBothEnds(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    shown.show(try cellItem(label: .red), try loadedThumbnail(.square))
    let background = try shown.picture().cell
    shown.cell.selectionState = .active
    let picture = try shown.picture()
    let (line, middle) = (shown.filledText, shown.filledText.midY)
    #expect(picture[line.minX - 0.5, middle] == background)
    #expect(picture[line.maxX, middle] == background)
    #expect(picture[line.minX, middle] != background)
    #expect(picture[line.maxX - 0.5, middle] != background)
}
