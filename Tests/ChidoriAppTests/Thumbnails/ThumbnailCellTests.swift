// Covers features/thumbnails/thumbnail-cells.feature.
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let appearances: [NSAppearance.Name] = [
    .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
]

/// Colored, as only labels, selection and colorful photos are.
private func isColored(_ pixel: CellPicture.Pixel) -> Bool {
    pixel.saturation > 0.4
}

@MainActor
private func texts(of cell: ThumbnailCollectionItem) throws -> (name: NSTextField, caption: NSTextField) {
    let fields = cell.view.subviews.compactMap { $0 as? NSTextField }
    try #require(fields.count == 2)
    return (fields[0], fields[1])
}

@MainActor
@Test(arguments: CellPlace.allCases)
func squarePhotosAreShownUpToTheirCorners(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    shown.show(try cellItem(), try loadedThumbnail(.square))
    let picture = try shown.picture()
    let area = picture.thumbnail
    let photo = picture[area.midX, area.midY]
    #expect(picture[area.minX, area.minY] == photo)
    #expect(picture[area.maxX - 0.5, area.minY] == photo)
    #expect(picture[area.minX, area.maxY - 0.5] == photo)
    #expect(picture[area.maxX - 0.5, area.maxY - 0.5] == photo)
}

@MainActor
@Test(arguments: CellPlace.allCases, PhotoShape.allCases)
func labelIsBelowThePhotoAndNextToItsName(place: CellPlace, shape: PhotoShape) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    let state = try loadedThumbnail(shape)
    shown.show(try cellItem(), state)
    let unlabeled = try shown.picture()
    #expect(unlabeled.bounds(in: unlabeled.captions, of: isColored) == nil)

    for label in ChidoriDomain.Label.allCases {
        shown.show(try cellItem(label: label), state)
        let picture = try shown.picture()
        #expect(picture.showsSameThumbnail(as: unlabeled), "\(label)")

        let dot = try #require(picture.bounds(in: picture.captions, of: isColored), "\(label)")
        // Large enough to tell its color, and as wide as it is high.
        #expect(dot.width >= 5 && abs(dot.width - dot.height) <= 1, "\(label): \(dot)")
        // The name begins right after it, on the same line.
        let background = picture[0, dot.midY]
        let afterDot = CGRect(x: dot.maxX + 1, y: dot.minY, width: 7, height: dot.height)
        #expect(picture.bounds(in: afterDot) { $0.contrast(to: background) > 2 } != nil, "\(label)")
        // Dot and name are centered together.
        let line = CGRect(x: 0, y: dot.minY, width: place.cellSize.width, height: dot.height)
        let words = try #require(picture.bounds(in: line) { $0.contrast(to: background) > 1.3 })
        #expect(abs(words.midX - place.cellSize.width / 2) <= 2, "\(label): \(words)")
        let caption = try texts(of: shown.cell).caption
        #expect(caption.stringValue.contains(ColorLabelText.colors.name(for: label)))
    }
}

@MainActor
@Test func labelNameIsReadableAtTheSmallestSize() throws {
    let shown = CellOnScreen(.smallestInGrid)
    defer { shown.close() }
    let caption = try texts(of: shown.cell).caption
    /// Whether the text is cut off: AppKit then offers a larger frame for it.
    func isCutOff() throws -> Bool {
        _ = try shown.picture()
        let cell = try #require(caption.cell)
        return cell.expansionFrame(withFrame: caption.bounds, in: caption) != .zero
    }
    for label in ChidoriDomain.Label.allCases {
        let name = ColorLabelText.colors.name(for: label)
        shown.show(try cellItem(label: label), try loadedThumbnail(.square))
        #expect(try !isCutOff(), "\(caption.stringValue)")
        shown.show(try cellItem(isMissing: true, label: label))
        #expect(try !isCutOff(), "\(caption.stringValue)")
        shown.show(try cellItem(kind: .unsupported, label: label))
        let text = caption.stringValue
        let nameRange = try #require(text.range(of: "\(name.prefix(1))…"))
        let stateRange = try #require(text.range(of: "Unsupported"))
        #expect(nameRange.upperBound < stateRange.lowerBound, "\(text)")
        // As much of the state as fits is shown, not just the label.
        let picture = try shown.picture()
        let line = CGRect(x: 0, y: CellPlace.smallestInGrid.cellSize.height - 11, width: 104, height: 11)
        let words = try #require(picture.bounds(in: line) { $0.contrast(to: picture[0, 0]) > 1.3 })
        #expect(words.width > 80, "\(text): \(words)")
    }
}

