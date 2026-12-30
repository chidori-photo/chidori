import AppKit

/// Answers what macOS asks the app as a whole. AppKit calls such a helper object a
/// *delegate*. This one starts the model's work, passes questions on to it and gives its
/// answers.
@MainActor
public final class LibraryAppDelegate: NSObject, NSApplicationDelegate {
    /// `Chidori.init` sets it before macOS can ask anything.
    public var model: AppModel?
    /// The same goes for this one. Nil in tests that aren't about it.
    public var eventLog: AppEventLog?
    /// What chidori does for as long as it is open, with or without a window.
    private(set) var work: Task<Void, Never>?
    /// Tells macOS whether chidori quits after all. A variable, because in a test that would end
    /// the test process.
    var reply: @MainActor (Bool) -> Void = { NSApplication.shared.reply(toApplicationShouldTerminate: $0) }

    /// The menu bar. A variable, because a test process has none.
    var menuBar: @MainActor () -> NSMenu? = { NSApplication.shared.mainMenu }

    /// Brings the window to the front, or opens it again if it was closed. `Chidori` sets it,
    /// because only SwiftUI can do that.
    public var showWindow: @MainActor () -> Void = {}

    public override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(menuDidOpen), name: NSMenu.didBeginTrackingNotification, object: nil)
    }

    /// AppKit says this once when the user opens the menu bar, before any of its menus is
    /// there, and also for every other menu.
    @objc private func menuDidOpen(_ notification: Notification) {
        if let menu = notification.object as? NSMenu, menu === menuBar() {
            model?.menuBarDidOpen()
        } else {
            model?.menuDidOpen()
        }
    }

    /// Here and not in a `.task` of the window's view, because SwiftUI cancels that when the
    /// window closes.
    public func applicationDidFinishLaunching(_ notification: Notification) {
        eventLog?.didOpen(version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
        work = model.map { model in Task { await model.work() } }
    }

    /// Without this, SwiftUI quits an app with a single window when that closes. Indexing and
    /// checks can take hours, and nobody has to watch them.
    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// macOS calls this for a click in the Dock, or if chidori is opened again. It brings the
    /// window back itself, but not while the settings are open.
    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if model?.isWindowClosed == true {
            showWindow()
        }
        return true
    }

    /// macOS asks this for ⌘Q, and when the user logs out or
    /// shuts down the Mac. After `.terminateLater`, the app goes on as usual until `reply`.
    /// If that says no, macOS also ends the logout.
    ///
    /// Don't call `NSApplication.terminate` from a `Task` or the main queue: AppKit waits for
    /// the reply inside that call, so no other task of the main actor would get a turn. And
    /// a second call while it waits quits without asking. The Quit command and
    /// macOS itself do neither.
    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else {
            return .terminateNow
        }
        let canQuit = model.canQuit(showWindow: showWindow) { [reply, showWindow] canQuit in
            reply(canQuit)
            if !canQuit {
                // It has the message or the question. Without it, chidori would go on unseen.
                showWindow()
            }
        }
        return canQuit ? .terminateNow : .terminateLater
    }

    /// Here and not in the view, because the window can be gone by now.
    public func applicationWillTerminate(_ notification: Notification) {
        model?.flushBrowserStateSave()
        model?.folderTree.memory.saveNow()
        model?.collections.memory.saveNow()
        model?.keywordList.memory.saveNow()
        eventLog?.willQuit()
    }
}
