// Scenarios: features/thumbnails/badges.feature, features/thumbnails/missing-photos.feature
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Black and white squares of a few pixels, as in a photo of leaves against the sky.
func busyThumbnail(width: Int = 512, height: Int = 512) throws -> ThumbnailState {
    let size = try #require(PixelSize(width: width, height: height))
    var pixels = Data(capacity: width * height * LargePhoto.bytesPerPixel)
    for y in 0..<height {
        for x in 0..<width {
            let value: UInt8 = (x / 7 + y / 5) % 2 == 0 ? 255 : 0
            pixels.append(contentsOf: [value, value, value, 255])
        }
    }
    let photo = try #require(LargePhoto(size: size, fullSize: size, pixels: pixels))
    return .loaded(try #require(DecodedThumbnail(photo)))
}

/// What a photo can look like below the badge.
enum PhotoBelowBadge: CaseIterable {
    case white, black, busy

    func thumbnail() throws -> ThumbnailState {
        switch self {
        case .white: try loadedThumbnail(.square, color: .white)
        case .black: try loadedThumbnail(.square, color: .black)
        case .busy: try busyThumbnail()
        }
    }
}

@MainActor
private extension CellOnScreen {
    /// Where the badge is in the cell, in points from its top left corner. Nil without one.
    func badgeFrame() throws -> CGRect? {
        _ = try picture()
        guard let badge = cell.keywordBadge else { return nil }
        let frame = badge.convert(badge.bounds, to: cell.view)
        return cell.view.isFlipped ? frame : CGRect(
            x: frame.minX, y: cell.view.bounds.height - frame.maxY, width: frame.width, height: frame.height)
    }
}

// MARK: - In a cell

@MainActor
@Test(arguments: CellPlace.allCases, PhotoShape.allCases)
func aPhotoWithKeywordsHasABadgeOverItsLowerRightCorner(place: CellPlace, shape: PhotoShape) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    shown.show(try cellItem(), try loadedThumbnail(shape))
    #expect(try shown.badgeFrame() == nil)

    let square = CGRect(x: 4, y: 4, width: place.side, height: place.side)
    let (width, height) = (Double(shape.pixels.width), Double(shape.pixels.height))
    let scale = place.side / max(width, height)
    let photo = square.insetBy(dx: (place.side - width * scale) / 2, dy: (place.side - height * scale) / 2)
    shown.show(try cellItem(hasKeywords: true), try loadedThumbnail(shape))
    let badge = try #require(try shown.badgeFrame())
    #expect(photo.contains(badge), "\(badge) in \(photo)")
    #expect(abs(photo.maxX - badge.maxX - 4) <= 1 && abs(photo.maxY - badge.maxY - 4) <= 1, "\(badge) in \(photo)")
    #expect(badge.size == CGSize(width: 16, height: 16))

    // The same cell for the next photos.
    shown.show(try cellItem(), try loadedThumbnail(shape))
    #expect(try shown.badgeFrame() == nil)
    shown.show(try cellItem(hasKeywords: true), try loadedThumbnail(shape))
    #expect(try shown.badgeFrame() == badge)
    shown.cell.configurePlaceholder(itemID: 2, layout: place.layout)
    #expect(try shown.badgeFrame() == nil)
    shown.show(try cellItem(hasKeywords: true), try loadedThumbnail(shape))
    shown.cell.configureUnavailable(itemID: 3, layout: place.layout)
    #expect(try shown.badgeFrame() == nil)
}

/// The symbol of the badge against the edges around it, which the symbol leaves free.
func badgeContrast(in badge: CGRect, of picture: CellPicture) throws -> (symbol: Double, contrast: Double) {
    let symbol = try #require(picture.colors(in: badge).max { $0.luminance < $1.luminance })
    let edges = picture.colors(in: CGRect(x: badge.minX, y: badge.minY, width: badge.width, height: 1.5))
        .union(picture.colors(in: CGRect(x: badge.minX, y: badge.maxY - 1.5, width: badge.width, height: 1.5)))
    return (symbol.luminance, edges.map(symbol.contrast).min() ?? 1)
}

