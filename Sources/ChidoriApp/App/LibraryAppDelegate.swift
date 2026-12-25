import AppKit

/// Answers what macOS asks the app as a whole. AppKit calls such a helper object a
/// *delegate*.
@MainActor
public final class LibraryAppDelegate: NSObject, NSApplicationDelegate {
    public var model: AppModel?
    /// Tells macOS that chidori can quit now. A variable, because in a test that would end
    /// the test process.
    var reply: @MainActor (Bool) -> Void = { NSApplication.shared.reply(toApplicationShouldTerminate: $0) }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        .terminateNow
    }
}
