// The rules are in docs/design/window.md#width-of-both-sides.
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
@testable import ChidoriApp

private let wideWindow = NSSize(width: 1_440, height: 850)

@MainActor
private func temporaryDefaults() throws -> (UserDefaults, remove: () -> Void) {
    let name = "SideWidthsTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    return (defaults, { defaults.removePersistentDomain(forName: name) })
}

@MainActor
private func openApp(
    _ model: AppModel = PreviewFixtures.makeModel(), size: NSSize = wideWindow, showsPanel: Bool = true
) async -> HostedApp {
    model.showsRightPanel = showsPanel
    return await HostedApp(model, size: size)
}

@MainActor
private extension HostedApp {
    func splitView(of side: WindowSide) throws -> NSSplitView {
        side == .sidebar ? try splitView() : try #require(views(NSSplitView.self).first)
    }

    /// What dragging the edge does, to where the side has this width.
    func drag(_ side: WindowSide, to width: CGFloat) async throws {
        let splitView = try splitView(of: side)
        splitView.setPosition(side == .sidebar ? width : splitView.frame.width - width - 1, ofDividerAt: 0)
        await settle()
    }

    /// How wide the sidebar, the photos and the right panel are. The panel has a line besides.
    func widths() throws -> [CGFloat] {
        let grid = try gridFrame()
        return [grid.minX, grid.width, model.showsRightPanel ? window.frame.width - grid.maxX - 1 : 0]
    }

    func expectWidths(_ expected: [CGFloat], _ moment: String = "", _ place: SourceLocation = #_sourceLocation) throws {
        let widths = try widths()
        #expect(widths == expected, "\(widths) \(moment)", sourceLocation: place)
    }

    /// The middle of the edge in the window.
    func edge(of side: WindowSide) throws -> NSPoint {
        let grid = try gridFrame()
        return NSPoint(x: side == .sidebar ? grid.minX : grid.maxX, y: grid.midY)
    }

    /// The view that gets a mouse button pressed there.
    func viewForPress(at point: NSPoint, clicks: Int) throws -> (view: NSView, event: NSEvent) {
        let event = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
        NSApplication.shared.setValue(event, forKey: "currentEvent")
        defer { NSApplication.shared.setValue(nil, forKey: "currentEvent") }
        let content = try #require(window.contentView)
        return (try #require(content.hitTest(content.superview?.convert(point, from: nil) ?? point)), event)
    }

    func doubleClickEdge(of side: WindowSide) async throws {
        let (view, event) = try viewForPress(at: try edge(of: side), clicks: 2)
        try #require(!(view is NSSplitView), "it would begin to drag, and wait for the mouse")
        NSApplication.shared.setValue(event, forKey: "currentEvent")
        defer { NSApplication.shared.setValue(nil, forKey: "currentEvent") }
        view.mouseDown(with: event)
        await settle()
    }

    func item(_ title: String) throws -> NSMenuItem {
        let menu = NSHostingMenu(rootView: PanelSizeMenuItems(model: model))
        menu.update()
        return try #require(menu.items.first { $0.title == title }, "\(title)")
    }
}

extension WindowTests {
    @Test(.likeOnTheMaintainersMac) func bothSidesAreAsWideAsIDragThem() async throws {
        let app = await openApp()
        defer { app.close() }
        try app.expectWidths([260, 939, 240])
        try await app.drag(.sidebar, to: 500)
        try await app.drag(.rightPanel, to: 500)
        try app.expectWidths([500, 439, 500])
        try await app.drag(.sidebar, to: 900)
        try app.expectWidths([500, 439, 500], "not wider than that")
        try await app.drag(.sidebar, to: 320)
        try app.expectWidths([320, 619, 500])
        #expect(app.window.frame.width == 1_440)
        // Opening something or a new status updates the views around them.
        app.model.libraryWork.begin(.rescanningFolder)
        try await app.select("clip.mkv")
        try app.expectWidths([320, 619, 500])
    }