@MainActor
@Test(arguments: CellPlace.allCases, [512, 150, 60, 8])
func theBadgeOfAPanoramaStaysWithItsThumbnail(place: CellPlace, shortSide: Int) throws {
    for (width, height) in [(512, shortSide), (shortSide, 512)] {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let shown = CellOnScreen(place, appearance: appearance)
            defer { shown.close() }
            shown.show(try cellItem(hasKeywords: true), try busyThumbnail(width: width, height: height))
            let badge = try #require(try shown.badgeFrame())
            #expect(CGRect(x: 4, y: 4, width: place.side, height: place.side).contains(badge), "\(badge)")
            // From the photo's edges to those of the badge.
            func expectPlace(_ start: CGFloat, _ end: CGFloat, length: Int, _ axis: String) {
                let drawn = place.side * Double(length) / 512
                let first = 4 + (place.side - drawn) / 2
                let (before, after) = (start - first, first + drawn - end)
                if drawn < 24 {
                    #expect(abs(before - after) <= 1, "\(axis): in the middle, \(before) and \(after)")
                } else {
                    #expect(abs(after - 4) <= 0.5, "\(axis): in the corner, \(after)")
                }
            }
            expectPlace(badge.minX, badge.maxX, length: width, "x")
            expectPlace(badge.minY, badge.maxY, length: height, "y")
            let (symbol, contrast) = try badgeContrast(in: badge, of: shown.picture())
            #expect(symbol > 0.99 && contrast >= 3, "\(contrast)")
        }
    }
}

@MainActor
@Test(arguments: CellPlace.allCases)
func filesWithoutAThumbnailHaveTheBadgeToo(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    let corner = CGRect(x: 4 + place.side - 20, y: 4 + place.side - 20, width: 16, height: 16)
    for (kind, isMissing, state) in [
        (MediaKind.photo, false, ThumbnailState.loading), (.video, false, .unavailable), (.photo, true, nil), (.unsupported, false, nil),
    ] as [(MediaKind, Bool, ThumbnailState?)] {
        shown.show(try cellItem(kind: kind, isMissing: isMissing, hasKeywords: true), state)
        #expect(try shown.badgeFrame() == corner, "\(kind), missing: \(isMissing)")
        shown.show(try cellItem(kind: kind, isMissing: isMissing), state)
        #expect(try shown.badgeFrame() == nil, "\(kind), missing: \(isMissing)")
    }
}

