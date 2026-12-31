import AppKit
import SwiftUI

/// The View menu's items for the photos, the filter and the panels, so that the keyboard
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

    var body: some View {
        items.disabled(model.isWindowClosed)
    }

    @ViewBuilder
    private var items: some View {
        // In the window never disabled, as Deselect Active Photo in the Edit menu, which has
        // a key without ⌘ too. The same goes for the four items after these.
        //
        // Choosing the one that is checked changes nothing, so what the check mark would become
        // (`_`) doesn't matter.
        Toggle("Grid", isOn: Binding(
            get: { model.loupe == nil },
            set: { _ in SelectionMenuItems.ifForPhotos { model.closeLoupe() } }
        ))
        .keyboardShortcut(model.keyInWindow("g"))
        Toggle("Loupe", isOn: Binding(
            get: { model.loupe != nil },
            set: { _ in SelectionMenuItems.ifForPhotos { model.openLoupe() } }
        ))
        .keyboardShortcut(model.keyInWindow("e"))
        ZoomMenuItems(model: model)
        Toggle("Enlarge Small Photos", isOn: Binding(
            get: { model.loupeZoom.enlargesSmallPhotos }, set: { model.loupeZoom.enlargesSmallPhotos = $0 }
        ))
        Divider()
        OtherPhotoMenuItems(model: model)
        Divider()
        Toggle(FolderSortText.showsSubfolders, isOn: Binding(
            get: { model.showsSubfolders && model.canShowSubfolders },
            set: { shows in Task { await model.setShowsSubfolders(shows) } }
        ))
        .disabled(model.openContents == nil || model.isUpdatingSort || !model.canShowSubfolders)
        Button(FitText.update) {
            Task { await model.updatePhotos() }
        }
        .disabled(!model.canUpdatePhotos)
        Menu("Sort By") {
            FolderSortMenuItems(model: model)
        }
        .disabled(model.openContents == nil)
        ThumbnailSizeMenuItems(model: model)
        Divider()
        FilterMenuItems(model: model)
        Divider()
        // Not `SidebarCommands`, whose item has another key than Lightroom Classic.
        Button(model.isSidebarHidden == true ? "Show Sidebar" : "Hide Sidebar") {
            SelectionMenuItems.unlessTyping(in: model.panels?.window) { model.toggleSidebar() }
        }
        .keyboardShortcut(.f7, modifiers: [])
        .disabled(model.isSidebarHidden == nil)
        Button(model.showsFilmstrip ? "Hide Filmstrip" : "Show Filmstrip") {
            SelectionMenuItems.unlessTyping(in: model.panels?.window) { model.toggleFilmstrip() }
        }
        .keyboardShortcut(.f6, modifiers: [])
        Button(model.rightPanelTitle) {
            SelectionMenuItems.unlessTyping(in: model.panels?.window) { model.toggleRightPanel() }
        }
        .keyboardShortcut(.f8, modifiers: [])
        .disabled(!model.hasLibrary)
        Menu("Panel Sizes") {
            PanelSizeMenuItems(model: model)
        }
        // macOS adds Enter Full Screen below.
        Divider()
    }
}

/// The items for going to another photo.
struct OtherPhotoMenuItems: View {
    let model: AppModel

    var body: some View {
        Button("Previous Photo") {
            SelectionMenuItems.ifForPhotos { Self.step(forward: false, in: model) }
        }
        .keyboardShortcut(model.keyInWindow(.leftArrow))
        Button("Next Photo") {
            SelectionMenuItems.ifForPhotos { Self.step(forward: true, in: model) }
        }
        .keyboardShortcut(model.keyInWindow(.rightArrow))
        Button("First Photo") {
            SelectionMenuItems.ifForPhotos { model.selectFirstItem() }
        }
        .keyboardShortcut(model.keyInWindow(.home))
        Button("Last Photo") {
            SelectionMenuItems.ifForPhotos { model.selectLastItem() }
        }
        .keyboardShortcut(model.keyInWindow(.end))
    }

    /// Goes to the next or the previous photo, as the arrow keys do.
    ///
    /// - Parameter leavingSelection: As in `AppModel.stepToPhoto`. In the grid, the arrow keys do that anyway.
    static func step(forward: Bool, leavingSelection: Bool = false, in model: AppModel) {
        // The grid scrolls no further than it has to if it moves by itself. It has to be the one of this
        // model: macOS's current event would only say where the last key or click was.
        if model.loupe == nil, let grid = model.panels?.window?.firstResponder as? ThumbnailCollectionView {
            forward ? grid.moveRight(nil) : grid.moveLeft(nil)
            // Several are still selected only if the grid has no photo to go to.
            if leavingSelection, model.selection.count > 1 {
                model.selectItem(model.selection.activeID)
            }
        } else {
            model.stepToPhoto(forward: forward, leavingSelection: leavingSelection)
        }
    }
}

