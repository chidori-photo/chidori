import SwiftUI

/// The View menu's items for the sidebar and the photo grid, so that the keyboard
/// reaches everything the grid's toolbar offers.
public struct GridCommands: Commands {
    let model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some Commands {
        CommandGroup(after: .sidebar) {
            GridMenuItems(model: model)
        }
    }
}

/// What chidori adds to the View menu, as a view so that tests can make a menu of it.
struct GridMenuItems: View {
    let model: AppModel

    /// AppKit has a character for each function key (`NSF6FunctionKey`).
    private static let f6 = KeyEquivalent("\u{F709}")
    private static let f7 = KeyEquivalent("\u{F70A}")
    private static let f8 = KeyEquivalent("\u{F70B}")

    var body: some View {
        Divider()
        // Not `SidebarCommands`, whose item has another key than Lightroom Classic.
        Button(model.isSidebarHidden == true ? "Show Sidebar" : "Hide Sidebar") {
            SelectionMenuItems.unlessTyping(in: model.panels?.window) { model.toggleSidebar() }
        }
        .keyboardShortcut(Self.f7, modifiers: [])
        .disabled(model.isSidebarHidden == nil)
        Button(model.showsFilmstrip ? "Hide Filmstrip" : "Show Filmstrip") {
            SelectionMenuItems.unlessTyping(in: model.panels?.window) { model.toggleFilmstrip() }
        }
        .keyboardShortcut(Self.f6, modifiers: [])
        FilmstripSizeMenuItems(size: model.filmstripSize)
        Button(model.rightPanelTitle) {
            SelectionMenuItems.unlessTyping(in: model.panels?.window) { model.toggleRightPanel() }
        }
        .keyboardShortcut(Self.f8, modifiers: [])
        .disabled(!model.hasLibrary)
        FilterMenuItems(model: model)
        Divider()
        // Never disabled, as those in the Edit menu that have a key without ⌘.
        Button("Grid") {
            SelectionMenuItems.ifForPhotos { model.closeLoupe() }
        }
        .keyboardShortcut("g", modifiers: [])
        Button("Loupe") {
            SelectionMenuItems.ifForPhotos { model.openLoupe() }
        }
        .keyboardShortcut("e", modifiers: [])
        Button(model.isLoupeZoomed ? "Zoom to Fit" : "Zoom to 100%") {
            SelectionMenuItems.ifForPhotos { model.toggleLoupeZoom() }
        }
        .keyboardShortcut("z", modifiers: [])
        Toggle("Enlarge Small Photos", isOn: Binding(
            get: { model.enlargesSmallPhotos }, set: { model.enlargesSmallPhotos = $0 }
        ))
        Divider()
        Toggle(FolderSortText.showsSubfolders, isOn: Binding(
            get: { model.showsSubfolders },
            set: { shows in Task { await model.setShowsSubfolders(shows) } }
        ))
        .disabled(model.openContents == nil || model.isUpdatingSort)
        Menu("Sort By") {
            FolderSortMenuItems(model: model)
        }
        .disabled(model.openContents == nil)
        ThumbnailSizeMenuItems(model: model)
        Divider()
    }
}

/// A view of its own, because these two follow the strip's edge while it is dragged.
/// They have no key, because Lightroom Classic has none for this.
private struct FilmstripSizeMenuItems: View {
    let size: FilmstripSize

    var body: some View {
        Button("Taller Filmstrip") {
            size.step(1)
        }
        .disabled(!size.canStep(1))
        Button("Shorter Filmstrip") {
            size.step(-1)
        }
        .disabled(!size.canStep(-1))
    }
}

/// A view of its own, because these two follow the width of the grid: SwiftUI then
/// updates nothing else of the menu while the window is resized.
private struct ThumbnailSizeMenuItems: View {
    let model: AppModel

    var body: some View {
        Button("Larger Thumbnails") {
            model.stepThumbnailSize(1)
        }
        // The key with the plus sign, without Shift. With "+", macOS would only
        // react to Shift as well. `performPhotoKey` has the same keys without ⌘.
        .keyboardShortcut("=", modifiers: .command)
        .disabled(!model.canStepThumbnailSize(1))
        Button("Smaller Thumbnails") {
            model.stepThumbnailSize(-1)
        }
        .keyboardShortcut("-", modifiers: .command)
        .disabled(!model.canStepThumbnailSize(-1))
    }
}
