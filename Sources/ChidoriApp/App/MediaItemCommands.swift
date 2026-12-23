import SwiftUI
import ChidoriServices

/// Menu bar commands and keyboard shortcuts for the selected media item.
public struct MediaItemCommands: Commands {
    let model: AppModel

    /// `AppModel.libraryMenu` must not use any of these as well.
    static let shortcuts: [MediaItemBrowserAction: KeyboardShortcut] = [
        .quickLook: KeyboardShortcut(.space, modifiers: []),
        .revealInFinder: KeyboardShortcut("r", modifiers: [.command, .shift]),
        .openVideoExternally: KeyboardShortcut("o", modifiers: [.command, .shift]),
    ]

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some Commands {
        CommandMenu("Item") {
            Button("Quick Look") {
                Task { await model.performMediaItemAction(.quickLook) }
            }
            .keyboardShortcut(Self.shortcuts[.quickLook])
            .disabled(!model.canPerformMediaItemAction(.quickLook))

            Button("Reveal in Finder") {
                Task { await model.performMediaItemAction(.revealInFinder) }
            }
            .keyboardShortcut(Self.shortcuts[.revealInFinder])
            .disabled(!model.canPerformMediaItemAction(.revealInFinder))

            Button("Open in External Player") {
                Task { await model.performMediaItemAction(.openVideoExternally) }
            }
            .keyboardShortcut(Self.shortcuts[.openVideoExternally])
            .disabled(!model.canPerformMediaItemAction(.openVideoExternally))

            Divider()
            Menu("Color Label") {
                let current = model.selectedItem?.colorLabel
                ColorLabelMenuItems(isChecked: { $0 == current }) { label in
                    Task { await model.chooseSelectedItemLabel(label) }
                }
            }
            .disabled(model.selectedItem == nil || model.isUpdatingLabel)
        }
    }
}
