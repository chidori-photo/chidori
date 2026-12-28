// Scenarios: features/browsing/subfolders.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let name = "Show Photos in Subfolders"

@MainActor
private extension HostedApp {
    private func switchElement() throws -> NSObject {
        try #require(try element("AXCheckBox", name), "the toolbar has the switch")
    }

    /// Where the switch is in the window.
    func switchFrame() throws -> NSRect {
        window.convertFromScreen(try #require(try switchElement().value(forKey: "accessibilityFrame") as? NSRect))
    }

    /// What VoiceOver reads as its state.
    func isSwitchOn() throws -> Bool {
        let value = try #require(try switchElement().value(forKey: "accessibilityValue"))
        return "\(value)" == "1"
    }

    func pressSwitch() throws {
        _ = try switchElement().perform(Selector(("accessibilityPerformPress")))
    }

    /// The topmost photo and how far below the start of the grid, or below the filter row, it is.
    func topPhoto() throws -> (id: Int64, distance: CGFloat) {
        let photos = try photosInView()
        return (try #require(model.openContents).snapshot[photos.range.lowerBound], photos.distance)
    }

    func distance(of itemID: Int64, in view: NSCollectionView? = nil) throws -> CGPoint {
        let index = try #require(model.openContents?.snapshot.itemIDs.firstIndex(of: itemID))
        let cell = try cellFrame(ofItem: index, in: view)
        return CGPoint(x: cell.minX, y: try uncoveredGridFrame().maxY - cell.maxY)
    }
}

extension WindowTests {
    @Test func theSwitchInTheToolbarShowsThePhotosOfSubfolders() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let app = await HostedApp(browser.model)
        defer { app.close() }
        #expect(try !app.isSwitchOn())
        try app.pressSwitch()
        await waitUntil { browser.shown.count == 17 }
        await app.settle()
        #expect(try app.isSwitchOn())
        #expect(app.window.subtitle.contains("With subfolders"))
        try app.pressSwitch()
        await waitUntil { browser.shown.count == 12 }
        await app.settle()
        #expect(try !app.isSwitchOn())
    }

    @Test func theViewMenuChecksTheSwitchAndChangesIt() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let menu = NSHostingMenu(rootView: GridMenuItems(model: browser.model))
        menu.update()
        func item() throws -> NSMenuItem {
            try #require(menu.items.first { $0.title == name })
        }
        #expect(try item().state == .off)
        #expect(try item().keyEquivalent.isEmpty)
        #expect(try NSApplication.shared.sendAction(
            #require(item().action), to: item().target, from: item()))
        await waitUntil { browser.model.showsSubfolders }
        // SwiftUI hears of the change a moment later than this test, now and then only after an update.
        await waitUntil {
            menu.update()
            return (try? item().state) == .on
        }
    }

    /// Before the sort menu, whose width changes.
    @Test func theSwitchNeverMoves() async throws {
        let model = PreviewFixtures.makeShuffledModel()
        let app = await HostedApp(model)
        defer { app.close() }
        for width in [HostedApp.narrowestPhotos, 520, 900] {
            model.closeLoupe()
            model.folderSortOrder = .filename
            await app.settle()
            try await app.resizePhotos(to: width)
            let place = try app.switchFrame()
            #expect(place.maxX <= app.window.convertFromScreen(try #require(try app.menus()["Filename"])).minX)
            for order in FolderSortOrder.allCases {
                model.folderSortOrder = order
                model.showsSubfolders.toggle()
                model.selectAllItems(activating: nil)
                await app.settle()
                #expect(try app.switchFrame() == place, "\(order), \(width) points")
            }
            model.openLoupe()
            await app.settle()
            #expect(try app.switchFrame() == place, "in Loupe view, \(width) points")
        }
    }

