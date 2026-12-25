import AppKit

/// Answers what macOS asks the app as a whole. AppKit calls such a helper object a
/// *delegate*. This one only passes questions on to the model and gives its answers.
@MainActor
public final class LibraryAppDelegate: NSObject, NSApplicationDelegate {
    /// `Chidori.init` sets it before macOS can ask anything.
    public var model: AppModel?
    /// Tells macOS that chidori can quit now. A variable, because in a test that would end
    /// the test process.
    var reply: @MainActor (Bool) -> Void = { NSApplication.shared.reply(toApplicationShouldTerminate: $0) }

    /// Brings the window to the front, or opens it again if it was closed.
    public var showWindow: @MainActor () -> Void = {}

    /// macOS asks this for ⌘Q, after the window was closed, and when the user logs out or
    /// shuts down the Mac. After `.terminateLater`, the app goes on as usual until `reply`.
    ///
    /// Don't call `NSApplication.terminate` from a `Task` or the main queue: AppKit waits for
    /// the reply inside that call, so no other task of the main actor would get a turn. And
    /// a second call while it waits quits without asking. The Quit command, closing the
    /// window and macOS itself do neither.
    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else {
            return .terminateNow
        }
        return model.canQuit { [reply] in reply(true) } ? .terminateNow : .terminateLater
    }

    /// Here and not in the view, because the window can be gone by now.
    public func applicationWillTerminate(_ notification: Notification) {
        model?.flushBrowserStateSave()
    }
}
