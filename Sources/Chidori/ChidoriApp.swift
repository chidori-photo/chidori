import SwiftUI
import ChidoriApp

/// SwiftUI lifecycle entry point for the chidori macOS app.
///
/// The executable target is deliberately only this composition entry point.
/// Views, `AppModel`, previews and synthetic preview fixtures live in the
/// `ChidoriApp` library target so Xcode previews run in a supported library
/// host instead of depending on executable debug-dylib build settings.
/// The app owns one main window plus the standard macOS Settings scene; the
/// composition root creates the local catalog and services in `AppModel`, off
/// the main actor.
@main
struct Chidori: App {
    @State private var model: AppModel
    private let eventLog: AppEventLog
    /// SwiftUI makes it and gives it to the app object, but only once that exists.
    @NSApplicationDelegateAdaptor private var delegate: LibraryAppDelegate
    /// Opens a window, or brings it to the front. Works here also while there is none.
    @Environment(\.openWindow) private var openWindow

    init() {
        // Whoever asks first decides the class of the app object, so this comes before
        // anything else.
        _ = LibraryApplication.shared
        // `@State` keeps the model in a wrapper, whose name starts with an underscore.
        let eventLog = AppEventLog()
        self.eventLog = eventLog
        let model = AppModel(eventLog: eventLog)
        _model = State(initialValue: model)
        // No test covers this line, because that would mean starting the app. Without it,
        // quitting loses the changes that wait, and the place in the library.
        delegate.model = model
        // Without this one, the log doesn't say that chidori was opened and quit.
        delegate.eventLog = eventLog
    }

    var body: some Scene {
        Window(AppBuild.current.windowTitle, id: "library") {
            AppShellView(model: model)
                // The same goes for this one: once the window is closed, only macOS could open
                // it again, and a message about a change that failed would stay unseen.
                .onAppear {
                    delegate.showWindow = {
                        openWindow(id: "library")
                        // Quit in the Dock and shutting down don't bring chidori to the front.
                        NSApplication.shared.activate()
                    }
                }
        }
        .defaultSize(width: 1_440, height: 900)
        // Also if it was closed when chidori quit, and macOS opens the settings again.
        .defaultLaunchBehavior(.presented)
        .commands {
            AboutCommands()
            RepeatCommand(model: model)
            SelectionCommands(model: model)
            GridCommands(model: model)
            LibraryCommands(model: model, showWindow: { delegate.showWindow() })
            MediaItemCommands(model: model)
            HelpCommands()
        }
        // SwiftUI also adds its item to the Window menu.
        Window("Event Log", id: EventLogView.windowID) {
            EventLogView(eventLog: eventLog, model: model, showWindow: { delegate.showWindow() })
        }
        .defaultSize(width: 1_000, height: 560)
        .defaultLaunchBehavior(.suppressed)
        Window(KeyListView.title, id: KeyListView.windowID) {
            KeyListView(model: model)
        }
        .defaultSize(width: 480, height: 640)
        .defaultLaunchBehavior(.suppressed)
        Window(StatisticsView.title, id: StatisticsView.windowID) {
            StatisticsView(model: model, showWindow: { delegate.showWindow() })
        }
        .defaultSize(width: 1_040, height: 760)
        .defaultLaunchBehavior(.suppressed)
        Settings {
            SettingsView(model: model)
        }
    }
}
