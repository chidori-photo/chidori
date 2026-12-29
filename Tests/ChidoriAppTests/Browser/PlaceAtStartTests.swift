// Scenarios: "Reopening the library returns me to where I left off", "The selected photo is in
// view when chidori opens", "The window gets its former size after the photos are there" and "The
// selected photo is gone when chidori opens" in features/browsing/browser-state.feature.
#if DEBUG
import AppKit
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

/// A library with the folder Trip, which has no photos of its own but 3,000 in its subfolders.
/// Trip is open, with those photos.
@MainActor
private final class LargeLibrary {
    private static let path = "/Volumes/Test/Library"

    private let directory: URL
    private let fileSystem: FakeFileSystem
    private let sortStore: FolderSortPreferenceStore
    private let stateStore = BrowserStateStore.ephemeral()
    private(set) var model: AppModel
    private(set) var app: HostedApp
    private var environment: AppEnvironment

    init(order: FolderSortOrder) async throws {
        directory = try makeTemporaryDirectory()
        let days = (1...5).map { "Day \($0)" }
        var listings = [
            Self.path: [ShuffledBrowser.folder("Other"), ShuffledBrowser.folder("Trip")],
            "\(Self.path)/Other": [],
            "\(Self.path)/Trip": days.map(ShuffledBrowser.folder),
        ]
        for day in days {
            listings["\(Self.path)/Trip/\(day)"] = (0..<600).map {
                FileEntry(name: "\(day) \(1_000 + $0).jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000)
            }
        }
        fileSystem = FakeFileSystem(listings)
        sortStore = .ephemeral(initial: order, showsSubfolders: true)
        environment = try Self.open(directory, fileSystem)
        try addLibraryRoot(to: environment)
        _ = try environment.chooseIndexScope.execute(.everything)
        _ = try await environment.indexer.runNextJob()
        model = Self.makeModel(environment, sortStore, stateStore)
        app = await HostedApp(model)
        await model.start()
        await model.selectFolder(try folder("Trip").id)
        await app.settle()
        try #require(shown.count == 3_000)
    }

    private static func open(_ directory: URL, _ fileSystem: FakeFileSystem) throws -> AppEnvironment {
        try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: fileSystem, decoder: FakeDecoder())
    }

    private static func makeModel(
        _ environment: AppEnvironment, _ sortStore: FolderSortPreferenceStore, _ stateStore: BrowserStateStore,
        progressDelay: Duration = .seconds(3_600)
    ) -> AppModel {
        AppModel(
            openEnvironment: { environment }, scheduledRescansEnabled: false, sortPreferenceStore: sortStore,
            orderProgressDelay: progressDelay, browserStateStore: stateStore)
    }

    /// Quits, and opens chidori again.
    ///
    /// - Parameters:
    ///   - isSlow: Whether the window shows the library, and then the photos, before chidori
    ///     knows which one was selected.
    ///   - changeCatalog: Runs while chidori is closed.
    ///   - beforeLayout: Runs once the photos are there, and before the window rests.
    func relaunch(
        isSlow: Bool = false, changeCatalog: () throws -> Void = {},
        beforeLayout: (HostedApp) throws -> Void = { _ in }
    ) async throws {
        model.flushBrowserStateSave()
        app.closeForGood()
        try changeCatalog()
        environment = try Self.open(directory, fileSystem)
        model = Self.makeModel(environment, sortStore, stateStore, progressDelay: isSlow ? .zero : .seconds(3_600))
        app = await HostedApp(model)
        await model.start()
        try beforeLayout(app)
        await app.settle()
    }

    private func folder(_ name: String) throws -> Folder {
        try #require(environment.catalogStore.folders().first { $0.path.displayPath == "Library/\(name)" })
    }

    /// Moves a photo to the folder Other, as after a check that found it there.
    func moveAway(_ id: Int64) throws {
        let item = try #require(environment.catalogStore.mediaItems(ids: [id]).first)
        let writer = try #require(environment.catalogStore as? any CatalogWriter)
        _ = try writer.applyRenameMoveAdoptions(markingMissingIDs: [id], adoptions: [
            RenameMoveAdoption(item: try MediaItem(
                id: id, volumeID: item.volumeID, folderID: folder("Other").id, kind: item.kind,
                path: try RelativePath("Library/Other/moved.jpg"), metadata: item.metadata,
                fileSize: item.fileSize, modifiedAt: item.modifiedAt, dateAdded: item.dateAdded,
                contentFingerprint: nil)),
        ])
    }

    var shown: [Int64] { model.folderContents?.snapshot.itemIDs ?? [] }

    /// How far the grid and the filmstrip are scrolled.
    var places: [NSPoint] {
        get throws {
            try [app.grid(), #require(app.filmstrip)].map {
                try #require($0.enclosingScrollView).contentView.bounds.origin
            }
        }
    }

