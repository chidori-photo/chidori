// Scenario: The limit can't be changed in features/thumbnails/thumbnail-cache-settings.feature.
#if DEBUG
import AppKit
import SwiftUI
import Testing
@testable import ChidoriApp

extension WindowTests {
    @Test func voiceOverSaysEachTimeThatTheCacheLimitDidNotChange() async throws {
        let model = PreviewFixtures.makeModel()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 640),
            styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: SettingsView(model: model))
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        func settle() async {
            for _ in 0..<3 {
                window.layoutIfNeeded()
                await waitUntilMainThreadIsIdle()
            }
        }
        await settle()
        for _ in 1...2 {
            // What `updateThumbnailCacheCap` does when it fails.
            model.thumbnailCacheSettingsError = .updateFailed
            await settle()
            #expect(announcements.said() == [ThumbnailCacheSettingsError.updateFailed.userMessage])
        }
        model.thumbnailCacheSettingsError = nil
        await settle()
        #expect(announcements.said() == [])
    }
}
#endif
