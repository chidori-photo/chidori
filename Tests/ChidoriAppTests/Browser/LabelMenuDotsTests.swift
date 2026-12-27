// Scenarios: features/labeling/color-labels.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
@testable import ChidoriApp

private enum LabelMenuPlace: CaseIterable {
    case folderTree, libraryMenu, photoMenu, photo, viewMenu, toolbar
}

@MainActor
private extension HostedApp {
    /// A menu with color labels, filled as it is when it opens.
    func labelMenu(_ place: LabelMenuPlace) throws -> NSMenu {
        func submenu(_ title: String, of items: some View) throws -> NSMenu {
            let menu = NSHostingMenu(rootView: items)
            menu.update()
            return try #require(menu.items.first { $0.title == title }?.submenu, "\(title)")
        }
        let menu = switch place {
        case .folderTree:
            try #require(try folderMenu().items.first { $0.title == "Color Label" }?.submenu)
        case .libraryMenu: try submenu("Folder Color Label", of: LibraryMenuItems(model: model))
        case .photoMenu: try submenu("Color Label", of: PhotoMenuItems(model: model))
        case .photo:
            try #require(try photoMenu().items.first { $0.title == "Color Label" }?.submenu)
        case .viewMenu: try submenu("Filter by Color Label", of: GridMenuItems(model: model))
        // SwiftUI fills the real one only when it opens, so this makes a menu of the same view.
        case .toolbar:
            try submenu("Red label", of: ColorLabelMenu(
                text: .colors, label: .red, isDisabled: false, accessibilityName: "Color label", onSelect: { _ in }))
        }
        menu.update()
        return menu
    }

    func photoMenu() throws -> NSMenu {
        let cell = try cellFrame(ofItem: 0)
        return try #require(try menu(onRightClickAt: NSPoint(x: cell.midX, y: cell.midY)))
    }

    /// What a right-click on the selected folder opens. AppKit asks the delegate for the
    /// items right before.
    func folderMenu() throws -> NSMenu {
        let menu = try #require(try folderTree().menu)
        try #require(menu.delegate).menuNeedsUpdate?(menu)
        return menu
    }
}

/// Whether macOS is to show the item's image. A test can't open a menu, so this looks at
/// what decides it. Since macOS 27, a symbol is only shown if the item asks for it.
@MainActor
private func showsImage(_ item: NSMenuItem) -> Bool {
    guard item.image != nil else { return false }
    if #available(macOS 27, *) {
        return item.preferredImageVisibility == .visible
    }
    return true
}

/// The colors in the middle of an image and of a plain area, both drawn in light appearance.
/// The system's colors differ in dark appearance.
@MainActor
private func drawn(_ image: NSImage, _ color: NSColor) throws -> (image: NSColor?, area: NSColor?) {
    let bitmap = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
    try #require(NSAppearance(named: .aqua)).performAsCurrentDrawingAppearance {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: 20, height: 20))
        color.setFill()
        NSRect(x: 20, y: 0, width: 20, height: 20).fill()
    }
    return (bitmap.colorAt(x: 10, y: 10), bitmap.colorAt(x: 30, y: 10))
}

extension WindowTests {
    @Test(arguments: LabelMenuPlace.allCases)
    fileprivate func aLabelMenuShowsTheDotOfEachColor(place: LabelMenuPlace) async throws {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        try await app.select("beach.jpg")
        let menu = try app.labelMenu(place)
        let labels = ["Red label", "Yellow label", "Green label", "Blue label", "Purple label"]
        // The menu bar offers them once more with the next photo.
        #expect(menu.items.filter(showsImage).map(\.title)
            == labels + (place == .photoMenu ? labels.map { "\($0), then next photo" } : []))
        #expect(try #require(menu.items.first { $0.title == "No label" }).image == nil)
        for label in ChidoriDomain.Label.allCases {
            let item = try #require(menu.items.first { $0.title == ColorLabelText.colors.labelText(for: label) })
            let image = try #require(item.image)
            // macOS draws a template in the color of the text.
            #expect(!image.isTemplate, "\(label)")
            let colors = try drawn(image, label.nsColor)
            #expect(colors.image == colors.area, "\(label)")
        }
    }

    /// macOS has images of its own for some commands, and hides them by itself.
    @available(macOS 27, *)
    @Test func theOtherItemsOfAFolderMenuLeaveTheirImagesToMacOS() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        let items = try app.folderMenu().items
        #expect(items.map(\.title).contains("Reveal in Finder"))
        #expect(items.allSatisfy { $0.preferredImageVisibility == .automatic })
    }
}
#endif