@MainActor
@Test(arguments: PhotoBelowBadge.allCases, [false, true])
func theBadgeCanBeSeenOverAnyPhoto(photo: PhotoBelowBadge, increasesContrast: Bool) throws {
    let before = CountStyle.increasesContrast
    defer { CountStyle.increasesContrast = before }
    CountStyle.increasesContrast = { increasesContrast }
    for (place, appearance) in CellPlace.allCases.flatMap({ [($0, NSAppearance.Name.aqua), ($0, .darkAqua)] }) {
        let shown = CellOnScreen(place, appearance: appearance)
        defer { shown.close() }
        for rating in [Rating.unrated, .rejected] {
            shown.show(try cellItem(kind: .video, rating: rating, hasKeywords: true), try photo.thumbnail())
            let badges = [try shown.badgeFrame(), try shown.frame { $0.videoBadge }]
            let picture = try shown.picture()
            for badge in badges {
                let (symbol, contrast) = try badgeContrast(in: try #require(badge), of: picture)
                #expect(symbol > 0.99, "white, whatever the photo is")
                #expect(contrast >= 3, "\(place), \(rating): \(contrast)")
                if increasesContrast {
                    let black = CellPicture.Pixel(red: 0, green: 0, blue: 0), white = CellPicture.Pixel(red: 255, green: 255, blue: 255)
                    #expect(contrast == white.contrast(to: black), "nothing shines through")
                }
            }
        }
    }
}

@MainActor
@Test(arguments: CellPlace.allCases)
func aBadgeChangesNoSize(place: CellPlace) throws {
    let shown = CellOnScreen(place)
    defer { shown.close() }
    func frames() throws -> [NSRect] {
        _ = try shown.picture()
        return [shown.cell.view.frame] + shown.cell.view.subviews.map(\.frame)
    }
    shown.show(try cellItem(label: .red), try loadedThumbnail(.landscape))
    let expected = try frames()
    shown.show(try cellItem(label: .red, hasKeywords: true), try loadedThumbnail(.landscape))
    try #require(shown.cell.keywordBadge != nil)
    #expect(try frames() == expected)
}

@MainActor
@Test func voiceOverSaysThatAPhotoHasKeywords() throws {
    let shown = CellOnScreen(.smallestInGrid)
    defer { shown.close() }
    for (item, text) in [
        (try cellItem(hasKeywords: true), "beach.jpg, Photo, has keywords"),
        (try cellItem(label: .red, rating: .stars(.two), hasKeywords: true), "beach.jpg, Photo, 2 stars, Red label, has keywords"),
        (try cellItem(isMissing: true, hasKeywords: true), "beach.jpg, Missing, has keywords"),
        (try cellItem(kind: .unsupported, hasKeywords: true), "beach.jpg, Unsupported, has keywords"),
        (try cellItem(), "beach.jpg, Photo"),
    ] {
        shown.show(item, try loadedThumbnail(.square))
        #expect(ExposedElement(shown.cell.view).all.map(\.text) == [text], "and nothing else")
    }
}

// MARK: - In the window

@MainActor
private extension HostedApp {
    func cells(in place: PhotoPlace) throws -> [ThumbnailCollectionItem] {
        let view = place == .grid ? try grid() : try #require(filmstrip)
        view.layoutSubtreeIfNeeded()
        return view.indexPathsForVisibleItems().compactMap { view.item(at: $0) as? ThumbnailCollectionItem }
    }

    /// The names of the photos with a badge.
    func badged(in place: PhotoPlace) throws -> Set<String> {
        let items = try #require(model.folderContents).items
        return Set(try cells(in: place).filter { $0.keywordBadge != nil }.compactMap { cell in
            items.first { $0.id == cell.representedItemID }?.displayName
        })
    }

    func badge(of name: String, in place: PhotoPlace) throws -> KeywordBadge {
        let id = try model.itemID(name)
        return try #require(try cells(in: place).first { $0.representedItemID == id }?.keywordBadge, "\(name)")
    }

    func middleOfBadge(of name: String, in place: PhotoPlace) throws -> NSPoint {
        let badge = try badge(of: name, in: place)
        return badge.convert(NSPoint(x: badge.bounds.midX, y: badge.bounds.midY), to: nil)
    }

    func mouseEvent(
        _ type: NSEvent.EventType, _ point: NSPoint, _ modifiers: NSEvent.ModifierFlags = [], count: Int = 1
    ) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: count, pressure: 1))
    }

    /// Presses the mouse button and releases it, at the same place or elsewhere.
    func click(at point: NSPoint, releasingAt end: NSPoint? = nil, _ modifiers: NSEvent.ModifierFlags = [], count: Int = 1) throws {
        // The view under the mouse gets both, also if the button is released elsewhere.
        let hit = try #require(window.contentView?.superview?.hitTest(point))
        let down = try mouseEvent(.leftMouseDown, point, modifiers, count: count)
        // The app doesn't hand it to a window that is never shown, but to everyone who watches.
        NSApplication.shared.sendEvent(down)
        hit.mouseDown(with: down)
        hit.mouseUp(with: try mouseEvent(.leftMouseUp, end ?? point, modifiers, count: count))
    }

    /// Clicks on the badge of sunset.jpg, does something else, and lets the time for a second click
    /// run out.
    func clickOnBadge(in place: PhotoPlace = .grid, then doNext: () async throws -> Void) async throws {
        let photos = try photos(in: place)
        var isOver = false
        photos.badgeClick.secondClickTime = { await waitUntil { isOver } }
        try click(at: try middleOfBadge(of: "sunset.jpg", in: place))
        try #require(model.selectedItem?.displayName == "sunset.jpg")
        let waiting = try #require(photos.badgeClick.waiting)
        try await doNext()
        isOver = true
        await waiting.value
    }

    func photos(in place: PhotoPlace) throws -> ThumbnailCollectionView {
        try #require((place == .grid ? try grid() : filmstrip) as? ThumbnailCollectionView)
    }
}

@MainActor
private func openApp() async throws -> HostedApp {
    try PretendApplication.install()
    let (model, _) = try makeKeywordModel()
    model.showsRightPanel = false
    let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
    app.window.isInFront = true
    return app
}

private let places = [PhotoPlace.grid, .filmstrip]

