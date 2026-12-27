// Scenarios: "Opening a window that was narrower" and "Opening a window that I left partly
// outside of the screen" in features/browsing/smallest-window.feature.
#if DEBUG
import AppKit
import SwiftUI
import Testing
@testable import ChidoriApp

extension WindowTests {
    /// SwiftUI doesn't say whether a window gets its former place before or after its content.
    ///
    /// macOS can save a window without the height of its toolbar, and then adds that again. It
    /// does so here only if the content doesn't reach under the toolbar.
    @Test(arguments: [false, true], [false, true])
    func aWindowThatWasNarrowerOpensInsideTheScreen(contentComesFirst: Bool, reachesUnderToolbar: Bool) async throws {
        let screen = try #require(NSScreen.main).visibleFrame
        func makeWindow() -> (window: NSWindow, host: NSView) {
            // Not a `PretendWindow`, because macOS may move this one.
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1_440, height: 900),
                styleMask: reachesUnderToolbar ? [.titled, .resizable, .fullSizeContentView] : [.titled, .resizable],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: AppShellView(model: PreviewFixtures.makeModel()))
            host.sceneBridgingOptions = .all
            return (window, host)
        }
        let earlier = makeWindow()
        defer { earlier.window.close() }
        earlier.window.contentView = earlier.host
        earlier.window.layoutIfNeeded()
        try #require(earlier.window.toolbar != nil)
        earlier.window.setFrame(
            NSRect(x: screen.maxX - 720, y: screen.minY + 20, width: 960, height: 552), display: false)
        // As macOS saves it: x, y, width and height, and then the screen it was on. The earlier
        // chidori could be narrower.
        var saved = earlier.window.frameDescriptor.split(separator: " ")
        try #require(saved.count == 8 && saved[2] == "960")
        saved[2] = "720"

        let (window, host) = makeWindow()
        defer { window.close() }
        if contentComesFirst {
            window.contentView = host
            window.layoutIfNeeded()
        }
        window.setFrame(from: saved.joined(separator: " ") + " ")
        window.contentView = host
        window.alphaValue = 0
        window.collectionBehavior = [.transient, .ignoresCycle]
        window.orderFrontRegardless()
        await waitUntilMainThreadIsIdle()
        #expect(window.frame.width == HostedApp.smallest.width)
        #expect(window.frame.minX == max(screen.minX, screen.maxX - HostedApp.smallest.width))
        #expect(window.frame.minY == screen.minY + 20)
    }

    /// macOS never moves a `PretendWindow`, so only chidori could.
    @Test func anOpenWindowStaysWhereIPutIt() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel())
        defer { app.close() }
        let screen = try #require(NSScreen.main).visibleFrame
        let edge = NSPoint(x: screen.maxX - 500, y: screen.minY)
        app.window.setFrameOrigin(edge)
        app.window.openUnseen()
        await app.settle()
        #expect(app.window.frame.minX == max(screen.minX, screen.maxX - app.window.frame.width), "it opens on the screen")
        app.window.setFrameOrigin(edge)
        app.window.orderOut(nil)
        app.window.openUnseen()
        await app.settle()
        #expect(app.window.frame.origin == edge)
    }

    /// macOS didn't have to make it wider, so it is there because I put it there.
    @Test(arguments: [false, true])
    func aWiderWindowOpensWhereILeftIt(isPastTheLeftEdge: Bool) async throws {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: 961, height: 500))
        defer { app.close() }
        let screen = try #require(NSScreen.main).visibleFrame
        let place = NSPoint(x: isPastTheLeftEdge ? screen.minX - 400 : screen.maxX - 500, y: screen.minY)
        app.window.setFrameOrigin(place)
        app.window.openUnseen()
        await app.settle()
        #expect(app.window.frame.width == 961)
        #expect(app.window.frame.origin == place)
    }
}
#endif