@MainActor
@Test func labelsAndStatesAreEasyToRead() throws {
    let shown = CellOnScreen(.filmstrip)
    defer { shown.close() }
    for item in [try cellItem(label: .red), try cellItem(isMissing: true)] {
        shown.show(item, .loading)
        let text = try texts(of: shown.cell).caption.attributedStringValue
        // The dot is first and has the label's color, so this looks at the last letter.
        let color = try #require(
            text.attribute(.foregroundColor, at: text.length - 1, effectiveRange: nil) as? NSColor)
        for (appearance, white) in zip(appearances, [1, 0.12, 1, 0.12]) {
            #expect(try contrast(of: color, onWhite: white, in: appearance) >= 4.5, "\(text.string), \(appearance.rawValue)")
        }
    }
}

@MainActor
@Test(arguments: CellPlace.allCases)
func cellsKeepTheirSizeAndTheirTextsInPlace(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    let (name, caption) = try texts(of: shown.cell)
    let thumbnail = try #require(shown.cell.view.subviews.first { $0 is NSImageView })
    shown.show(try cellItem(), try loadedThumbnail(.landscape))
    _ = try shown.picture()
    let expected = [thumbnail.frame, name.frame, caption.frame]

    func check(_ what: String) throws {
        let picture = try shown.picture()
        #expect(shown.cell.view.frame.size == place.cellSize, "\(what)")
        #expect([thumbnail.frame, name.frame, caption.frame] == expected, "\(what)")
        for view in shown.cell.view.subviews {
            #expect(shown.cell.view.bounds.contains(view.frame), "\(what): \(view.frame)")
        }
        // The last row of pixels is empty, so no text is cut off there.
        let last = CGRect(x: 0, y: place.cellSize.height - 0.5, width: place.cellSize.width, height: 0.5)
        #expect(picture.colors(in: last).count == 1, "\(what)")
    }

    #expect(thumbnail.frame.size == CGSize(width: place.side, height: place.side))
    for file in [
        "a.jpg", String(repeating: "long name ", count: 20) + ".jpg", "日本の写真.jpg",
        "ภาพถ่ายที่ชายหาด.jpg", "🏖️🌊.jpg", "two\nlines.jpg",
    ] {
        shown.show(try cellItem(named: file), try loadedThumbnail(.portrait))
        try check(file)
        // The name has one line. Emoji may hang into the space above the next.
        let below = CGRect(x: 0, y: place.cellSize.height - 11, width: place.cellSize.width, height: 11)
        #expect(try shown.picture().colors(in: below).count == 1, "\(file)")
    }
    for label in ChidoriDomain.Label.allCases.map(Optional.some) + [nil] {
        let text = label.map(ColorLabelText.colors.name(for:)) ?? "no label"
        for state: ThumbnailState? in [nil, .loading, .unavailable, try loadedThumbnail(.square)] {
            shown.show(try cellItem(label: label), state)
            try check("\(text), \(state.map { "\($0)".prefix(12) } ?? "no thumbnail yet")")
        }
        shown.show(try cellItem(isMissing: true, label: label))
        try check("\(text), missing")
        shown.show(try cellItem(kind: .unsupported, label: label))
        try check("\(text), unsupported")
    }
    shown.cell.configurePlaceholder(itemID: 2, layout: place.layout)
    try check("details not read yet")
    shown.cell.configureUnavailable(itemID: 3, layout: place.layout)
    try check("details unavailable")
    shown.cell.selectionState = .selected
    try check("selected")
}