extension WindowTests {
    @Test func badgesComeAndGoWithTheKeywords() async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        func expect(_ names: Set<String>, _ comment: Comment) async throws {
            await app.settle()
            for place in places { #expect(try app.badged(in: place) == names, comment) }
        }
        let before: Set = ["beach.jpg", "forest.jpg", "sunset.jpg"]
        try await expect(before, "as the catalog has them")
        try model.select(["beach.jpg", "harbor.jpg", "clip.mkv"])
        await model.addKeywords("Boats")
        try await expect(before.union(["harbor.jpg", "clip.mkv"]), "added")
        await model.takeBack(.undo).value
        try await expect(before, "undone")
        await model.takeBack(.redo).value
        try await expect(before.union(["harbor.jpg", "clip.mkv"]), "redone")

        // Family is the only keyword of two, and one of two of the first.
        let family = try model.keywordID("Family")
        let size = try #require(model.environment).photoKeywords.deletionSize(of: family)
        model.deleteKeyword(KeywordDeletion(keywordID: family, path: "Family", size: size))
        await model.newestChange?.value
        try await expect(["beach.jpg", "harbor.jpg", "clip.mkv"], "deleted")
        await model.takeBack(.undo).value
        try await expect(before.union(["harbor.jpg", "clip.mkv"]), "back")
    }

