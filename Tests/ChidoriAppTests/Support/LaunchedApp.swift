import AppKit
@testable import ChidoriApp

/// chidori as macOS starts it, but without any window (`HostedApp`).
@MainActor
struct LaunchedApp {
    let delegate = LibraryAppDelegate()

    init(_ model: AppModel) {
        delegate.model = model
        // As a protocol, because not every delegate has this function.
        (delegate as any NSApplicationDelegate).applicationDidFinishLaunching?(
            Notification(name: NSApplication.didFinishLaunchingNotification))
    }

    /// The test process goes on, so the work has to end.
    func quit() {
        delegate.work?.cancel()
    }
}
