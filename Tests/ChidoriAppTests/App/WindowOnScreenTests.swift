// Scenarios: "Opening a window that was narrower" and "Opening a window that I left partly
// outside of the screen" in features/browsing/smallest-window.feature.
#if DEBUG
import AppKit
import SwiftUI
import Testing
@testable import ChidoriApp

extension WindowTests {
    /// SwiftUI doesn't say whether a window gets its former place before or after its content.
    @Test(arguments: [false, true])
    func aWindowThatWasNarrowerOpensInsideTheScreen(contentComesFirst: Bool) async throws {
        let screen = try #require(NSScreen.main).visibleFrame
        // Not a `PretendWindow`, because macOS may move this one.
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1_440, height: 900),
            styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: AppShellView(model: PreviewFixtures.makeModel()))
        host.sceneBridgingOptions = .all
        if contentComesFirst {
            window.contentView = host
            window.layoutIfNeeded()
        }
        // As macOS saves it: the window, and then the screen it was on.
        let saved = [screen.maxX - 720, screen.minY + 20, 720, 552, screen.minX, screen.minY, screen.width, screen.height]
        window.setFrame(from: saved.map { "\(Int($0))" }.joined(separator: " ") + " ")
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
