// Scenarios: features/browsing/grid-toolbar.feature, "I can read it over every photo"
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
@testable import ChidoriApp

/// What the photos beneath the toolbar look like.
enum PhotosBeneath: String, CaseIterable {
    case white, black, colorful

    /// For the photo with this number.
    @MainActor
    func thumbnail(_ number: Int) throws -> ThumbnailState {
        let colors: [NSColor] = switch self {
        case .white: [.white]
        case .black: [.black]
        // The brightest and the darkest ones side by side, with a white and a black one.
        case .colorful: [.white, .yellow, .cyan, .green, .black, .magenta, .orange, .red, .blue]
        }
        return try loadedThumbnail(.square, color: colors[number % colors.count])
    }
}

@MainActor
extension HostedApp {
    /// Fills the open folder with these photos, and scrolls until the middle of a row is beneath
    /// the toolbar. One is active, so that every control can be used.
    func showBeneathToolbar(_ photos: PhotosBeneath) async throws {
        for number in 1...400 {
            model.thumbnails[Int64(10_000 + number)] = try photos.thumbnail(number)
        }
        try await showPhotos(400)
        model.selectItem(10_100)
        await settle()
        let row = try #require(try grid().indexPathsForVisibleItems().map(\.item).max())
        try await scrollGrid(by: gridFrame().minY + ThumbnailGridMetrics.gridToolbarHeight / 2 - cellFrame(ofItem: row).midY)
    }

    /// The bar below the photos, as wide as their column.
    func toolbarBar() throws -> NSRect {
        let column = try photoColumn()
        let sort = try #require(try photoToolbar()["Sort order"])
        let height = ThumbnailGridMetrics.gridToolbarHeight
        return NSRect(x: column.start, y: (sort.midY - height / 2).rounded(), width: column.end - column.start, height: height)
    }

    /// The bars that macOS draws over the lower edge of this view, strong enough for text. Or over
    /// the upper one, beneath the window's toolbar.
    func strongBars(over photos: NSView, atTop: Bool = false) -> [NSRect] {
        sequence(first: photos, next: \.superview)
            .compactMap { ($0 as? NSSplitView)?.delegate as? NSSplitViewController }
            .flatMap(\.splitViewItems)
            .flatMap { atTop ? $0.topAlignedAccessoryViewControllers : $0.bottomAlignedAccessoryViewControllers }
            .filter { if #available(macOS 26.1, *) { $0.preferredScrollEdgeEffectStyle === NSScrollEdgeEffectStyle.hard } else { true } }
            .map { $0.view.convert($0.view.bounds, to: nil) }
    }
}

extension WindowTests {
    @Test(
        .enabled("macOS draws no windows while the display sleeps") { PretendWindow.canBePictured },
        arguments: [NSAppearance.Name.aqua, .darkAqua], PhotosBeneath.allCases
    )
    func theToolbarCanBeReadOverEveryPhoto(appearance: NSAppearance.Name, photos: PhotosBeneath) async throws {
        for size in [HostedApp.smallest, NSSize(width: 1_440, height: 900)] {
            let app = await HostedApp(PreviewFixtures.makeModel(), size: size)
            defer { app.close() }
            app.window.appearance = NSAppearance(named: appearance)
            app.window.isInFront = true
            try await app.showBeneathToolbar(photos)
            let bar = try app.toolbarBar()
            // Nobody reads the slider, and it has colors of its own.
            let controls = try app.photoToolbar().filter { $0.key != "Thumbnail size" }
            try #require(controls.count == 3, "the sort menu, the rating and the label: \(controls.keys)")
            let picture = try await app.window.picture(showing: Array(controls.values))
            // Above and below the controls, from one end to the other: another photo can be beneath
            // each letter. The last points at the right are the window's own edge.
            let free = [bar.minY + 3, bar.maxY - 8].map { NSRect(x: bar.minX, y: $0, width: bar.width - 2, height: 5) }
            for (name, frame) in controls {
                for background in free {
                    let contrast = picture.leastContrast(ofTextIn: frame, over: background)
                    #expect(contrast >= 4.5, "\(name) has \(contrast) in \(size)")
                }
            }
        }
    }

    /// How the bar looks is only in a picture, and there is none while the display sleeps. So
    /// this asks where macOS has it. No click reaches a photo, also at the ends of the bar and
    /// between its controls.
    @Test(arguments: [HostedApp.smallest, NSSize(width: 1_440, height: 900)], [false, true])
    func theToolbarIsABarAsWideAsThePhotos(size: NSSize, showsPanel: Bool) async throws {
        let model = PreviewFixtures.makeModel()
        model.showsRightPanel = showsPanel
        let app = await HostedApp(model, size: size)
        defer { app.close() }
        try await app.showBeneathToolbar(.black)
        for showsFilmstrip in [true, false] {
            model.showsFilmstrip = showsFilmstrip
            await app.settle()
            let grid = try app.grid()
            let bar = try app.toolbarBar()
            #expect(app.strongBars(over: grid) == [bar])
            #expect(try app.gridFrame().minY == bar.minY, "photos go on beneath it, to its lower edge")
            // The filmstrip's edge, which the user drags, begins 3 points above that.
            for y in [bar.minY + 5, bar.midY, bar.maxY - 2] {
                for x in stride(from: bar.minX + 2, to: bar.maxX - 1, by: 5) {
                    let view = try #require(try app.viewUnderMouse(at: NSPoint(x: x, y: y)))
                    #expect(!view.isDescendant(of: grid), "\(x), \(y) in \(bar)")
                }
            }
        }
        let bar = try app.toolbarBar()
        model.openLoupe()
        await app.settle()
        #expect(app.strongBars(over: try #require(app.largePhoto)) == [bar], "in Loupe view")
    }
}
#endif