@MainActor
@Test(arguments: CellPlace.allCases, appearances)
func symbolsAreSmallAndReadable(place: CellPlace, appearance: NSAppearance.Name) throws {
    let shown = CellOnScreen(place, appearance: appearance)
    defer { shown.close() }
    let side = place.side
    let cases: [(String, () throws -> Void)] = [
        ("missing", { shown.show(try cellItem(isMissing: true), .unavailable) }),
        ("unsupported", { shown.show(try cellItem(kind: .unsupported)) }),
        ("loading for long", { shown.showLoading(try cellItem()) }),
        ("loading video", { shown.showLoading(try cellItem(kind: .video)) }),
        ("unavailable", { shown.show(try cellItem(), .unavailable) }),
        ("details not read for long", {
            shown.cell.configurePlaceholder(itemID: 2, layout: place.layout)
            shown.cell.showsLoadingSymbol = true
        }),
        ("details unavailable", { shown.cell.configureUnavailable(itemID: 3, layout: place.layout) }),
        // A cell that showed a photo before draws the symbol no larger.
        ("missing after a photo", {
            shown.show(try cellItem(), try loadedThumbnail(.square))
            shown.show(try cellItem(isMissing: true), .unavailable)
        }),
    ]
    // How strong the text below a photo is. Not every case has one.
    shown.show(try cellItem(isMissing: true), .unavailable)
    let text = try shown.picture()
    let textContrast = text.colors(in: text.captions).map { $0.contrast(to: text[0, 0]) }.max() ?? 1
    for (what, show) in cases {
        try show()
        let picture = try shown.picture()
        let area = picture.thumbnail
        // The badge of a video isn't quiet.
        let symbolArea = what == "loading video" ? picture.aboveBadges : area
        let square = picture[area.minX + 4, area.minY + 4]
        #expect(square.contrast(to: picture[0, 0]) > 1.05, "\(what): the square can't be seen")

        // WCAG asks for 3:1 for symbols.
        let symbol = try #require(picture.bounds(in: symbolArea) { $0.contrast(to: square) >= 3 }, "\(what)")
        let size = max(symbol.width, symbol.height)
        #expect(size >= 16 && size <= side / 3, "\(what): \(symbol)")
        #expect(abs(symbol.midX - area.midX) <= 2 && abs(symbol.midY - area.midY) <= 2, "\(what): \(symbol)")

        // Much quieter than the text below it.
        let strongest = picture.colors(in: symbolArea).map { $0.contrast(to: square) }.max() ?? 1
        #expect(strongest < textContrast / 2, "\(what)")
    }
}

/// The words below the photo say it too, but a symbol is seen first.
@MainActor
@Test(arguments: CellPlace.allCases)
func aFailedThumbnailLooksDifferentFromOneThatIsLoading(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    func picture(_ kind: MediaKind, _ state: ThumbnailState?, isMissing: Bool = false) throws -> CellPicture {
        shown.show(try cellItem(kind: kind, isMissing: isMissing), state)
        shown.cell.showsLoadingSymbol = true
        return try shown.picture()
    }
    // Videos have a badge as well, which would make each picture another one.
    let (loading, loadingVideo) = (try picture(.photo, .loading), try picture(.video, .loading))
    #expect(!loading.showsSameThumbnail(as: loadingVideo, aboveBadges: true), "photo and video")
    #expect(try picture(.photo, nil).showsSameThumbnail(as: loading))
    #expect(try picture(.video, nil).showsSameThumbnail(as: loadingVideo, aboveBadges: true))

    let failed = try picture(.photo, .unavailable)
    #expect(!failed.showsSameThumbnail(as: loading))
    #expect(!failed.showsSameThumbnail(as: loadingVideo, aboveBadges: true))
    #expect(try picture(.video, .unavailable).showsSameThumbnail(as: failed, aboveBadges: true))
    shown.cell.configureUnavailable(itemID: 3, layout: place.layout)
    #expect(try shown.picture().showsSameThumbnail(as: failed), "details unavailable")

    for kind in [MediaKind.photo, .video] {
        let missing = try picture(kind, .unavailable, isMissing: true)
        for other in [loading, loadingVideo, failed, try picture(.unsupported, nil)] {
            #expect(!missing.showsSameThumbnail(as: other, aboveBadges: true), "missing")
        }
    }
}

@MainActor
@Test func smallThumbnailsFillTheirSquareAfterASymbol() throws {
    let shown = CellOnScreen(.largestInGrid)
    defer { shown.close() }
    shown.show(try cellItem(), .loading)
    shown.show(try cellItem(), try loadedThumbnail(.landscape, scale: 0.125))
    let picture = try shown.picture()
    let area = picture.thumbnail
    #expect(picture[area.minX + 1, area.midY] == picture[area.midX, area.midY])
    #expect(picture[area.maxX - 2, area.midY] == picture[area.midX, area.midY])
}

