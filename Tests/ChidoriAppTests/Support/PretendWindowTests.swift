import AppKit
import Testing
@testable import ChidoriApp

/// SwiftUI draws some frames on a thread of its own and asks the window there. An override that
/// belongs to the main thread ends the whole test process then, which happened now and then.
///
/// They ask through Objective-C, as SwiftUI does, by the names that macOS knows the getters by.
extension WindowTests {
    @Test(arguments: [
        "backingScaleFactor", "isKeyWindow", "isMainWindow", "isVisible", "isMiniaturized", "occlusionState",
        "collectionBehavior", "mouseLocationOutsideOfEventStream"
    ])
    func anyThreadMayAskAWindow(name: String) async {
        let window = pretendWindow()
        defer { window.close() }
        let here = window.value(forKey: name) as? NSObject
        let elsewhere = await Task.detached { Answer(value: window.value(forKey: name) as? NSObject) }.value.value
        #expect(here != nil)
        #expect(elsewhere == here)
    }

    @Test(arguments: ["isActive", "isFullKeyboardAccessEnabled"])
    func anyThreadMayAskTheApp(name: String) async throws {
        try PretendApplication.install()
        let app = try #require(NSApplication.shared as? PretendApplication)
        let here = app.value(forKey: name) as? NSObject
        let elsewhere = await Task.detached { Answer(value: app.value(forKey: name) as? NSObject) }.value.value
        #expect(here != nil)
        #expect(elsewhere == here)
    }

    /// What a test doesn't pretend is what macOS says.
    @Test(arguments: [nil, 1, 2, 3] as [CGFloat?])
    func aWindowHasThePixelsOfItsTestOrOfTheDisplay(pixelsPerPoint: CGFloat?) {
        let window = pretendWindow()
        defer { window.close() }
        window.pixelsPerPoint = pixelsPerPoint
        let real = NSWindow(contentRect: window.frame, styleMask: [.titled], backing: .buffered, defer: true)
        real.isReleasedWhenClosed = false
        #expect(window.backingScaleFactor == pixelsPerPoint ?? real.backingScaleFactor)
    }

    private func pretendWindow() -> PretendWindow {
        let window = PretendWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }
}

/// Numbers and the like, which never change, so they may go from one thread to another.
private struct Answer: @unchecked Sendable {
    let value: NSObject?
}