    @Test(arguments: places)
    func aClickOnTheBadgeShowsTheKeywords(place: PhotoPlace) async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        model.expandsKeywording = false
        try await app.select("harbor.jpg")
        let photos = try app.photos(in: place)
        photos.badgeClick.secondClickTime = {}
        try app.click(at: try app.middleOfBadge(of: "sunset.jpg", in: place))
        #expect(model.selectedItem?.displayName == "sunset.jpg" && model.selection.count == 1, "at once")
        await photos.badgeClick.waiting?.value
        #expect(model.showsKeywording)
        #expect(app.window.firstResponder === photos)
        await app.settle()
        #expect(app.window.firstResponder === photos)
    }

    /// Only the badge for keywords leads somewhere else.
    @Test(arguments: places, [1, 2])
    func aClickOnTheTriangleIsAClickOnThePhoto(place: PhotoPlace, clicks: Int) async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        let missing = try model.itemID("missing.jpg")
        model.thumbnailStates[missing] = PreviewFixtures.loadedThumbnail(seed: missing)
        try await app.select("harbor.jpg")
        await app.settle()
        let photos = try app.photos(in: place)
        let badge = try #require(try app.cells(in: place).first { $0.representedItemID == missing }?.missingBadge)
        let point = badge.convert(NSPoint(x: badge.bounds.midX, y: badge.bounds.midY), to: nil)
        for count in 1...clicks {
            try app.click(at: point, count: count)
        }
        #expect(model.selectedItem?.id == missing && model.selection.count == 1)
        #expect(photos.badgeClick.waiting == nil, "it isn't about to show the keywords")
        #expect((model.loupe != nil) == (clicks == 2))
        #expect(!model.showsRightPanel)
    }

    /// Beside the badge for keywords, which does something else.
    @Test(arguments: places, [1, 2])
    func aClickOnTheCameraIsAClickOnTheVideo(place: PhotoPlace, clicks: Int) async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        let video = try model.itemID("clip.mkv")
        try await app.select("clip.mkv")
        await model.addKeywords("Boats")
        try await app.select("harbor.jpg")
        await app.settle()
        let photos = try app.photos(in: place)
        let cell = try #require(try app.cells(in: place).first { $0.representedItemID == video })
        try #require(cell.keywordBadge != nil)
        let badge = try #require(cell.videoBadge)
        let point = badge.convert(NSPoint(x: badge.bounds.midX, y: badge.bounds.midY), to: nil)
        for count in 1...clicks {
            try app.click(at: point, count: count)
        }
        #expect(model.selectedItem?.id == video && model.selection.count == 1)
        #expect(photos.badgeClick.waiting == nil, "it isn't about to show the keywords")
        #expect((model.loupe != nil) == (clicks == 2))
        #expect(!model.showsRightPanel)
    }

    @Test func aClickOnTheBadgeOfASelectedPhotoKeepsTheOthers() async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        try model.select(["beach.jpg", "harbor.jpg", "sunset.jpg"])
        await app.settle()
        let photos = try app.photos(in: .grid)
        photos.badgeClick.secondClickTime = {}
        try app.click(at: try app.middleOfBadge(of: "beach.jpg", in: .grid))
        await photos.badgeClick.waiting?.value
        #expect(model.showsKeywording)
        #expect(model.selection.count == 3 && model.selectedItem?.displayName == "beach.jpg")
    }

    /// The panel would move the photos, and the second click would be on another one.
    @Test(arguments: places)
    func aDoubleClickOnTheBadgeOpensLoupeView(place: PhotoPlace) async throws {
        let app = try await openApp()
        defer { app.close() }
        let point = try app.middleOfBadge(of: "sunset.jpg", in: place)
        try await app.clickOnBadge(in: place) { try app.click(at: point, count: 2) }
        #expect(app.model.loupe != nil && app.model.selectedItem?.displayName == "sunset.jpg")
        #expect(!app.model.showsRightPanel)
    }

    /// What the user can do between a click on a badge and the panel.
    enum NextInput: CaseIterable {
        case nothing, key, rightClick, otherButton, clickElsewhere, menu
        case voiceOver, anotherFolder, loupeView, closedWindow, waitingClick
    }

    @Test(arguments: NextInput.allCases)
    func whateverFollowsAClickOnTheBadgeCountsInstead(next: NextInput) async throws {
        let app = try await openApp()
        defer { app.close() }
        defer { PretendApplication.waitingEvents = [] }
        let model = app.model
        // Loupe view takes the grid out of the window, but not the filmstrip.
        try await app.clickOnBadge(in: next == .loupeView ? .filmstrip : .grid) {
            // Nothing is there, so nothing else can keep the panel hidden.
            let elsewhere = NSPoint(x: 2, y: 2)
            switch next {
            case .nothing: break
            case .key: NSApplication.shared.sendEvent(try app.keyEvent(.pageDown))
            case .rightClick: NSApplication.shared.sendEvent(try app.mouseEvent(.rightMouseDown, elsewhere))
            case .otherButton: NSApplication.shared.sendEvent(try app.mouseEvent(.otherMouseDown, elsewhere))
            case .clickElsewhere: NSApplication.shared.sendEvent(try app.mouseEvent(.leftMouseDown, elsewhere))
            case .menu: NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: NSMenu())
            case .voiceOver: model.selectItem(try model.itemID("beach.jpg"))
            case .anotherFolder: model.beginOpening()
            case .loupeView: model.openLoupe()
            case .closedWindow: app.window.close()
            case .waitingClick:
                PretendApplication.waitingEvents = [try app.mouseEvent(.leftMouseDown, elsewhere, count: 2)]
            }
        }
        #expect(model.showsRightPanel == (next == .nothing))
    }

    @Test func otherClicksOnTheBadgeAreClicksOnThePhoto() async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        let photos = try app.photos(in: .grid)
        photos.badgeClick.secondClickTime = {}
        let point = try app.middleOfBadge(of: "sunset.jpg", in: .grid)
        let order = try #require(model.folderContents).items.map(\.displayName)
        try await app.select("beach.jpg")
        try app.click(at: point, .command)
        #expect(model.selection.count == 2)
        try await app.select("beach.jpg")
        try app.click(at: point, .shift)
        #expect(model.selection.count == (try #require(order.firstIndex(of: "sunset.jpg"))) + 1)
        // Away from the badge, on the same photo.
        try await app.select("beach.jpg")
        try app.click(at: point, releasingAt: NSPoint(x: point.x - 30, y: point.y + 30))
        #expect(model.selectedItem?.displayName == "sunset.jpg")
        // From elsewhere on the photo to the badge.
        try app.click(at: NSPoint(x: point.x - 30, y: point.y + 30), releasingAt: point)
        #expect(photos.badgeClick.waiting == nil)
        try await app.select("beach.jpg")
        let menu = try #require(try app.menu(onRightClickAt: point))
        #expect(menuTitles(menu).contains("Select and Add Keywords…"))
        #expect(model.selectedItem?.displayName == "beach.jpg")
        await app.settle()
        #expect(!model.showsRightPanel)
    }

    @Test func theTooltipNamesTheKeywords() async throws {
        let app = try await openApp()
        defer { app.close() }
        for (name, text) in [
            ("beach.jpg", "Keywords: Family, Italy > Rome"), ("sunset.jpg", "Keywords: Family"),
        ] {
            let badge = try app.badge(of: name, in: .grid)
            #expect(badge.tooltip == "Has keywords", "nobody has read them before the mouse is there")
            badge.mouseEntered(with: try app.mouseMoved(.mouseEntered))
            await badge.reading?.value
            #expect(badge.tooltip == text)
            badge.mouseExited(with: try app.mouseMoved(.mouseExited))
            #expect(badge.tooltip == "Has keywords")
        }
    }

    @Test func theTooltipKeepsUpWithTheKeywords() async throws {
        let (model, probe) = try makeKeywordModel()
        model.showsRightPanel = false
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        try await app.select("sunset.jpg")
        let badge = try app.badge(of: "sunset.jpg", in: .grid)
        badge.mouseEntered(with: try app.mouseMoved(.mouseEntered))
        await badge.reading?.value
        try #require(badge.tooltip == "Keywords: Family")

        // Nothing about its keywords.
        let reads = probe.readCount
        model.thumbnailStates[try model.itemID("sunset.jpg")] = PreviewFixtures.loadedThumbnail(seed: 99)
        await app.settle()
        #expect(badge.tooltip == "Keywords: Family", "after another thumbnail")
        await model.setSelectedItemLabel(.green)
        await app.settle()
        #expect(badge.tooltip == "Keywords: Family", "after another label")
        #expect(probe.readCount == reads)

        await model.addKeywords("Boats")
        await app.settle()
        await badge.reading?.value
        #expect(badge.tooltip == "Keywords: Boats, Family", "the mouse is still there")
        probe.setFails(true)
        await model.takeBack(.undo).value
        await app.settle()
        await badge.reading?.value
        #expect(badge.tooltip == "Has keywords", "no old names, even if the new ones can't be read")
        probe.setFails(false)
        await model.takeBack(.redo).value
        await app.settle()
        await badge.reading?.value
        #expect(badge.tooltip == "Keywords: Boats, Family", "after a second change")

        model.startRenamingKeyword(try model.keywordID("Boats"))
        model.keywordList.newName = "Ships"
        model.renameKeyword()
        await model.newestChange?.value
        await app.settle()
        await badge.reading?.value
        #expect(badge.tooltip == "Keywords: Family, Ships", "after another name")

        // The cell gets another photo below the mouse.
        let cell = try #require(try app.cells(in: .grid).first { $0.keywordBadge === badge })
        let beach = try #require(model.folderContents?.items.first { $0.displayName == "beach.jpg" })
        cell.configure(item: beach, state: nil)
        #expect(badge.tooltip == "Has keywords")
        await badge.reading?.value
        #expect(badge.tooltip == "Keywords: Family, Italy > Rome")

        // A hidden badge isn't told that the mouse leaves it.
        let plain = try #require(model.folderContents?.items.first { !$0.hasKeywords && $0.kind == .photo })
        cell.configure(item: plain, state: nil)
        let readsBefore = probe.readCount
        cell.configure(item: beach, state: nil)
        await badge.reading?.value
        #expect(probe.readCount == readsBefore)
        #expect(badge.tooltip == "Has keywords", "the mouse isn't known to be there")
    }
}

