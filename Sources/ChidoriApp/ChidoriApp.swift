import SwiftUI

/// SwiftUI lifecycle entry point for the chidori macOS app.
///
/// The app owns one main window; the composition root creates the local
/// catalog and services in `AppModel`, off the main actor.
@main
struct ChidoriApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("chidori", id: "library") {
            AppShellView(model: model)
        }
        .defaultSize(width: 1_440, height: 900)
    }
}