@MainActor
@Test func cellsFollowAChangeBetweenLightAndDark() throws {
    let shown = CellOnScreen(.smallestInGrid)
    defer { shown.close() }
    shown.show(try cellItem(label: .blue), .loading)
    shown.cell.selectionState = .selected
    _ = try shown.picture()
    for appearance in appearances.reversed() {
        shown.use(appearance)
        let changed = try shown.picture()
        let square = changed[changed.thumbnail.minX + 6, changed.thumbnail.minY + 6]
        // The space around the photo has the color of the selection.
        let background = changed[0, changed.captions.maxY - 1]
        let isDark = [.darkAqua, .accessibilityHighContrastDarkAqua].contains(appearance)
        #expect(square.contrast(to: background) > 1.05, "\(appearance.rawValue)")
        #expect(isDark == (square.luminance > background.luminance), "\(appearance.rawValue)")

        let new = CellOnScreen(.smallestInGrid, appearance: appearance)
        defer { new.close() }
        new.show(try cellItem(label: .blue), .loading)
        new.cell.selectionState = .selected
        let expected = try new.picture()
        #expect(changed.showsSameThumbnail(as: expected), "\(appearance.rawValue)")
        #expect(changed[1, 1] == expected[1, 1], "the outline, \(appearance.rawValue)")
    }
}

/// Scenario "The active photo looks different" in features/browsing/selection.feature.
@MainActor
@Test(arguments: CellPlace.allCases)
func theActivePhotoHasAFilledName(place: CellPlace) throws {
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
        let shown = CellOnScreen(place, appearance: appearance)
        defer { shown.close() }
        shown.show(try cellItem(), try loadedThumbnail(.square))
        shown.cell.selectionState = .selected
        let selected = try shown.picture()
        shown.cell.selectionState = .active
        let active = try shown.picture()
        #expect(active.showsSameThumbnail(as: selected), "nothing more covers the photo")

        let name = shown.nameFrame
        let background = active[name.minX + 1, name.minY + 1]
        #expect(background != selected[name.minX + 1, name.minY + 1], "\(appearance.rawValue)")
        #expect(active[name.maxX - 1, name.maxY - 1] == background, "a plain rectangle")
        let text = active.colors(in: name).max { $0.contrast(to: background) < $1.contrast(to: background) }
        #expect(try #require(text).contrast(to: background) >= 4.5, "\(appearance.rawValue)")

        // A recycled cell shows the next photo without it.
        shown.cell.selectionState = .none
        #expect(try shown.picture()[name.minX + 1, name.minY + 1] == selected[name.minX + 1, name.minY + 1])
    }
}

@MainActor
@Test(arguments: CellPlace.allCases)
func selectionIsAnOutlineAndTheBlueLabelADot(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    let state = try loadedThumbnail(.square)
    shown.show(try cellItem(label: .blue), state)
    let labeled = try shown.picture()
    #expect(labeled.bounds(in: labeled.thumbnail, of: isColored) == nil)

    shown.show(try cellItem(), state)
    shown.cell.selectionState = .selected
    let selected = try shown.picture()
    #expect(selected.bounds(in: selected.captions, of: isColored) == nil)
    #expect(selected.bounds(in: CGRect(origin: .zero, size: place.cellSize), of: isColored)
        == selected.thumbnail.insetBy(dx: -4, dy: -4))
}

/// Blue where the keys go, and gray elsewhere.
@MainActor
@Test(arguments: CellPlace.allCases, [NSAppearance.Name.aqua, .darkAqua])
func theSpaceAroundASelectedPhotoIsFilled(place: CellPlace, appearance: NSAppearance.Name) throws {
    let shown = CellOnScreen(place, appearance: appearance)
    defer { shown.close() }
    // The square beside a photo that isn't square keeps its gray too.
    for (shape, color) in [(PhotoShape.square, NSColor.white), (.square, .black), (.square, .systemBlue), (.landscape, .gray)] {
        shown.show(try cellItem(), try loadedThumbnail(shape, color: color))
        shown.cell.selectionState = .none
        let plain = try shown.picture()
        shown.cell.selectionState = .selected
        for isEmphasized in [true, false] {
            shown.cell.isEmphasized = isEmphasized
            let selected = try shown.picture()
            let photo = selected.thumbnail
            #expect(selected.showsSameThumbnail(as: plain), "nothing lies over the photo")
            #expect(selected.colors(in: selected.captions) == plain.colors(in: selected.captions))
            let sides = [
                CGRect(x: 0, y: 0, width: photo.maxX + 4, height: 4),
                CGRect(x: 0, y: photo.maxY, width: photo.maxX + 4, height: 4),
                CGRect(x: 0, y: 0, width: 4, height: photo.maxY + 4),
                CGRect(x: photo.maxX, y: 0, width: 4, height: photo.maxY + 4),
            ]
            let outline = selected[0, 0]
            #expect(sides.allSatisfy { selected.colors(in: $0) == [outline] }, "one color all around")
            #expect(isColored(outline) == isEmphasized)
            #expect(outline.contrast(to: plain[0, 0]) >= 3, "\(outline)")
        }
        // A recycled cell shows the next photo without it.
        shown.cell.selectionState = .none
        #expect(try shown.picture()[0, 0] == plain[0, 0])
    }
}