@MainActor
private extension KeywordBadge {
    var tooltip: String { view(self, stringForToolTip: 0, point: .zero, userData: nil) }
}

@MainActor
private extension HostedApp {
    func mouseMoved(_ type: NSEvent.EventType) throws -> NSEvent {
        try #require(NSEvent.enterExitEvent(
            with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
    }
}

// MARK: - Many photos, and reads that began before

@MainActor
@Test func photosThatINeverSawHaveTheBadgeOnceISeeThem() async throws {
    let folder = try await LargeFolder(names: (0..<300).map { String(format: "%03d.jpg", $0) })
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    let shown = folder.items.count
    try #require(shown < ids.count)
    model.selectAllItems(activating: nil)
    await model.addKeywords("Boats")
    model.confirmKeywords(try #require(model.keywordsToConfirm))
    await model.newestChange?.value
    #expect(folder.items.count == shown && folder.items.allSatisfy(\.hasKeywords))
    model.loadItemsIfNeeded(ids: [ids[299]])
    await waitUntil { folder.item(ids[299]) != nil }
    #expect(folder.item(ids[299])?.hasKeywords == true)
    await model.takeBack(.undo).value
    #expect(folder.items.allSatisfy { !$0.hasKeywords })
}

@MainActor
@Test(arguments: [false, true], [false, true])
func whatWasReadBeforeDoesNotTakeTheBadgeAway(isUndo: Bool, isLoaded: Bool) async throws {
    let folder = try await LargeFolder(names: (0..<12).map { String(format: "%02d.jpg", $0) })
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectItem(ids[0])
    if isUndo { await model.addKeywords("Boats") }
    try await folder.refresh {
        // As in a large folder, where the window lets go of the details of photos far away.
        if !isLoaded { model.folderContents?.loadedItems.remove(ids[0]) }
        if isUndo {
            await model.takeBack(.undo).value
        } else {
            await model.addKeywords("Boats")
        }
    }
    await folder.see(ids[0])
    #expect(folder.item(ids[0])?.hasKeywords == !isUndo)
}

@MainActor
private extension LargeFolder {
    /// Waits until the photo has what the catalog says, as in a cell.
    func see(_ id: Int64) async {
        model.loadItemsIfNeeded(ids: [id])
        await waitUntil { model.folderContents?.loadedItems.needsReading(id) == false }
    }

    /// Reads the open folder again, and does this once its photos are read but not shown yet.
    func refresh(meanwhile doNext: () async throws -> Void) async throws {
        // Saving the selection reads the paths of its photos with the same probe.
        await waitUntil { model.browserStatePendingKeyFetches.isEmpty }
        let gate = ReadGate()
        defer { gate.release() }
        pageProbe.afterNextItemsRead { gate.pass() }
        let refresh = Task { await model.refreshLibrary() }
        await waitUntil { gate.didEnter }
        try await doNext()
        gate.release()
        await refresh.value
    }
}

@MainActor
@Test(arguments: [KeywordChange.Kind.added, .removed], [false, true])
func aLaterChangeCountsMoreThanOneWhileAFolderOpens(first: KeywordChange.Kind, isStillOpening: Bool) async throws {
    let folder = try await LargeFolder(names: ["a.jpg", "b.jpg", "c.jpg"])
    defer { folder.remove() }
    let model = folder.model
    let id = try #require(model.folderContents?.snapshot.itemIDs.first)
    model.selectItem(id)
    if first == .removed { await model.addKeywords("Boats") }
    try await folder.refresh {
        if first == .added {
            await model.addKeywords("Boats")
        } else {
            await model.takeBack(.undo).value
        }
        if isStillOpening { await model.takeBack(first == .added ? .undo : .redo).value }
    }
    if !isStillOpening {
        #expect(folder.item(id)?.hasKeywords == (first == .added))
        await model.selectFolder(folder.travel.id)
        await model.takeBack(first == .added ? .undo : .redo).value
        try #require(folder.item(id) == nil)
        await model.selectFolder(folder.photos.id)
    }
    await folder.see(id)
    #expect(folder.item(id)?.hasKeywords == (first == .removed))
}

@MainActor
@Test(arguments: [false, true])
func deletingAKeywordOfManyPhotosReadsOnlyThoseInTheWindow(isUndo: Bool) async throws {
    let folder = try await LargeFolder(names: (0..<300).map { String(format: "%03d.jpg", $0) })
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectAllItems(activating: nil)
    await model.addKeywords("Boats")
    model.confirmKeywords(try #require(model.keywordsToConfirm))
    await model.newestChange?.value
    model.selectItem(nil)
    func deleteKeyword() async throws {
        let boats = try model.keywordID("Boats")
        let size = try #require(model.environment).photoKeywords.deletionSize(of: boats)
        try #require(size.photoCount == 300)
        model.deleteKeyword(KeywordDeletion(keywordID: boats, path: "Boats", size: size))
        await model.newestChange?.value
    }
    if isUndo { try await deleteKeyword() }
    try await folder.refresh {
        // The first one is in what the folder is reading, but the window has let go of it.
        model.folderContents?.loadedItems.remove(ids[0])
        let shown = Set(folder.items.map(\.id))
        folder.probe.resetItemReads()
        if isUndo {
            await model.takeBack(.undo).value
        } else {
            try await deleteKeyword()
        }
        #expect(folder.probe.readItemIDs.isSubset(of: shown), "\(folder.probe.readItemIDs.count) were read")
    }
    for id in [ids[0], ids[1], ids[299]] {
        await folder.see(id)
        #expect(folder.item(id)?.hasKeywords == isUndo, "\(id)")
    }
}
#endif