/// A view of its own, because these follow the room for the large photo, which changes while
/// the window is resized.
private struct ZoomMenuItems: View {
    let model: AppModel

    var body: some View {
        Button(LoupeText.zoomTitle(model.otherLoupeLevel)) {
            SelectionMenuItems.ifForPhotos { model.toggleLoupeZoom() }
        }
        .keyboardShortcut(model.keyInWindow("z"))
        Button("Zoom In") {
            model.stepLoupeZoom(1)
        }
        // Only one item can have a key, so in the grid the thumbnails have these two.
        .keyboardShortcut(model.loupe == nil ? nil : KeyboardShortcut("="))
        .disabled(!model.canStepLoupeZoom(1))
        Button("Zoom Out") {
            model.stepLoupeZoom(-1)
        }
        .keyboardShortcut(model.loupe == nil ? nil : KeyboardShortcut("-"))
        .disabled(!model.canStepLoupeZoom(-1))
    }
}

/// What dragging the edges and lines in the window does. A view of its own, because these items follow
/// them while they are dragged. They have no keys, because Lightroom Classic has none for this.
struct PanelSizeMenuItems: View {
    let model: AppModel

    var body: some View {
        SideWidthMenuItems(
            widths: model.sections.widths, side: .sidebar, name: "Sidebar",
            isShown: model.isSidebarHidden == false, isAlone: !model.showsRightPanel)
        SectionLineMenuItems(
            line: model.sections.sidebar.line(above: .collections), above: .folders,
            share: "Share Sidebar Automatically", isShown: model.isSidebarHidden == false)
        Divider()
        FilmstripSizeMenuItems(size: model.filmstripSize)
        Divider()
        SideWidthMenuItems(
            widths: model.sections.widths, side: .rightPanel, name: "Right Panel",
            isShown: model.hasLibrary && model.showsRightPanel, isAlone: model.isSidebarHidden != false)
        SectionLineMenuItems(
            line: model.sections.rightPanel.line(above: .keywordList), above: .keywording,
            share: "Share Right Panel Equally", isShown: model.showsRightPanel)
    }
}

/// What dragging the edge of a side of the window does, and a double-click on it.
private struct SideWidthMenuItems: View {
    let widths: SideWidths
    let side: WindowSide
    let name: String
    let isShown: Bool
    /// Whether the other side is hidden.
    let isAlone: Bool

    var body: some View {
        Button("Wider \(name)") {
            widths.step(1, side, isAlone: isAlone)
        }
        .disabled(!isShown || !widths.canStep(1, side, isAlone: isAlone))
        Button("Narrower \(name)") {
            widths.step(-1, side, isAlone: isAlone)
        }
        .disabled(!isShown || !widths.canStep(-1, side, isAlone: isAlone))
        Button("Normal \(name) Width") {
            widths.reset(side)
        }
        .disabled(!isShown || widths.chosen[side] == side.normal)
    }
}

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

/// What dragging a line between two sections does, and a double-click on it.
private struct SectionLineMenuItems: View {
    let line: SectionLine
    let above: SectionShare
    /// The name of the item that does the same as the double-click.
    let share: String
    /// Whether that side of the window is. The line knows only about the sections in it.
    let isShown: Bool

    var body: some View {
        Button("More Room for \(line.section.name)") {
            line.step(1)
        }
        .disabled(!isShown || !line.canStep(1))
        Button("More Room for \(above.name)") {
            line.step(-1)
        }
        .disabled(!isShown || !line.canStep(-1))
        Button(share) {
            line.reset()
        }
        .disabled(!isShown || line.limits == nil || !line.canReset)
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
        .keyboardShortcut(model.loupe == nil ? KeyboardShortcut("=") : nil)
        .disabled(!model.canStepThumbnailSize(1))
        Button("Smaller Thumbnails") {
            model.stepThumbnailSize(-1)
        }
        .keyboardShortcut(model.loupe == nil ? KeyboardShortcut("-") : nil)
        .disabled(!model.canStepThumbnailSize(-1))
    }
}