/// Scenario "The selection is gray where the keys don't go" in features/browsing/selection.feature.
@MainActor
@Test(arguments: CellPlace.allCases, [NSAppearance.Name.aqua, .darkAqua])
func theActivePhotoStillDiffersInAGraySelection(place: CellPlace, appearance: NSAppearance.Name) throws {
    let shown = CellOnScreen(place, appearance: appearance)
    defer { shown.close() }
    shown.cell.isEmphasized = false
    let name = shown.nameFrame
    for label in ChidoriDomain.Label.allCases.map(Optional.some) + [nil] {
        shown.show(try cellItem(label: label), try loadedThumbnail(.square))
        shown.cell.selectionState = .selected
        let selected = try shown.picture()
        shown.cell.selectionState = .active
        let active = try shown.picture()
        let fill = active[name.minX + 1, name.minY + 1]
        #expect(fill != selected[name.minX + 1, name.minY + 1])
        #expect(!isColored(fill))
        let strongest = active.colors(in: name).map { $0.contrast(to: fill) }.max() ?? 1
        #expect(strongest >= 4.5, "\(strongest)")
        // As after the keys come back.
        shown.cell.isEmphasized = true
        #expect(isColored(try shown.picture()[name.minX + 1, name.minY + 1]))
        shown.cell.isEmphasized = false
        #expect(try shown.picture().colors(in: name) == active.colors(in: name))
    }
}

/// Scenario: I see which photo a menu is about, in features/browsing/media-item-actions.feature.
@MainActor
@Test(arguments: CellPlace.allCases, appearances)
func theOutlineForAMenuIsDashedAroundThePhoto(place: CellPlace, appearance: NSAppearance.Name) throws {
    let shown = CellOnScreen(place, appearance: appearance)
    defer { shown.close() }
    shown.show(try cellItem(), try loadedThumbnail(.square))
    let plain = try shown.picture()
    /// Along the upper edge, beside the photo: whether each half point differs from the background.
    func line(_ picture: CellPicture) -> [Bool] {
        let area = picture.thumbnail
        return stride(from: area.minX, to: area.maxX, by: 0.5).map {
            picture[$0, area.minY - 2].contrast(to: plain[0, 0]) >= 3
        }
    }
    #expect(!line(plain).contains(true))
    shown.cell.isOutlinedForMenu = true
    let picture = try shown.picture()
    // WCAG asks for 3:1. The dashes tell it from the outline of a selected photo, also a gray one.
    let marks = line(picture)
    let dashes = zip(marks, marks.dropFirst()).count { !$0 && $1 }
    #expect(dashes >= 5 && marks.contains(true) && marks.contains(false), "\(dashes) dashes")
    #expect(picture.showsSameThumbnail(as: plain), "nothing covers the photo")
    #expect(picture.bounds(in: CGRect(origin: .zero, size: place.cellSize), of: isColored) == nil)
    let below = CGRect(
        x: 0, y: picture.thumbnail.maxY + 4, width: place.cellSize.width,
        height: place.cellSize.height - picture.thumbnail.maxY - 4)
    #expect(picture.colors(in: below) == plain.colors(in: below), "nor its name")
    shown.cell.selectionState = .selected
    shown.cell.isOutlinedForMenu = false
    let selected = try shown.picture()
    #expect(!line(selected).contains(false), "the outline of a selected photo has no gaps")
}