    @Test(.likeOnTheMaintainersMac) func aDoubleClickOnAnEdgeBringsBackTheNormalWidth() async throws {
        let app = await openApp()
        defer { app.close() }
        try await app.drag(.sidebar, to: 400)
        try await app.drag(.rightPanel, to: 450)
        try await app.doubleClickEdge(of: .sidebar)
        try app.expectWidths([260, 729, 450])
        try await app.doubleClickEdge(of: .rightPanel)
        try app.expectWidths([260, 939, 240])

        // The first click still begins to drag, and a double-click on a photo isn't one on the edge.
        for side in [WindowSide.sidebar, .rightPanel] {
            let edge = try app.edge(of: side)
            #expect(try app.viewForPress(at: edge, clicks: 1).view === app.splitView(of: side))
            let photos = NSPoint(x: edge.x + (side == .sidebar ? 6 : -6), y: edge.y)
            #expect(try app.viewForPress(at: photos, clicks: 2).view.isDescendant(of: app.grid()))
        }
    }

    @Test(.likeOnTheMaintainersMac) func bothSidesKeepTheirWidthInANewWindowAndAfterARestart() async throws {
        let (defaults, remove) = try temporaryDefaults()
        defer { remove() }
        func makeModel() throws -> AppModel {
            try PreviewFixtures.makeModel(using: PreviewFixtures.makeEnvironment(), loupeDefaults: defaults)
        }
        let model = try makeModel()
        let first = await openApp(model)
        try await first.drag(.sidebar, to: 330)
        try await first.drag(.rightPanel, to: 410)
        first.closeForGood()
        let second = await openApp(model)
        #expect(try second.widths() == [330, 699, 410])
        second.close()
        // In a small window first, which changes nothing.
        for size in [HostedApp.smallest, wideWindow] {
            let restarted = await openApp(try makeModel(), size: size)
            defer { restarted.close() }
            #expect(try restarted.widths() == (size == wideWindow ? [330, 699, 410] : [210, 419, 330]))
        }
    }

    @Test(.likeOnTheMaintainersMac) func aSmallWindowMakesThemNarrowerForTheTimeBeing() async throws {
        let app = await openApp()
        defer { app.close() }
        try await app.drag(.rightPanel, to: 500)
        try await app.drag(.sidebar, to: 480)
        for width: CGFloat in [1_440, 1_400, 1_250, 1_100, 960, 1_100, 1_250, 1_440] {
            await app.resize(to: NSSize(width: width, height: 850))
            let widths = try app.widths()
            #expect(widths[0] >= 210 && widths[1] >= 419 && widths[2] >= 240, "\(widths) in \(width)")
            #expect(widths.reduce(1, +) == width)
            #expect(app.window.frame.width == width)
            // The one that I dragged last gives way last.
            #expect(widths[0] == min(480, width - 420 - 240), "\(width)")
            for (name, frame) in try app.buttons() {
                #expect(app.window.convertFromScreen(frame).maxX <= width, "\(name) in \(width)")
            }
        }
        try app.expectWidths([480, 459, 500])
    }

    /// The other side gives way, and the photos stay as wide as they are.
    @Test(.likeOnTheMaintainersMac) func inTheSmallestWindowAnEdgeStillFollowsThePointer() async throws {
        let app = await openApp(size: HostedApp.smallest)
        defer { app.close() }
        try await app.drag(.rightPanel, to: 500)
        try app.expectWidths([210, 419, 330])
        for width: CGFloat in [220, 270, 300, 250, 210] {
            try await app.drag(.sidebar, to: width)
            try app.expectWidths([width, 419, 540 - width])
        }
        try await app.drag(.sidebar, to: 400)
        try app.expectWidths([300, 419, 240])
        await app.resize(to: wideWindow)
        try app.expectWidths([300, 809, 330])
    }

    @Test(.likeOnTheMaintainersMac) func aHiddenSideComesBackWithItsWidth() async throws {
        let app = await openApp()
        defer { app.close() }
        try await app.drag(.sidebar, to: 400)
        try await app.drag(.rightPanel, to: 500)
        for _ in 1...2 {
            app.model.toggleRightPanel()
            await app.settle()
            try app.expectWidths([400, 1_040, 0])
            app.model.toggleRightPanel()
            await app.settle()
            try app.expectWidths([400, 539, 500])
        }
        try await app.toggleSidebar(photosStartAt: 0)
        try app.expectWidths([0, 939, 500])
        // Meanwhile, the window got too small for both.
        await app.resize(to: HostedApp.smallest)
        try await app.toggleSidebar(photosStartAt: 210)
        try app.expectWidths([210, 419, 330])
        app.model.toggleRightPanel()
        await app.settle()
        try app.expectWidths([300, 660, 0], "there is room again")
        app.model.toggleRightPanel()
        await app.settle()
        try app.expectWidths([210, 419, 330])
        #expect(app.window.frame.width == 960)
    }