    /// A filled symbol and a frame say that it is on, also over white and black photos.
    @Test(
        .enabled("macOS draws no windows while the display sleeps") { PretendWindow.canBePictured },
        arguments: [NSAppearance.Name.aqua, .darkAqua], [Color.white, .black]
    )
    func theSwitchShowsItsStateWithoutColor(appearance: NSAppearance.Name, photos: Color) async throws {
        var edges: [Bool: Double] = [:]
        var isFilled: [Bool: Bool] = [:]
        for isOn in [false, true] {
            let model = PreviewFixtures.makeModel()
            model.showsSubfolders = isOn
            let size = NSSize(width: 60, height: 60)
            let window = PretendWindow(
                contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.appearance = NSAppearance(named: appearance)
            // As in the toolbar, whose other controls have colors.
            window.contentView = NSHostingView(rootView: photos.overlay {
                SubfolderSwitch(model: model)
                    .padding(8)
                    .gridToolbarGlass()
            }.frame(width: size.width, height: size.height))
            // macOS draws paler glass in a window behind others.
            window.isInFront = true
            let frame = NSRect(x: 17, y: 19, width: 26, height: 22)
            let picture = try await window.picture(showing: [frame])
            #expect(picture.contrast(in: frame) >= 4.5, "the symbol")
            // The left edge, where the symbol isn't.
            edges[isOn] = picture.contrast(in: NSRect(x: frame.minX - 1, y: frame.midY - 4, width: 5, height: 8))
            // The middle of the folder below its line, compared with the space beside the symbol.
            let folder = try #require(picture.brightness(at: NSPoint(x: 30, y: 28), height: size.height))
            let space = try #require(picture.brightness(at: NSPoint(x: 21, y: 30), height: size.height))
            isFilled[isOn] = abs(folder - space) > 0.3
            #expect(picture.mostColorful(in: frame, height: size.height) < 0.1, "no accent color")
        }
        #expect(try #require(edges[true]) >= 3)
        #expect(try #require(edges[false]) < 1.5)
        #expect(isFilled == [false: false, true: true])
    }

    @Test func voiceOverSaysWhetherPhotosOfSubfoldersAreShown() async throws {
        let browser = try await ShuffledBrowser(order: .filename, progressDelay: .milliseconds(1))
        defer { browser.remove() }
        let model = browser.model
        let app = await HostedApp(model)
        defer { app.close() }
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        _ = await announcements.said(in: app)
        browser.catalog.hold(orders: true)
        var hasEnded = false
        let turning = Task {
            await model.setShowsSubfolders(true)
            hasEnded = true
        }
        await waitUntil { model.orderProgress != nil && browser.catalog.isHolding || hasEnded }
        #expect(await announcements.said(in: app) == ["Sorting photos…"])
        #expect(try app.texts().contains("Sorting photos…"))
        #expect(try app.buttons().keys.contains("Cancel Sorting"))
        browser.catalog.release()
        await turning.value
        #expect(await announcements.said(in: app) == ["Showing photos in subfolders"])
        // This one isn't slow, however busy the Mac is.
        model.orderProgressDelay = .seconds(3_600)
        await model.setShowsSubfolders(false)
        #expect(await announcements.said(in: app) == ["No longer showing photos in subfolders"])
        model.orderProgressDelay = .milliseconds(1)
        let shuffling = try await browser.startHeld {
            await $0.applyShuffleSettings(ShuffleSettingsChange(
                settings: ShuffleSettings(configuration: .hierarchical()), seed: .kept))
        }
        await waitUntil { model.orderProgress != nil }
        #expect(await announcements.said(in: app) == ["Shuffling photos…"])
        browser.catalog.release()
        await shuffling.value
        #expect(await announcements.said(in: app) == ["New random order, with photos in subfolders"])
    }

    // MARK: - My place stays

    /// In the grid, the photo can get into another column, but not to another height.
    @Test(arguments: [false, true])
    func thePhotosInViewKeepTheirPlace(isFiltered: Bool) async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        if isFiltered { try await browser.label(Array(0..<12)) }
        let app = await HostedApp(model)
        defer { app.close() }
        if isFiltered {
            await model.filter(labels: [.red, nil])
            await app.settle()
        }
        // The active photo is in view.
        let active = browser.shown[7]
        model.selectItem(active)
        await app.settle()
        let height = try app.distance(of: active).y
        await model.setShowsSubfolders(true)
        await model.waitForFilter()
        try #require(browser.shown.count == 17)
        await app.settle()
        #expect(abs(try app.distance(of: active).y - height) <= 1)
        await model.setShowsSubfolders(false)
        await model.waitForFilter()
        await app.settle()
        #expect(abs(try app.distance(of: active).y - height) <= 1)

        // The active photo is out of view, and stays there.
        model.selectItem(browser.shown.last)
        await app.settle()
        try app.scrollGrid(to: 60)
        await app.settle()
        let top = try app.topPhoto()
        try #require(top.id != model.selectedItemID)
        await model.setShowsSubfolders(true)
        await model.waitForFilter()
        await app.settle()
        #expect(abs(try app.topPhoto().distance - top.distance) <= 1)
        #expect(abs(try app.distance(of: top.id).y - top.distance) <= 1)
        #expect(model.selectedItemID == browser.shown.last)
    }

