// Scenarios: features/browsing/loupe-view.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

extension WindowTests {
    @Test func theLargePhotoHasTheContextMenuOfTheGrid() async throws {
        let performer = FakeMediaItemActionPerformer()
        let app = await HostedApp(
            try makeLoupeModel(NumberedPhotoLoader(), performer: performer), size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        let model = app.model
        let click = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: app.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let coordinator = try #require(try app.grid().dataSource as? ThumbnailGridView.Coordinator)
        func id(_ name: String) throws -> Int64 {
            try #require(model.folderContents?.items.first { $0.displayName == name }).id
        }
        func content(_ menu: NSMenu) -> [String] {
            menu.update()
            return menu.items.map { "\($0.title): \($0.isEnabled)" }
        }
        var inGrid: [String: [String]] = [:]
        let names = ["beach.jpg", "clip.mkv", "missing.jpg", "notes.xyz"]
        for name in names {
            let index = try #require(model.folderContents?.snapshot.itemIDs.firstIndex(of: try id(name)))
            // Its menu says so if it isn't selected, which the large photo always is.
            model.selectItem(try id(name))
            inGrid[name] = content(try #require(coordinator.makeContextMenu(for: IndexPath(item: index, section: 0))))
        }

        model.openLoupe()
        await waitUntil { app.largePhoto != nil }
        let photo = try #require(app.largePhoto)
        for name in names {
            model.selectItem(try id(name))
            #expect(content(try #require(photo.menu(for: click))) == inGrid[name], "\(name)")
        }

        #expect(photo.enclosingScrollView?.menu(for: click) != nil, "beside the photo")
        model.selectItem(try id("clip.mkv"))
        let menu = try #require(photo.menu(for: click))
        menu.update()
        // As when a check changes the selection while the menu is open.
        model.selectItem(try id("beach.jpg"))
        let item = try #require(menu.items.first { $0.title == "Open in External Player" })
        #expect(NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item))
        await waitUntil { !performer.performed.isEmpty }
        #expect(performer.performed.last?.item.displayName == "clip.mkv")
        #expect(performer.performed.last?.action == .openVideoExternally)

        model.selectItem(nil)
        #expect(photo.menu(for: click) == nil)
    }
}
#endif