    @Test(.likeOnTheMaintainersMac) func theButtonsAboveThePanelStayWhileItsEdgeIsDragged() async throws {
        let app = await openApp()
        defer { app.close() }
        let names = ["Grid", "Loupe", "More Index Actions", "Index Details", "Hide Right Panel"]
        func buttons() throws -> [String: NSRect] {
            try app.controls(["AXButton", "AXMenuButton", "AXRadioButton"]).filter { names.contains($0.key) }
        }
        let before = try buttons()
        #expect(before.count == names.count, "\(before.keys)")
        for width: CGFloat in [241, 247, 260, 333, 500, 240] {
            try await app.drag(.rightPanel, to: width)
            #expect(try buttons() == before, "\(width)")
        }
    }

    @Test(.likeOnTheMaintainersMac) func theMenuMakesThemWiderAndNarrower() async throws {
        let app = await openApp(size: NSSize(width: 960, height: 600))
        defer { app.close() }
        try await app.choose("Wider Sidebar")
        try app.expectWidths([280, 439, 240])
        try await app.choose("Wider Sidebar")
        try app.expectWidths([300, 419, 240])
        #expect(try !app.item("Wider Sidebar").isEnabled, "the photos need the rest")
        try await app.choose("Wider Right Panel")
        try app.expectWidths([280, 419, 260])
        try await app.choose("Normal Sidebar Width")
        try app.expectWidths([260, 439, 260])
        #expect(try !app.item("Normal Sidebar Width").isEnabled)
        for _ in 1...3 { try await app.choose("Narrower Sidebar") }
        try app.expectWidths([210, 489, 260])
        #expect(try !app.item("Narrower Sidebar").isEnabled)
        try await app.choose("Narrower Right Panel")
        try app.expectWidths([210, 509, 240])
        app.model.toggleRightPanel()
        await app.settle()
        for title in ["Wider Right Panel", "Narrower Right Panel", "Normal Right Panel Width"] {
            #expect(try !app.item(title).isEnabled, "\(title)")
        }
    }

    /// The panel gets the room of the sidebar only once that has slid away.
    @Test(.likeOnTheMaintainersMac, .enabled("macOS slides nothing while the display sleeps") { PretendWindow.canBePictured })
    func nothingEndsOutsideTheWindowWhileTheSidebarSlides() async throws {
        let app = await openApp(size: HostedApp.smallest)
        defer { app.close() }
        try await app.drag(.rightPanel, to: 500)
        try await app.drag(.sidebar, to: 300)
        app.window.openUnseen()
        await app.settle()
        let outer = try app.splitView(of: .rightPanel)
        for presses in [1, 3, 2, 1] {
            for _ in 1...presses { app.model.toggleSidebar() }
            var widest: CGFloat = 0
            await waitUntil {
                widest = max(widest, outer.frame.width)
                let isHidden = app.model.isSidebarHidden == true
                return (try? app.widths()) == (isHidden ? [0, 629, 330] : [300, 419, 240])
                    && (try? app.splitView().inLiveResize) == false
            }
            await app.settle()
            #expect(widest == 960, "\(presses)")
            #expect(app.window.frame.width == 960)
        }
    }
}

@MainActor
@Test(.likeOnTheMaintainersMac, arguments: [
    ("abc" as any Sendable, 260.0), (Double.nan, 260), (-5.0, 210), (1e9, 500), (333.4, 333),
] as [(any Sendable, Double)])
func aSavedWidthThatMakesNoSenseGivesAValidOne(saved: any Sendable, expected: Double) throws {
    let (defaults, remove) = try temporaryDefaults()
    defer { remove() }
    defaults.set(saved, forKey: "sidebarWidth")
    #expect(SideWidths(defaults: defaults).chosen[.sidebar] == expected)
    #expect(SideWidths(defaults: defaults).chosen[.rightPanel] == 240)
}
#endif
