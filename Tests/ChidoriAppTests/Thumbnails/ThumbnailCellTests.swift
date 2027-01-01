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
func labelIsAtTheRightBelowThePhotoAndNextToItsName(place: CellPlace, shape: PhotoShape) throws {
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
        let background = picture.cell
        let afterDot = CGRect(x: dot.maxX + 1, y: dot.minY, width: 7, height: dot.height)
        #expect(picture.bounds(in: afterDot) { $0.contrast(to: background) > 2 } != nil, "\(label)")
        // Nothing is at the left, and the name ends near the edge of the cell.
        let line = CGRect(x: 1, y: dot.minY, width: place.cellSize.width - 2, height: dot.height)
        let words = try #require(picture.bounds(in: line) { $0.contrast(to: background) > 1.3 })
        #expect(words.minX >= dot.minX - 1, "\(label): \(words)")
        #expect((4...8).contains(place.cellSize.width - words.maxX), "\(label): \(words)")
        #expect(shown.cell.labelText?.stringValue == "● \(ColorLabelText.colors.name(for: label))")
    }
}

@MainActor
@Test func labelNameIsReadableAtTheSmallestSize() throws {
    let shown = CellOnScreen(.smallestInGrid)
    defer { shown.close() }
    for label in ChidoriDomain.Label.allCases {
        let name = ColorLabelText.colors.name(for: label)
        shown.show(try cellItem(label: label), try loadedThumbnail(.square))
        #expect(shown.cell.labelText?.stringValue == "● \(name)" && !shown.cell.isLineCutOff)
        shown.show(try cellItem(isMissing: true, label: label))
        #expect(shown.cell.labelText?.stringValue == "● \(name)" && !shown.cell.isLineCutOff)
        #expect(shown.cell.line?.stringValue == "Missing")
        // Beside a longer state, as much of the name as fits.
        shown.show(try cellItem(kind: .unsupported, label: label))
        #expect(shown.cell.line?.stringValue == "Unsupported" && !shown.cell.isLineCutOff)
        #expect(shown.cell.labelText?.stringValue.hasPrefix("● \(name.prefix(1))") == true)
    }
}

@MainActor
@Test func labelsAndStatesAreEasyToRead() throws {
    let shown = CellOnScreen(.filmstrip)
    defer { shown.close() }
    for item in [try cellItem(label: .red), try cellItem(isMissing: true)] {
        shown.show(item, .loading)
        let text = try #require(shown.cell.texts.last { !$0.stringValue.isEmpty }).attributedStringValue
        // The dot is first and has the label's color, so this looks at the last letter.
        let color = try #require(
            text.attribute(.foregroundColor, at: text.length - 1, effectiveRange: nil) as? NSColor)
        // A cell that isn't selected, a selected one and the active one.
        for (light, dark) in [(0.85, 0.22), (0.67, 0.36), (0.62, 0.39)] {
            for (appearance, white) in zip(appearances, [light, dark, light, dark]) {
                #expect(
                    try contrast(of: color, onWhite: white, in: appearance) >= 4.5,
                    "\(text.string), \(white), \(appearance.rawValue)")
            }
        }
    }
}