    /// Fails for each view that doesn't show the whole selected photo.
    func expectSelectedPhotoInView(sourceLocation: SourceLocation = #_sourceLocation) throws {
        let index = try #require(shown.firstIndex { $0 == model.selectedItemID }, sourceLocation: sourceLocation)
        #expect(try app.showsWholeCell(ofItem: index), "the grid", sourceLocation: sourceLocation)
        let filmstrip = try #require(app.filmstrip, sourceLocation: sourceLocation)
        let cell = try #require(
            filmstrip.layoutAttributesForItem(at: IndexPath(item: index, section: 0)), sourceLocation: sourceLocation)
        #expect(filmstrip.visibleRect.contains(cell.frame), "the filmstrip", sourceLocation: sourceLocation)
    }

    /// Scrolls the filmstrip as the user does.
    func scrollFilmstrip(to x: CGFloat) async throws {
        let scrollView = try #require(app.filmstrip?.enclosingScrollView)
        scrollView.contentView.scroll(to: NSPoint(x: x, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        await app.settle()
    }

    func remove() {
        app.closeForGood()
        try? FileManager.default.removeItem(at: directory)
    }
}

/// How I left the library. The 2,000th photo is the active one in all of them.
enum LeftLibrary: CaseIterable {
    case inView
    case severalInView
    /// I scrolled away from it.
    case outOfView
    /// I went there in Loupe view, so the grid was last where I opened that.
    case inLoupeView
    case inRandomOrder

    /// Whether the grid and the filmstrip begin where they were.
    var keepsPlaces: Bool { self == .inView || self == .severalInView }
}

extension WindowTests {
    @Test(arguments: LeftLibrary.allCases, [false, true])
    func theSelectedPhotoIsInViewWhenChidoriOpens(left: LeftLibrary, isSlow: Bool) async throws {
        let library = try await LargeLibrary(order: left == .inRandomOrder ? .random : .filename)
        defer { library.remove() }
        let (model, app, photo) = (library.model, library.app, library.shown[1_999])
        if left == .inLoupeView {
            model.selectItem(library.shown[100])
            await app.settle()
            model.openLoupe()
            await app.settle()
        }
        model.selectItem(photo)
        await app.settle()
        switch left {
        case .severalInView:
            model.extendSelection(to: library.shown[1_990])
            await app.settle()
        case .outOfView:
            try app.scrollGrid(to: 20_000)
            try await library.scrollFilmstrip(to: 20_000)
        case .inView, .inLoupeView, .inRandomOrder:
            break
        }
        // A bit away from where chidori itself puts the photo, but still in view.
        if left.keepsPlaces {
            try await app.scrollGrid(by: 30)
            try await library.scrollFilmstrip(to: library.places[1].x + 40)
            try library.expectSelectedPhotoInView()
        }
        let (active, selection) = (model.selectedItemID, model.selection)
        let places = left.keepsPlaces ? try library.places : []

        try await library.relaunch(isSlow: isSlow)

        #expect(library.model.selectedItemID == active)
        #expect(library.model.selection.itemIDs == selection.itemIDs)
        try library.expectSelectedPhotoInView()
        if left.keepsPlaces {
            #expect(try library.places == places, "they are where I left them")
        }
    }

    /// Without another photo to go on to, the views are where I left them.
    @Test func theViewsStayWhereTheyWereIfTheSelectedPhotoIsGone() async throws {
        let library = try await LargeLibrary(order: .filename)
        defer { library.remove() }
        let photo = library.shown[1_999]
        library.model.selectItem(photo)
        await library.app.settle()
        // Photos before that one, so that they stay where they are.
        try library.app.scrollGrid(to: 20_000)
        try await library.scrollFilmstrip(to: 20_000)
        let places = try library.places

        try await library.relaunch(changeCatalog: { try library.moveAway(photo) })

        try #require(!library.shown.contains(photo))
        #expect(library.model.selection.isEmpty)
        #expect(try library.places == places)
    }

    /// macOS gives the window and the sidebar the sizes that they had when chidori quit, but not
    /// always before the photos are there. In a smaller view, the selected photo can be out of view.
    @Test(arguments: LateSize.allCases)
    func theViewsAreWhereTheyWereOnceTheyHaveTheirSize(late: LateSize) async throws {
        let library = try await LargeLibrary(order: .filename)
        defer { library.remove() }
        switch late {
        case .narrowSidebar, .wideSidebar:
            try library.app.splitView().setPosition(late.sidebar, ofDividerAt: 0)
        case .largeWindow:
            await library.app.resize(to: LateSize.window)
        }
        await library.app.settle()
        library.model.selectItem(library.shown[1_999])
        await library.app.settle()
        if late == .largeWindow {
            // The photo is now near the lower edge and the right one.
            try await library.app.scrollGrid(by: -250)
            try await library.scrollFilmstrip(to: library.places[1].x - 450)
            try library.expectSelectedPhotoInView()
        }
        let places = try library.places

        try await library.relaunch(beforeLayout: { app in
            if late != .largeWindow { try app.splitView().setPosition(late.sidebar, ofDividerAt: 0) }
        })
        if late == .largeWindow {
            try library.expectSelectedPhotoInView()
            await library.app.resize(to: LateSize.window)
        }

        try library.expectSelectedPhotoInView()
        #expect(try library.places == places)
    }

    /// From then on, another size leaves the photos in view that I scrolled to.
    @Test func theViewsDoNotReturnOnceIHaveScrolled() async throws {
        let library = try await LargeLibrary(order: .filename)
        defer { library.remove() }
        library.model.selectItem(library.shown[1_999])
        await library.app.settle()
        try await library.relaunch()
        let app = library.app
        try app.scrollGrid(to: 20_000)
        try await library.scrollFilmstrip(to: 20_000)
        let first = try app.photosInView().range.lowerBound

        await app.resize(to: NSSize(width: 1_100, height: 700))

        #expect(try app.photosInView().range.contains(first))
        #expect(try library.places[1].x == 20_000)
    }
}

/// What gets its size only after the photos are there.
enum LateSize: CaseIterable {
    case narrowSidebar
    case wideSidebar
    case largeWindow

    static let window = NSSize(width: 1_500, height: 900)

    var sidebar: CGFloat { self == .narrowSidebar ? 210 : 300 }
}
#endif
