import SwiftUI
import ChidoriServices

/// Menu bar commands and keyboard shortcuts for the selected media item.
public struct MediaItemCommands: Commands {
    let model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some Commands {
        CommandMenu("Item") {
            Button("Quick Look") {
                Task { await model.performMediaItemAction(.quickLook) }
            }
            .keyboardShortcut(.space, modifiers: [])
            .disabled(!model.canPerformMediaItemAction(.quickLook))

            Button("Reveal in Finder") {
                Task { await model.performMediaItemAction(.revealInFinder) }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(!model.canPerformMediaItemAction(.revealInFinder))

            Button("Open in External Player") {
                Task { await model.performMediaItemAction(.openVideoExternally) }
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            .disabled(!model.canPerformMediaItemAction(.openVideoExternally))
        }
    }
}