@MainActor
@Test(arguments: CellPlace.allCases)
func cellsKeepTheirSizeAndTheirTextsInPlace(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    let texts = shown.cell.texts
    let thumbnail = try #require(shown.cell.view.subviews.first { $0 is NSImageView })
    shown.show(try cellItem(), try loadedThumbnail(.landscape))
    _ = try shown.picture()
    let expected = [thumbnail.frame] + texts.map(\.frame)

    func check(_ what: String) throws {
        let picture = try shown.picture()
        #expect(shown.cell.view.frame.size == place.cellSize, "\(what)")
        #expect([thumbnail.frame] + texts.map(\.frame) == expected, "\(what)")
        for view in shown.cell.view.subviews {
            #expect(shown.cell.view.bounds.contains(view.frame), "\(what): \(view.frame)")
        }
        // The last row of pixels above the hairline is empty, so no text is cut off there.
        let last = CGRect(x: 1, y: place.cellSize.height - 1, width: place.cellSize.width - 2, height: 0.5)
        #expect(picture.colors(in: last).count == 1, "\(what)")
    }

    #expect(thumbnail.frame.size == CGSize(width: place.side, height: place.side))
    for file in [
        "a.jpg", String(repeating: "long name ", count: 20) + ".jpg", "日本の写真.jpg",
        "ภาพถ่ายที่ชายหาด.jpg", "🏖️🌊.jpg", "two\nlines.jpg",
    ] {
        shown.show(try cellItem(named: file), try loadedThumbnail(.portrait))
        try check(file)
        // The name has one line. Emoji may hang into the space above the photo.
        let below = CGRect(x: 1, y: place.cellSize.height - 14, width: place.cellSize.width - 2, height: 13)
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
    for state in [ThumbnailCollectionItem.SelectionState.selected, .active, .single] {
        shown.cell.selectionState = state
        try check("\(state)")
    }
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
    let textContrast = text.colors(in: text.captions).map { $0.contrast(to: text.cell) }.max() ?? 1
    for (what, show) in cases {
        try show()
        let picture = try shown.picture()
        let area = picture.thumbnail
        // The badge of a video isn't quiet.
        let symbolArea = what == "loading video" ? picture.aboveBadges : area
        let square = picture[area.minX + 4, area.minY + 4]
        // Only a photo that is still to come has an area of its own.
        let isWaiting = what.contains("loading") || what.contains("not read")
        #expect((square != picture.cell) == isWaiting, "\(what)")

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
    shown.cell.selectionState = .active
    _ = try shown.picture()
    for appearance in appearances.reversed() {
        shown.use(appearance)
        let changed = try shown.picture()
        let square = changed[changed.thumbnail.minX + 6, changed.thumbnail.minY + 6]
        let background = changed.cell
        let isDark = [.darkAqua, .accessibilityHighContrastDarkAqua].contains(appearance)
        #expect(square.contrast(to: background) > 1.05, "\(appearance.rawValue)")
        #expect(isDark == (square.luminance > background.luminance), "\(appearance.rawValue)")

        let new = CellOnScreen(.smallestInGrid, appearance: appearance)
        defer { new.close() }
        new.show(try cellItem(label: .blue), .loading)
        new.cell.selectionState = .active
        let expected = try new.picture()
        #expect(changed.showsSameThumbnail(as: expected), "\(appearance.rawValue)")
        #expect(changed.cell == expected.cell, "\(appearance.rawValue)")
        #expect(changed[8, 60] == expected[8, 60], "the outline, \(appearance.rawValue)")
    }
}

/// Scenario "The active photo looks different" in features/browsing/selection.feature.
@MainActor
@Test(arguments: CellPlace.allCases)
func selectedCellsDifferAndOnlyTheActivePhotoHasTheOutline(place: CellPlace) throws {
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
        let shown = CellOnScreen(place, appearance: appearance)
        defer { shown.close() }
        let photo = try loadedThumbnail(.square)
        for (item, state) in [
            (try cellItem(), photo), (try cellItem(rating: .rejected), photo), (try cellItem(isMissing: true), photo),
            (try cellItem(isMissing: true), nil), (try cellItem(), .loading), (try cellItem(), .unavailable),
        ] as [(MediaItem, ThumbnailState?)] {
            shown.show(item, state)
            func picture(_ state: ThumbnailCollectionItem.SelectionState) throws -> CellPicture {
                shown.cell.selectionState = state
                return try shown.picture()
            }
            func outline(_ picture: CellPicture) -> CellPicture.Pixel {
                picture[picture.thumbnail.minX - 1, picture.thumbnail.midY]
            }
            let (plain, selected, active) = (try picture(.none), try picture(.selected), try picture(.active))
            let isDark = appearance == .darkAqua
            // One has to see at a glance which photos a label or a rating goes to. The active one also has the
            // outline, so its own step may be small.
            for (one, next, least) in [(plain, selected, 1.6), (selected, active, 1.1)] {
                #expect(one.cell.contrast(to: next.cell) >= least, "\(item), \(appearance.rawValue)")
                #expect((next.cell.luminance > one.cell.luminance) == isDark, "lighter only in dark mode")
            }
            #expect(outline(plain) == plain.cell && outline(selected) == selected.cell)
            #expect(outline(active) != active.cell)
            // The only selected photo looks as the active one of several does.
            let single = try picture(.single)
            #expect(single.cell == active.cell && outline(single) == outline(active))
            // A recycled cell shows the next photo without any of it.
            let next = try picture(.none)
            #expect(next.cell == plain.cell && outline(next) == plain.cell)
            #expect(next.showsSameThumbnail(as: plain))
        }
    }
}

/// What stands in for a photo has to be seen on each cell.
@MainActor
@Test(arguments: CellPlace.allCases, [NSAppearance.Name.aqua, .darkAqua])
func symbolsAreReadableInSelectedCells(place: CellPlace, appearance: NSAppearance.Name) throws {
    let shown = CellOnScreen(place, appearance: appearance)
    defer { shown.close() }
    for selection in [ThumbnailCollectionItem.SelectionState.selected, .active] {
        shown.cell.selectionState = selection
        for (item, state) in [(try cellItem(isMissing: true), nil), (try cellItem(), .unavailable)] as [(MediaItem, ThumbnailState?)] {
            shown.show(item, state)
            let picture = try shown.picture()
            let strongest = picture.colors(in: picture.thumbnail).map { $0.contrast(to: picture.cell) }.max() ?? 1
            #expect(strongest >= 3, "\(selection): \(strongest)")
        }
    }
}

/// The plain area of a photo that is loading must neither melt into a selected cell nor look like one.
@MainActor
@Test(arguments: CellPlace.allCases, [NSAppearance.Name.aqua, .darkAqua])
func theLoadingAreaDiffersFromSelectedCells(place: CellPlace, appearance: NSAppearance.Name) throws {
    let shown = CellOnScreen(place, appearance: appearance)
    defer { shown.close() }
    shown.show(try cellItem(), .loading)
    func colors(_ state: ThumbnailCollectionItem.SelectionState) throws -> (area: CellPicture.Pixel, cell: CellPicture.Pixel) {
        shown.cell.selectionState = state
        let picture = try shown.picture()
        return (picture[picture.thumbnail.midX, picture.thumbnail.midY], picture.cell)
    }
    let plain = try colors(.none)
    for state in [ThumbnailCollectionItem.SelectionState.selected, .active] {
        let (area, cell) = try colors(state)
        #expect(area.contrast(to: cell) >= 1.15, "\(state): \(area), \(cell)")
        #expect(plain.area.contrast(to: cell) >= 1.15, "\(state): \(plain.area), \(cell)")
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
    shown.cell.selectionState = .active
    let selected = try shown.picture()
    #expect(selected.bounds(in: selected.captions, of: isColored) == nil)
    #expect(selected.bounds(in: CGRect(origin: .zero, size: place.cellSize), of: isColored)
        == selected.thumbnail.insetBy(dx: -4, dy: -4))
}

/// Blue where the keys go, and gray elsewhere.
@MainActor
@Test(arguments: CellPlace.allCases, [NSAppearance.Name.aqua, .darkAqua])
func theSpaceAroundTheActivePhotoIsFilled(place: CellPlace, appearance: NSAppearance.Name) throws {
    let shown = CellOnScreen(place, appearance: appearance)
    defer { shown.close() }
    // What is free beside a photo that isn't square stays a part of the cell.
    for (shape, color) in [(PhotoShape.square, NSColor.white), (.square, .black), (.square, .systemBlue), (.landscape, .gray)] {
        shown.show(try cellItem(), try loadedThumbnail(shape, color: color))
        shown.cell.selectionState = .none
        let plain = try shown.picture()
        shown.cell.selectionState = .active
        for isEmphasized in [true, false] {
            shown.cell.isEmphasized = isEmphasized
            let selected = try shown.picture()
            let photo = selected.thumbnail
            if shape == .square {
                #expect(selected.showsSameThumbnail(as: plain), "nothing lies over the photo")
            } else {
                #expect(selected[photo.midX, photo.midY] == plain[photo.midX, photo.midY], "nor over this one")
                #expect(selected[photo.midX, photo.minY + 1] == selected.cell)
            }
            #expect(selected.colors(in: selected.captions) == [selected.cell])
            let sides = [
                CGRect(x: photo.minX - 4, y: photo.minY - 4, width: photo.width + 8, height: 4),
                CGRect(x: photo.minX - 4, y: photo.maxY, width: photo.width + 8, height: 4),
                CGRect(x: photo.minX - 4, y: photo.minY - 4, width: 4, height: photo.height + 8),
                CGRect(x: photo.maxX, y: photo.minY - 4, width: 4, height: photo.height + 8),
            ]
            let outline = selected[photo.minX - 1, photo.midY]
            #expect(sides.allSatisfy { selected.colors(in: $0) == [outline] }, "one color all around")
            #expect(isColored(outline) == isEmphasized)
            // WCAG asks for 3:1, here to the cell that the line is on.
            #expect(outline.contrast(to: selected.cell) >= 3, "\(outline)")
        }
        // A recycled cell shows the next photo without it.
        shown.cell.selectionState = .none
        let (x, y) = (plain.thumbnail.minX - 1, plain.thumbnail.midY)
        #expect(try shown.picture()[x, y] == plain.cell)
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
            picture[$0, area.minY - 2].contrast(to: picture.cell) >= 3
        }
    }
    #expect(!line(plain).contains(true))
    shown.cell.isOutlinedForMenu = true
    let picture = try shown.picture()
    // WCAG asks for 3:1. The dashes tell it from the outline of the active photo, also a gray one.
    let marks = line(picture)
    let dashes = zip(marks, marks.dropFirst()).count { !$0 && $1 }
    #expect(dashes >= 5 && marks.contains(true) && marks.contains(false), "\(dashes) dashes")
    #expect(picture.showsSameThumbnail(as: plain), "nothing covers the photo")
    #expect(picture.bounds(in: CGRect(origin: .zero, size: place.cellSize), of: isColored) == nil)
    let name = CGRect(x: 0, y: 0, width: place.cellSize.width, height: picture.thumbnail.minY - 4)
    for texts in [picture.captions, name] {
        #expect(picture.colors(in: texts) == plain.colors(in: texts), "nor its texts")
    }
    shown.cell.selectionState = .active
    shown.cell.isOutlinedForMenu = false
    #expect(!line(try shown.picture()).contains(false), "the outline of the active photo has no gaps")
}
