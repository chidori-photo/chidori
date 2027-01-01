#if DEBUG
// Scenarios: "Everything is where I left it" and "The filmstrip and the grid are never empty while
// there are photos" in features/app/closing-the-window.feature (@ui).
import AppKit
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriApp

/// How I take the window away. SwiftUI and macOS keep all its views, so nothing but these lists
/// themselves sees to it that they show the right photos afterwards.
enum WindowAway: CaseIterable {
    case closed, minimized

    @MainActor
    func begin(_ app: HostedApp) async {
        switch self {
        case .closed: app.close()
        case .minimized: app.window.minimize()
        }
        await app.settle()
    }

    @MainActor
    func end(_ app: HostedApp) async {
        switch self {
        case .closed: await app.reopen()
        case .minimized:
            app.window.bringBack()
            await app.settle()
        }
    }
}

/// What happens to 200 open photos while nobody sees them.
enum MeanwhileChange: CaseIterable {
    case nothing, photosGo, photosInViewGo, photosCome, newOrder

    @MainActor
    func happen(in app: HostedApp) async throws {
        switch self {
        case .nothing: break
        // Before those in view, as in #1096.
        case .photosGo: try await app.showNumberedPhotos(43...200)
        // Also some before them. So others take their place.
        case .photosInViewGo: try await app.showNumberedPhotos(Array(1...15) + Array(90...200))
        case .photosCome: try await app.showNumberedPhotos(-41...200)
        case .newOrder: try await app.showNumberedPhotos((1...200).reversed())
        }
        await app.settle()
    }
}

@MainActor
private extension HostedApp {
    /// Fails for each photo of a list that isn't drawn at its place, and waits for its picture.
    func expectPhotosInView(_ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let cells = try expectCellsInView(comment, sourceLocation: sourceLocation)
        await waitUntil { cells.allSatisfy { $0.view.accessibilityLabel()?.hasSuffix(", Photo") == true } }
    }

    /// Scrolls as the user does.
    /// - Parameter place: How far from the start of a list, given how far it was before.
    func scrollLists(to place: (CGFloat) -> CGFloat) async throws {
        for list in lists {
            let scrollView = try #require(list.enclosingScrollView)
            var origin = scrollView.contentView.bounds.origin
            if list.coordinator?.layout == .grid { origin.y = place(origin.y) } else { origin.x = place(origin.x) }
            scrollView.contentView.scroll(to: origin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        await settle()
    }

    /// Scrolls a bit, and then far. macOS makes new cells only for what it hasn't prepared, so
    /// nearby a list can stay empty that isn't farther away.
    func expectPhotosWhereIScroll(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await scrollLists { $0 - 60 }
        try await expectPhotosInView("after I scrolled a bit", sourceLocation: sourceLocation)
        try await scrollLists { _ in 900 }
        try await expectPhotosInView("after I scrolled far", sourceLocation: sourceLocation)
        await expectNoRepair(sourceLocation: sourceLocation)
    }
}

extension WindowTests {
    @Test(arguments: WindowAway.allCases, MeanwhileChange.allCases)
    func theGridAndTheFilmstripHaveTheirPhotos(away: WindowAway, meanwhile: MeanwhileChange) async throws {
        try await comeBack(from: away, after: meanwhile, isLoupe: false)
    }

    /// The same filmstrip, but the place follows the large photo.
    @Test(arguments: WindowAway.allCases, MeanwhileChange.allCases)
    func theFilmstripBelowALargePhotoHasItsPhotos(away: WindowAway, meanwhile: MeanwhileChange) async throws {
        try await comeBack(from: away, after: meanwhile, isLoupe: true)
    }

    /// What was done before the filmstrip was empty in #1096: photos no longer fit the filter, I chose
    /// Update, minimized the window and brought it back. Here it was empty from the update on, whatever
    /// the window did: after 42 photos had gone, it still had cells for the places 42 farther on.
    @Test(arguments: [1...42, 16...89], [false, true])
    func anUpdateThatHidesPhotosLeavesNoListEmpty(hidden: ClosedRange<Int64>, isLoupe: Bool) async throws {
        let app = try await openApp(isLoupe: isLoupe, scrolledTo: 4_000)
        defer { app.closeForGood() }
        let model = app.model
        func hide(_ hidden: Set<Int64>) {
            model.probeFilter { [model] _, _ in
                Set(await model.folderContents?.allItems.itemIDs ?? []).subtracting(hidden)
            }
        }
        hide([])
        await model.filter(labels: [nil])
        await app.settle()
        hide(Set(hidden.map { 10_000 + $0 }))
        await model.updateFilteredPhotos()
        await app.settle()
        try #require(model.openContents?.snapshot.itemIDs.count == 200 - hidden.count)
        try await app.expectPhotosInView("before it is minimized")
        await WindowAway.minimized.begin(app)
        await WindowAway.minimized.end(app)
        try await app.expectPhotosInView("once it is back")
        try await app.expectPhotosWhereIScroll()
    }

    /// Going to a noted place is where the lists lost track, in an open window (#1096).
    @Test(arguments: ReturnCause.allCases, [false, true])
    func bothListsHaveTheirPhotosAtANotedPlace(cause: ReturnCause, isAfterMinimizing: Bool) async throws {
        let app = await HostedApp(try makeLoupeModel(NumberedPhotoLoader()), size: NSSize(width: 1_200, height: 850))
        defer { app.closeForGood() }
        app.window.openFarAway()
        try await app.showNumberedPhotos(1...200)
        app.model.selectItem(10_150)
        await app.settle()
        try await app.scrollLists { _ in 900 }
        let places = app.model.browserScrollAnchors
        try await app.scrollLists { _ in 4_000 }
        if isAfterMinimizing { await WindowAway.minimized.begin(app) }
        app.model.restoreScroll(places, because: cause)
        await app.settle()
        if isAfterMinimizing { await WindowAway.minimized.end(app) }
        #expect(app.model.gridScrollRestore == nil && app.model.filmstripScrollRestore == nil)
        try await app.expectPhotosInView("at the noted place")
        try await app.expectPhotosWhereIScroll()
    }

    /// 200 photos in an open window, scrolled to some in the middle.
    private func openApp(isLoupe: Bool, scrolledTo place: CGFloat = 2_082) async throws -> HostedApp {
        let app = await HostedApp(try makeLoupeModel(NumberedPhotoLoader()), size: NSSize(width: 1_200, height: 850))
        app.window.openFarAway()
        try await app.showNumberedPhotos(1...200)
        app.model.selectItem(10_096)
        if isLoupe { app.model.openLoupe() }
        await app.settle()
        try await app.scrollLists { _ in place }
        try await app.expectPhotosInView("before")
        return app
    }

    private func comeBack(from away: WindowAway, after meanwhile: MeanwhileChange, isLoupe: Bool) async throws {
        let app = try await openApp(isLoupe: isLoupe)
        defer { app.closeForGood() }
        let (model, lists) = (app.model, app.lists)
        try #require(lists.count == (isLoupe ? 1 : 2))

        await away.begin(app)
        #expect(model.isWindowClosed == (away == .closed), "a minimized window is still open")
        try await meanwhile.happen(in: app)
        await away.end(app)
        #expect(!model.isWindowClosed)
        #expect(app.lists.elementsEqual(lists, by: ===), "SwiftUI makes no new ones")
        try await app.expectPhotosInView("once it is back")

        try await app.expectPhotosWhereIScroll()
    }
}
#endif
