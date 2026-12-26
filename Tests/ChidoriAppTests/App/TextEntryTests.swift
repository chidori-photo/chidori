// Scenarios: a seed that can't be used in features/browsing/shuffle-settings.feature, and a name
// that can't be used in features/collections/collections-in-the-sidebar.feature.
#if DEBUG
import AppKit
import SwiftUI
import Testing
@testable import ChidoriApp

extension WindowTests {
    /// It waits with what else is new, so that neither breaks off the other.
    @Test func voiceOverSaysWhyASeedCantBeUsed() async {
        func entry(problem: String?) -> TextEntryView {
            TextEntryView(
                title: "Enter Seed", label: "Seed", text: "42", action: "Use Seed",
                problem: { _ in problem }, onEnter: { _ in }, onCancel: {})
        }
        let view = NSHostingView(rootView: entry(problem: nil))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
            styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = view
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        func settle() async {
            for _ in 0..<3 {
                window.layoutIfNeeded()
                await waitUntilMainThreadIsIdle()
            }
        }
        await settle()

        Announcement.post("Sorted by capture date")
        view.rootView = entry(problem: ShuffleText.seedProblem)
        await settle()
        #expect(announcements.said() == ["Sorted by capture date. \(ShuffleText.seedProblem)"])
    }
}
#endif