    @Test func theNearestPhotosAreInViewIfMineAreHidden() async throws {
        let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
        defer { browser.remove() }
        let model = browser.model
        // In the middle of the photos of Trip, and more than fit into the window.
        for number in 0..<12 {
            try browser.save(Int64(number + 1), as: "t05 \(number).jpg", in: browser.day)
        }
        await model.refreshLibrary()
        try #require(browser.shown.count == 29)
        let app = await HostedApp(model)
        defer { app.close() }
        let inDay = Set(try browser.ids(in: browser.day))
        let middle = try #require(browser.shown.lastIndex { inDay.contains($0) }) - 4
        model.selectItem(browser.shown[middle])
        await app.settle()
        try app.scrollGrid(to: app.grid().layoutAttributesForItem(
            at: IndexPath(item: middle, section: 0))?.frame.minY ?? 0)
        await app.settle()
        let before = browser.shown
        let next = try #require(before[middle...].first { !inDay.contains($0) })
        await model.setShowsSubfolders(false)
        await app.settle()
        #expect(model.selectedItemID == nil)
        let photos = try app.photosInView().range
        #expect(photos.contains(try #require(browser.shown.firstIndex(of: next))))
    }

    @Test(arguments: [false, true])
    func theFilmstripKeepsTheActivePhotoInPlace(isLoupe: Bool) async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let app = await HostedApp(model)
        defer { app.close() }
        try await app.resizePhotos(to: HostedApp.narrowestPhotos, height: 700)
        let active = browser.shown[7]
        model.selectItem(active)
        if isLoupe { model.openLoupe() }
        await app.settle()
        func place() throws -> CGFloat {
            let filmstrip = try #require(app.filmstrip)
            let index = try #require(browser.shown.firstIndex(of: active))
            return try app.cellFrame(ofItem: index, in: filmstrip).midX
        }
        let before = try place()
        await model.setShowsSubfolders(true)
        try #require(browser.shown.count == 17)
        await app.settle()
        #expect(abs(try place() - before) <= 1)
        #expect(model.selectedItemID == active)
        #expect((model.loupe != nil) == isLoupe)
        #expect(try app.switchFrame().width > 0)
    }

    /// The photo in Loupe view is hidden, and one at the other end takes its place.
    @Test func theFilmstripFollowsThePhotoThatLoupeViewShowsInstead() async throws {
        let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
        defer { browser.remove() }
        let model = browser.model
        let app = await HostedApp(model)
        defer { app.close() }
        try await app.resizePhotos(to: HostedApp.narrowestPhotos, height: 700)
        let (hidden, other) = (browser.shown[0], browser.shown[16])
        try #require(browser.ids(in: browser.day).contains(hidden))
        model.selection = MediaSelection([hidden, other], activeID: hidden)
        model.openLoupe()
        await app.settle()
        func isOtherInView() throws -> Bool {
            let filmstrip = try #require(app.filmstrip)
            let index = try #require(browser.shown.firstIndex(of: other))
            let cell = try #require(filmstrip.layoutAttributesForItem(at: IndexPath(item: index, section: 0)))
            return filmstrip.visibleRect.contains(cell.frame)
        }
        try #require(try !isOtherInView())
        await model.setShowsSubfolders(false)
        await app.settle()
        try #require(model.selectedItemID == other)
        #expect(try isOtherInView())
    }

    // MARK: - The shuffle settings

    @Test(arguments: [false, true])
    func theShuffleSettingsSayThatTheyTurnTheSwitchOn(isOn: Bool) async throws {
        func texts(_ configuration: ShuffleConfiguration) async throws -> [String] {
            let browser = try await ShuffledBrowser(
                order: .filename, settings: ShuffleSettings(configuration: configuration), showsSubfolders: isOn)
            defer { browser.remove() }
            try #require(browser.model.showsSubfolders == isOn)
            let draft = try #require(await browser.model.makeShuffleSettingsDraft())
            let form = OffscreenWindow(ShuffleSettingsView(
                draft: draft, makeSeed: { draft.seed }, onApply: { _ in }, onCancel: {}))
            defer { form.close() }
            return form.spokenNames(.staticText)
        }
        let note = "Applying this also turns on Show Photos in Subfolders"
        #expect(try await texts(.hierarchical()).contains { $0.hasPrefix(note) } == !isOn)
        #expect(try await !texts(.stratified(by: .captureYear)).contains { $0.contains("ubfolder") })
    }

    /// A smart collection has photos from anywhere in the library, so nothing is "directly in" it.
    @Test func theShuffleSettingsSayWhichFoldersAreGroups() async throws {
        let browser = try await ShuffledBrowser(
            settings: ShuffleSettings(configuration: .stratified(by: .topLevelFolder)), showsSubfolders: true)
        defer { browser.remove() }
        func explanation() async throws -> String? {
            let draft = try #require(await browser.model.makeShuffleSettingsDraft())
            let form = OffscreenWindow(ShuffleSettingsView(
                draft: draft, makeSeed: { draft.seed }, onApply: { _ in }, onCancel: {}))
            defer { form.close() }
            return form.spokenNames(.staticText).first { $0.hasPrefix("Each folder") }
        }
        #expect(try await explanation()?.hasPrefix("Each folder directly in the open one is a group") == true)
        browser.model.selectedSource = .collection(1)
        try #require(!browser.model.canShowSubfolders)
        #expect(try await explanation()?.hasPrefix("Each folder directly in the root folder is a group") == true)
    }
}

private extension WindowPicture {
    /// From 0 to 1.
    func brightness(at point: NSPoint, height: Double) -> Double? {
        let scale = Double(image.height) / height
        let color = NSBitmapImageRep(cgImage: image)
            .colorAt(x: Int(point.x * scale), y: Int((height - point.y) * scale))?.usingColorSpace(.sRGB)
        return color.map { ($0.redComponent + $0.greenComponent + $0.blueComponent) / 3 }
    }

    /// How far the most colorful pixel is from gray, from 0 to 1.
    ///
    /// - Parameter height: That of the whole window, because pictures begin at the top.
    func mostColorful(in frame: NSRect, height: Double) -> Double {
        let bitmap = NSBitmapImageRep(cgImage: image)
        let scale = Double(image.height) / height
        var most = 0.0
        for y in Int((height - frame.maxY) * scale)..<Int((height - frame.minY) * scale) {
            for x in Int(frame.minX * scale)..<Int(frame.maxX * scale) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let parts = [color.redComponent, color.greenComponent, color.blueComponent]
                most = max(most, (parts.max() ?? 0) - (parts.min() ?? 0))
            }
        }
        return most
    }
}
#endif
