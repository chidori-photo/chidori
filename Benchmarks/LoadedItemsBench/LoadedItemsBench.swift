// Loaded items benchmark (#137): how long is the main thread busy while the user
// scrolls through a very large folder and it is refreshed or shuffled?
//
// It shows the app's own folder view, with grid and filmstrip, in a window far
// off the screen. All photos are made up, and the catalog and thumbnail cache are
// in a temporary directory, so nothing reads the real ones or the NAS.
//
// Set CHIDORI_LOADED_ITEMS_COUNTS to other numbers of photos in the folder,
// separated by commas, and CHIDORI_RANDOM_ORDER_ONLY to 1 to measure only that.
// CHIDORI_FILMSTRIP_ONLY set to 1 measures only dragging the filmstrip's edge.
// CHIDORI_THUMBNAILS_ONLY set to 1 measures only screens of new thumbnails and their memory.
// CHIDORI_LABELS_ONLY set to 1 measures only labels and ratings for all photos of a folder.
// CHIDORI_NO_EVENT_LOG set to 1 does that without the event log, to see what it adds.
// CHIDORI_EVENT_LOG_ONLY set to 1 measures only the window of a full event log.
// CHIDORI_NO_THUMBNAILS set to 1 shows no thumbnails, to see what they add.
// CHIDORI_KEYWORDS set to 1 gives every photo keywords, to see what their badges add.
//
// `@testable import` reaches the app's internal types. A release build only
// allows that with `-enable-testing`, which `just bench-loaded-items` passes
// together with CHIDORI_BENCH. Debug builds always allow it. In any other release
// build this file is an empty program, so `just build-release` still works.
#if DEBUG || CHIDORI_BENCH
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import CatalogDefaults
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Makes up the details of any photo from its ID.
struct MadeUpCatalog: CatalogStore {
    func mediaItems(ids: [Int64]) throws -> [MediaItem] {
        try ids.map { try Self.item($0) }
    }

    private static let haveKeywords = ProcessInfo.processInfo.environment["CHIDORI_KEYWORDS"] != nil

    static func item(_ id: Int64, label: ChidoriDomain.Label? = nil) throws -> MediaItem {
        try MediaItem(
            id: id,
            volumeID: 1,
            folderID: 1,
            kind: .photo,
            path: try RelativePath("Library/IMG_\(id).jpg"),
            metadata: .photo(try PhotoMetadata(captureDate: id, width: 6_000, height: 4_000, orientation: .up)),
            fileSize: 5_000_000 + id,
            modifiedAt: 1_000,
            dateAdded: 1_000,
            contentFingerprint: nil,
            colorLabel: label,
            hasKeywords: haveKeywords
        )
    }

    func rootFolder() throws -> RootFolder? { nil }
    func volume(matching identity: VolumeIdentity) throws -> Volume? { nil }
    func volume(id: Int64) throws -> Volume? { nil }
    func folder(id: Int64) throws -> Folder? { nil }
    func folders() throws -> [Folder] { [] }
    func folderIndexStateCounts() throws -> [IndexState: Int] { [:] }
    func chosenFolderIndexStateCounts() throws -> [IndexState: Int] { [:] }
    func mediaItems(inFolder folderID: Int64) throws -> [MediaItem] { [] }
    func mediaItemIDs(inFolder folderID: Int64) throws -> [Int64] { [] }
    func activeIndexJob() throws -> IndexJob? { nil }
}

/// A folder with photos in 1,000 subfolders, for random order. Photos can be added
/// as an index job does.
final class MadeUpFolder: CatalogStore, ShuffleCatalog, @unchecked Sendable {
    private let lock = NSLock()
    private var count: Int64

    init(count: Int) { self.count = Int64(count) }

    func add(_ photos: Int64) { lock.withLock { count += photos } }
    private var last: Int64 { lock.withLock { count } }

    func shuffleInput(
        of population: Population, for configuration: ShuffleConfiguration,
        checkCancellation: @escaping @Sendable () throws -> Void
    ) async throws -> PopulationInput {
        let last = last
        let input = if let grouping = configuration.grouping {
            try ShuffleInput(
                (1...last).map { ShuffleItem(id: $0, group: .folder($0 % 1_000 + 1)) },
                groupedBy: grouping, checkCancellation: checkCancellation)
        } else {
            try ShuffleInput(ungrouped: Array(1...last), checkCancellation: checkCancellation)
        }
        return PopulationInput(input: input, lastItemID: last)
    }

    func itemIDs(
        of population: Population, newerThan itemID: Int64?,
        checkCancellation: @escaping @Sendable () throws -> Void
    ) async throws -> PopulationItemIDs {
        let last = last
        return PopulationItemIDs(itemIDs: Array((itemID ?? 0) + 1..<last + 1), lastItemID: last)
    }

    func sortedItemIDs(
        of population: Population, by order: StoredSortOrder
    ) async throws -> PopulationItemIDs {
        let last = last
        return PopulationItemIDs(itemIDs: Array(1...last), lastItemID: last)
    }

    func folder(id: Int64) throws -> Folder? {
        try Folder(
            id: 1, volumeID: 1, parentID: nil, path: RelativePath("Library"), indexState: .indexed, lastCheckedAt: 1)
    }
    func mediaItems(ids: [Int64]) throws -> [MediaItem] { try MadeUpCatalog().mediaItems(ids: ids) }
    func mediaItemIDs(inFolder folderID: Int64, sortedBy order: StoredSortOrder) throws -> [Int64] {
        Array(1...last)
    }
    func rootFolder() throws -> RootFolder? { nil }
    func volume(matching identity: VolumeIdentity) throws -> Volume? { nil }
    func volume(id: Int64) throws -> Volume? { nil }
    func folders() throws -> [Folder] { [] }
    func folderIndexStateCounts() throws -> [IndexState: Int] { [:] }
    func chosenFolderIndexStateCounts() throws -> [IndexState: Int] { [:] }
    func mediaItems(inFolder folderID: Int64) throws -> [MediaItem] { [] }
    func activeIndexJob() throws -> IndexJob? { nil }
}

extension AppModel {
    func showFolderContents(_ loaded: FolderContents) {
        showFolderContents(ReadPhotos(loaded), readAfter: replacedItems.now)
    }
}

/// The longest the main thread was busy without looking for new events, in ms of
/// CPU time.
///
/// The event loop tells observers when it wakes up and when it goes to sleep
/// again. Between the two, the app can't react to anything. AppKit is itself such an
/// observer: right before sleeping, it lays out and draws what changed. So the one here is
/// the first when the loop wakes up and the last before it sleeps.
@MainActor
final class LongestBlock {
    private(set) var longest = 0.0
    private var start = Times.cpuMilliseconds()

    func watch(_ work: () -> Void) {
        longest = 0
        start = Times.cpuMilliseconds()
        let wakesUp = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.afterWaiting.rawValue, true, .min
        ) { _, _ in
            // The main loop calls this on the main thread.
            MainActor.assumeIsolated { self.start = Times.cpuMilliseconds() }
        }
        let fallsAsleep = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.beforeWaiting.rawValue, true, .max
        ) { _, _ in
            MainActor.assumeIsolated {
                self.longest = max(self.longest, Times.cpuMilliseconds() - self.start)
                self.start = Times.cpuMilliseconds()
            }
        }
        for observer in [wakesUp, fallsAsleep] {
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
        work()
        for observer in [wakesUp, fallsAsleep] {
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
    }
}

struct MadeUpVolume: VolumeMountResolver {
    func mountPath(for volume: Volume) -> String? { "/nonexistent/chidori-bench" }
}

/// The same picture for every photo.
struct MadeUpThumbnails: ThumbnailGenerator {
    let jpeg: Data

    init() throws {
        guard let context = CGContext(
            data: nil, width: 512, height: 384, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw ImageDecodingError.unreadable }
        for x in 0..<64 {
            for y in 0..<48 {
                context.setFillColor(CGColor(red: Double(x) / 64, green: Double(y) / 48, blue: Double((x * 7 + y * 13) % 32) / 32, alpha: 1))
                context.fill(CGRect(x: x * 8, y: y * 8, width: 8, height: 8))
            }
        }
        let data = NSMutableData()
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw ImageDecodingError.unreadable }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ImageDecodingError.unreadable }
        jpeg = data as Data
    }

    func thumbnailJPEG(
        atPath path: String, kind: MediaKind, spec: ThumbnailSpec, cancellation: ReadCancellation
    ) throws -> Data {
        // Every thumbnail then counts as unavailable.
        guard ProcessInfo.processInfo.environment["CHIDORI_NO_THUMBNAILS"] == nil else {
            throw ImageDecodingError.unreadable
        }
        return jpeg
    }
}

/// Times in ms of the same step, done many times.
struct Times {
    private var cpu: [Double] = []
    private var elapsed: [Double] = []

    /// CPU time of the main thread. Other programs can't inflate it as they do
    /// with the elapsed time.
    static func cpuMilliseconds() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6
    }

    mutating func measure(_ step: () throws -> Void) rethrows {
        let start = DispatchTime.now().uptimeNanoseconds
        let cpuStart = Self.cpuMilliseconds()
        try step()
        cpu.append(Self.cpuMilliseconds() - cpuStart)
        elapsed.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
    }

    /// Median and longest CPU time, then the same for the elapsed time.
    var row: String {
        [cpu, elapsed].map { times in
            let sorted = times.sorted()
            return String(format: "%.2f | %.2f", sorted[sorted.count / 2], sorted[sorted.count - 1])
        }.joined(separator: " | ")
    }

    var cpuRow: String { String(row.split(separator: "|").prefix(2).joined(separator: "|")) }
}

@MainActor
struct Bench {
    let count: Int
    let environment: AppEnvironment
    let librarySnapshot: LibrarySnapshot
    let folder: Folder
    let snapshot: MediaIDSnapshot

    init(count: Int, environment: AppEnvironment, librarySnapshot: LibrarySnapshot) throws {
        self.count = count
        self.environment = environment
        self.librarySnapshot = librarySnapshot
        folder = try Folder(
            id: 1, volumeID: 1, parentID: nil, path: RelativePath("Library"), indexState: .indexed, lastCheckedAt: 1)
        // Steps of a large prime visit all IDs in a scattered order, like a shuffle.
        snapshot = try MediaIDSnapshot(
            folderID: 1,
            itemIDs: (0..<count).map { Int64($0 * 982_451_653 % count + 1) }
        )
    }

    func items(_ range: Range<Int>) throws -> [MediaItem] {
        try MadeUpCatalog().mediaItems(ids: Array(snapshot.itemIDs[range]))
    }

    /// Runs the main thread's event loop, which updates the views and delivers
    /// what was loaded.
    ///
    /// That only works because `main` isn't `async`. An async one is itself a
    /// piece of work on the main queue, and no other starts before it ends.
    static func runLoop(for seconds: Double) {
        let end = Date(timeIntervalSinceNow: seconds)
        while end.timeIntervalSinceNow > 0 {
            RunLoop.main.run(mode: .default, before: end)
        }
    }

    func collectionViews(in view: NSView) -> [NSCollectionView] {
        (view as? NSCollectionView).map { [$0] } ?? view.subviews.flatMap(collectionViews(in:))
    }

    func open(limit: Int) throws -> (AppModel, NSWindow) {
        try Self.open(environment, librarySnapshot, limit: limit) { try show(in: $0) }
    }

    private static func open(
        _ environment: AppEnvironment, _ librarySnapshot: LibrarySnapshot, limit: Int,
        show: (AppModel) throws -> Void
    ) throws -> (AppModel, NSWindow) {
        let model = AppModel(
            openEnvironment: { environment },
            scheduledRescansEnabled: false,
            loadedItemLimit: limit
        )
        model.environment = environment
        model.selectedSource = .folder(1)
        try show(model)
        let window = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: 1_440, height: 900),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: FolderContentsView(model: model, snapshot: librarySnapshot))
        window.orderFrontRegardless()
        Self.runLoop(for: 1)
        return (model, window)
    }

    /// Shows the folder with its first page, as opening or refreshing it does.
    func show(in model: AppModel) throws {
        model.showFolderContents(FolderContents(folder: folder, snapshot: snapshot, items: try items(0..<512)))
    }

    /// The steps that #137 names, with this many items loaded.
    func measureSteps(loaded limit: Int) throws {
        let (model, window) = try open(limit: limit)
        defer { window.close() }
        guard let loadedItems = model.folderContents?.loadedItems else { return }
        var next = 512
        while loadedItems.count < limit, next < count - 10_000 {
            let end = min(next + 5_000, next + limit - loadedItems.count)
            model.showReadItems(try items(next..<end))
            next = end
        }
        Self.runLoop(for: 0.5)
        let loaded = loadedItems.count
        let views = collectionViews(in: window.contentView ?? NSView())
        let coordinators = views.compactMap { $0.dataSource as? ThumbnailGridView.Coordinator }
        guard coordinators.count == 2 else { fatalError("no grid and filmstrip") }

        var page = Times(), requests = Times(), update = Times(), follows = Times()
        var refresh = Times(), selection = Times(), rebuild = Times()
        for run in 0..<50 {
            let read = try items(next..<next + 40)
            next += 40
            page.measure { model.showReadItems(read) }
            // The views follow in the next turn of the event loop.
            follows.measure { Self.runLoop(for: 0.03) }
            update.measure {
                for coordinator in coordinators {
                    coordinator.update(
                        source: .folder(1),
                        snapshot: snapshot,
                        snapshotRevision: model.folderSnapshotRevision,
                        loadedItems: loadedItems,
                        selection: model.selection,
                        thumbnailSize: coordinator.layout == .grid ? model.thumbnailSize : model.filmstripSize.drawn,
                        accessibilityLabel: "Items"
                    )
                }
            }
            // From the other end of the folder, so the next page is still new.
            let end = snapshot.count - 40 * run
            let wanted = snapshot.itemIDs[end - 40..<end]
            requests.measure { for id in wanted { model.loadItemsIfNeeded(ids: [id]) } }
            Self.runLoop(for: 0.05)
        }
        let first = FolderContents(folder: folder, snapshot: snapshot, items: try items(0..<512))
        for _ in 0..<10 {
            refresh.measure { model.showFolderContents(first) }
            rebuild.measure { Self.runLoop(for: 0.2) }
        }
        // The worst case: the selected photo is the last one of all.
        model.selectItem(snapshot.itemIDs[count - 1])
        Self.runLoop(for: 0.5)
        for _ in 0..<10 {
            selection.measure { model.showFolderContents(first) }
            Self.runLoop(for: 0.2)
        }
        func line(_ name: String, _ values: String) { print("| \(count) | \(loaded) | \(name) | \(values) |") }
        line("one page of 40 items", page.row)
        line("40 requests from cells", requests.row)
        line("update grid and filmstrip", update.row)
        line("window follows a page (SwiftUI, layout, drawing)", follows.cpuRow + "| – | –")
        line("compare after a refresh", refresh.row)
        line("same, last photo selected", selection.row)
        line("window follows a refresh", rebuild.cpuRow + "| – | –")
    }

    /// Pages of details while 100,000 photos are selected and loaded, the most that can get
    /// a label: first more selected ones, then others.
    func measurePagesWithSelection() throws {
        let (model, window) = try open(limit: 5_000)
        defer { window.close() }
        let selected = AppModel.labelLimit, runs = 50, size = 40
        model.selection = MediaSelection(
            Set(snapshot.itemIDs[..<selected]), activeID: snapshot.itemIDs[0])
        // The last selected ones are loaded below, page by page.
        let first = selected - runs * size
        for start in stride(from: 0, to: first, by: 5_000) {
            model.showReadItems(try items(start..<min(start + 5_000, first)))
        }
        Self.runLoop(for: 0.5)
        for (name, start) in [("selected", first), ("not selected", selected)] {
            var page = Times()
            for run in 0..<runs {
                let read = try items(start + run * size..<start + (run + 1) * size)
                page.measure { model.showReadItems(read) }
                Self.runLoop(for: 0.03)
            }
            let loaded = model.folderContents?.loadedItems.count ?? 0
            guard loaded >= selected else { fatalError("selected photos were released") }
            print("| \(count) | \(loaded) | page of 40, \(name), with \(selected) selected | \(page.row) |")
        }
    }

    /// The longest block of the main thread while the model shows random orders,
    /// with the window and without it.
    func measureRandomOrder() throws {
        for showsWindow in [false, true] {
            let photos = MadeUpFolder(count: count)
            var environment = environment
            environment.shuffle = ShuffleServices(catalog: photos, seed: ShuffleSeed(rawValue: 1))
            environment.getFolderContentsPage = GetFolderContentsPage(store: photos)
            let (model, window) = try Self.open(environment, librarySnapshot, limit: 5_000) {
                try show(in: $0)
            }
            defer { window.close() }
            if !showsWindow { window.contentView = NSView() }
            model.currentSnapshot = librarySnapshot
            // The selected photo has to be found again in every order.
            model.selectItem(Int64(count))

            func measure(
                _ name: String, before: () -> Void = {},
                _ action: @escaping @MainActor (AppModel) async -> Void
            ) {
                var blocks: [Double] = [], waits: [Double] = []
                let block = LongestBlock()
                for _ in 0..<5 {
                    before()
                    let start = DispatchTime.now().uptimeNanoseconds
                    var end: UInt64?
                    block.watch {
                        Task {
                            await action(model)
                            end = DispatchTime.now().uptimeNanoseconds
                        }
                        while end == nil { Self.runLoop(for: 0.01) }
                        Self.runLoop(for: 0.4)
                    }
                    blocks.append(block.longest)
                    waits.append(Double((end ?? start) - start) / 1e6)
                }
                print("| \(count) | \(showsWindow ? "yes" : "no") | \(name) | "
                    + String(format: "%.1f | %.1f | %.0f |", blocks.sorted()[2], blocks.max() ?? 0, waits.sorted()[2]))
            }
            let balanced = ShuffleSettings(configuration: .stratified(by: .folder))
            model.selectedSource = .folder(1)
            for order in [FolderSortOrder.random, .filename] {
                measure("sort order: \(FolderSortText.name(for: order))", before: {
                    // Back to the other one first, which isn't measured.
                    var isDone = false
                    Task {
                        await model.setFolderSortOrder(order == .random ? .filename : .random)
                        isDone = true
                    }
                    while !isDone { Self.runLoop(for: 0.01) }
                    Self.runLoop(for: 0.4)
                }) { await $0.setFolderSortOrder(order) }
            }
            for step in ["balanced", "uniform"] {
                measure("other settings: \(step)") {
                    await $0.applyShuffleSettings(ShuffleSettingsChange(
                        settings: step == "balanced" ? balanced
                            : .uniform,
                        // A seed of its own, or the same settings again would do nothing.
                        seed: .new))
                }
            }
            measure("reshuffle") { await $0.reshuffleCurrentFolder() }
            measure("poll while indexing, nothing new") {
                await $0.refreshOrder(.whileIndexing)?.value
            }
            measure("poll while indexing, 200 new", before: { photos.add(200) }) {
                await $0.refreshOrder(.whileIndexing)?.value
            }
            measure("indexing ends, 200 new", before: { photos.add(200) }) {
                await $0.refreshOrder(.indexingEnded)?.value
            }
            measure("after a rescan, 200 new", before: { photos.add(200) }) {
                await $0.showFolderInSession(folder, hasPhotosInSubfolders: false, refreshing: .contents)
            }
        }
    }

    /// The longest block of the main thread while the user changes a large
    /// selection, with the grid and the filmstrip on screen.
    func measureSelection() throws {
        let (model, window) = try open(limit: 5_000)
        defer { window.close() }
        guard let grid = collectionViews(in: window.contentView ?? NSView()).first else { return }
        let refreshed = FolderContents(folder: folder, snapshot: snapshot, items: try items(0..<512))
        // One photo of 100 is in the folder itself, the others are in subfolders.
        let own = try MediaIDSnapshot(folderID: 1, itemIDs: Array(snapshot.itemIDs[..<(count / 100)]))
        let withoutSubfolders = FolderContents(
            folder: folder, snapshot: own, items: try items(0..<min(512, own.count)))
        let loaded = try items(512..<5_000)
        let steps: [(String, () -> Void)] = [
            ("⌘A", { grid.selectAll(nil) }),
            ("⇧→ with all selected", { grid.moveRightAndModifySelection(nil) }),
            ("refresh with all selected", { model.showFolderContents(refreshed) }),
            ("⌘-click on the active photo", { model.selection.activeID.map(model.toggleItem) }),
            ("⇧-click from the first to the last photo", {
                model.selectItem(snapshot.itemIDs[0])
                model.extendSelection(to: snapshot.itemIDs[count - 1])
            }),
            ("Escape", { grid.cancelOperation(nil) }),
            // The last one, because it leaves another view.
            ("subfolders off with all selected", { model.showFolderContents(withoutSubfolders) }),
        ]
        var blocks = Array(repeating: [Double](), count: steps.count)
        for _ in 0..<5 {
            model.showFolderContents(refreshed)
            Self.runLoop(for: 0.5)
            for (index, step) in steps.enumerated() {
                if index == steps.count - 1 {
                    model.showReadItems(loaded)
                    model.selectAllItems(activating: nil)
                    Self.runLoop(for: 0.5)
                }
                let block = LongestBlock()
                block.watch {
                    // From the event loop, as a key press comes.
                    Task { step.1() }
                    Self.runLoop(for: 0.5)
                }
                blocks[index].append(block.longest)
            }
        }
        for (step, times) in zip(steps, blocks) {
            print("| \(count) | \(step.0) | "
                + String(format: "%.1f | %.1f |", times.sorted()[2], times.max() ?? 0))
        }
    }

    /// Drags the filmstrip's edge up and down by 3 points at a time, as the mouse reports
    /// it. Each step is over when the window has drawn the strip in its new size.
    func measureFilmstripDrag(isLoupe: Bool) throws {
        let (model, window) = try open(limit: 5_000)
        defer { window.close() }
        model.selectItem(snapshot.itemIDs[count / 2])
        if isLoupe { model.openLoupe() }
        Self.runLoop(for: 1)
        func edge(in view: NSView) -> PaneEdgeView? {
            // The line in the sidebar is another one.
            if let edge = view as? PaneEdgeView, edge.accessibilityLabel() == "Filmstrip size" { return edge }
            return view.subviews.lazy.compactMap(edge(in:)).first
        }
        guard let edge = window.contentView.flatMap(edge(in:)) else { fatalError("no edge") }
        func event(_ type: NSEvent.EventType, _ height: Double) -> NSEvent {
            guard let event = NSEvent.mouseEvent(
                with: type, location: NSPoint(x: 700, y: 104 + height), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ) else { fatalError("no event") }
            return event
        }
        let block = LongestBlock()
        var steps: [Double] = []
        edge.mouseDown(with: event(.leftMouseDown, 0))
        let up = Array(stride(from: 3.0, through: 72, by: 3))
        for height in Array(repeating: up + up.dropLast().reversed() + [0], count: 5).joined() {
            block.watch {
                Task { edge.mouseDragged(with: event(.leftMouseDragged, height)) }
                Self.runLoop(for: 0.03)
            }
            steps.append(block.longest)
            guard model.filmstripSize.drawn == 72 + height else { fatalError("the strip didn't follow") }
        }
        edge.mouseUp(with: event(.leftMouseUp, 0))
        let sorted = steps.sorted()
        print("| \(count) | \(isLoupe ? "Loupe view" : "Grid") | \(steps.count) | "
            + String(format: "%.1f | %.1f | %.1f |",
                     sorted[sorted.count / 2], sorted[sorted.count * 95 / 100], sorted[sorted.count - 1]))
    }

    /// Labels and rates all photos of a folder in a real catalog, of which only the first page
    /// is loaded. Meanwhile, another thread reads photos as scrolling does.
    static func measureLabels(
        count: Int, in folder: Folder, _ environment: AppEnvironment, _ librarySnapshot: LibrarySnapshot
    ) throws {
        guard let writer = environment.catalogStore as? any CatalogWriter else { return }
        for start in stride(from: 0, to: count, by: 1_000) {
            try writer.upsertMediaItems((start..<min(start + 1_000, count)).map { number in
                try MediaItemDraft(
                    volumeID: folder.volumeID, folderID: folder.id, kind: .photo,
                    path: try RelativePath("\(folder.path.displayPath)/IMG_\(number).jpg"),
                    metadata: .photo(try PhotoMetadata(captureDate: Int64(number), width: 6_000, height: 4_000)),
                    fileSize: 5_000_000, modifiedAt: Int64(number) * 1_000, dateAdded: 1, contentFingerprint: nil
                )
            })
        }
        let contents = try environment.getFolderContentsPage.execute(folderID: folder.id)
        let (model, window) = try open(environment, librarySnapshot, limit: 5_000) {
            $0.selectedSource = .folder(folder.id)
            $0.showFolderContents(contents)
        }
        defer { window.close() }
        model.selectAllItems(activating: nil)
        runLoop(for: 0.5)
        let ids = Array(contents.snapshot.itemIDs.suffix(40))
        let block = LongestBlock()
        /// Prints how long a change takes until the catalog and the window have it.
        func measure<Value>(_ name: String, _ values: [Value], _ change: @escaping @MainActor (Value) async -> Void) {
            var waits: [Double] = [], blocks: [Double] = [], reads: [Double] = []
            for value in values {
                var isDone = false
                let store = environment.catalogStore
                let reading = Task.detached {
                    var longest = 0.0
                    while !Task.isCancelled {
                        let start = DispatchTime.now().uptimeNanoseconds
                        _ = try store.mediaItems(ids: ids)
                        longest = max(longest, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
                        try? await Task.sleep(for: .milliseconds(5))
                    }
                    return longest
                }
                let start = DispatchTime.now().uptimeNanoseconds
                block.watch {
                    Task {
                        await change(value)
                        waits.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
                        isDone = true
                    }
                    while !isDone { runLoop(for: 0.01) }
                    runLoop(for: 0.2)
                }
                blocks.append(block.longest)
                reading.cancel()
                var isRead = false
                Task {
                    reads.append((try? await reading.value) ?? .infinity)
                    isRead = true
                }
                while !isRead { runLoop(for: 0.01) }
            }
            print("| \(count) | \(name) | " + String(
                format: "%.0f | %.0f | %.1f | %.1f |",
                waits.sorted()[1], waits.max() ?? 0, blocks.max() ?? 0, reads.max() ?? 0))
        }
        // Including the question for so many photos, which is answered at once.
        measure("Label", [ChidoriDomain.Label.red, .green, nil]) { label in
            await model.chooseLabel(label, for: model.photosNow)
            guard let question = model.labelToConfirm else { fatalError("not asked") }
            model.labelToConfirm = nil
            await model.confirmLabel(question)
        }
        guard model.labelError == nil else { fatalError("not labeled: \(String(describing: model.labelError))") }
        measure("Rating", [Rating.rejected, .stars(.three), .rejected]) { rating in
            model.chooseRating(rating, for: model.photosNow)
            await model.newestChange?.value
            guard let question = model.ratingToConfirm else { fatalError("not asked") }
            model.ratingToConfirm = nil
            model.confirmRating(question)
            await model.newestChange?.value
        }
        guard model.ratingError == nil else { fatalError("not rated") }
        measure("Filter by rating", [RatingFilter.rejected, .notRejected, .rejected]) { filter in
            model.setFilter(MediaFilter(rating: filter))
            await model.filtering.search?.value
            guard model.folderContents?.snapshot.count == (filter == .rejected ? count : 0) else { fatalError("not found") }
        }
    }

    /// Scrolls to one screen of new photos after the other, and waits each time until all of
    /// them have drawn their thumbnails. Then says how much memory the pictures take.
    func measureNewThumbnails(screens: Int) throws {
        let (model, window) = try open(limit: 5_000)
        defer { window.close() }
        guard let grid = collectionViews(in: window.contentView ?? NSView()).first(where: {
            ($0.dataSource as? ThumbnailGridView.Coordinator)?.layout == .grid
        }), let clip = grid.enclosingScrollView?.contentView else { fatalError("no grid") }
        // A view's picture is in layers below its own. Core Animation draws them and hands
        // them to the window server in one go, so drawn ones are also committed.
        func isDrawn(_ layer: CALayer) -> Bool {
            !layer.needsDisplay() && (layer.sublayers ?? []).allSatisfy(isDrawn)
        }
        func hasDrawnAllThumbnails() -> Bool {
            let visible = grid.indexPathsForVisibleItems()
            return !visible.isEmpty && visible.allSatisfy { path in
                guard let square = grid.item(at: path)?.view.subviews.lazy
                    .compactMap({ $0 as? NSImageView }).first, let layer = square.layer else { return false }
                return switch model.thumbnails[snapshot.itemIDs[path.item]] {
                case .loaded(let thumbnail): square.image === thumbnail.image && isDrawn(layer)
                case .unavailable: isDrawn(layer)
                case .loading, nil: false
                }
            }
        }
        let before = Self.memoryInUse()
        let block = LongestBlock()
        var busy = Times()
        var longest: [Double] = []
        for _ in 0..<screens {
            busy.measure {
                block.watch {
                    var hasScrolled = false
                    // From the event loop, as scrolling comes.
                    Task {
                        clip.scroll(to: NSPoint(x: 0, y: clip.bounds.origin.y + clip.bounds.height))
                        grid.enclosingScrollView?.reflectScrolledClipView(clip)
                        grid.layoutSubtreeIfNeeded()
                        hasScrolled = true
                    }
                    let end = Date(timeIntervalSinceNow: 30)
                    while !hasScrolled || !hasDrawnAllThumbnails() {
                        guard end.timeIntervalSinceNow > 0 else { fatalError("thumbnails are missing") }
                        Self.runLoop(for: 0.01)
                    }
                    // Whatever is left, such as thumbnails loaded ahead.
                    Self.runLoop(for: 0.05)
                }
            }
            longest.append(block.longest)
        }
        longest.sort()
        print("| \(count) | \(grid.indexPathsForVisibleItems().count) | \(busy.cpuRow)| "
            + String(format: "%.1f | %.1f | ", longest[longest.count / 2], longest[longest.count - 1])
            + "\(model.thumbnails.loadedCount) | \(model.thumbnails.byteCount >> 20) | "
            + "\((Self.memoryInUse() - before) >> 20) |")
    }

    /// What Activity Monitor shows as the memory of this process, in bytes.
    private static func memoryInUse() -> Int64 {
        var info = task_vm_info_data_t()
        // The C function counts in units of four bytes.
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { fatalError("no memory information") }
        return Int64(info.phys_footprint)
    }

    /// Scrolls screen by screen and compares the start with the end.
    func measureScrolling(screens: Int) throws {
        let (model, window) = try open(limit: 5_000)
        defer { window.close() }
        guard let grid = collectionViews(in: window.contentView ?? NSView()).first,
              let clip = grid.enclosingScrollView?.contentView else { return }
        let part = screens / 5
        var parts = Array(repeating: Times(), count: 5)
        var shown = 0
        for screen in 0..<part * 5 {
            parts[screen / part].measure {
                clip.scroll(to: NSPoint(x: 0, y: clip.bounds.origin.y + clip.bounds.height))
                grid.enclosingScrollView?.reflectScrolledClipView(clip)
                Self.runLoop(for: 0.04)
            }
            shown = max(shown, grid.indexPathsForVisibleItems().map(\.item).max() ?? 0)
        }
        print("| \(count) | \(shown) | " + parts.map(\.cpuRow).joined(separator: "| ") + "| \(model.folderContents?.loadedItems.count ?? 0) | \(model.thumbnails.loadedCount) |")
    }
}

@main
struct LoadedItemsBench {
    @MainActor
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-bench-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let eventLog = AppEventLog(directory: { directory })
        let hasEventLog = ProcessInfo.processInfo.environment["CHIDORI_NO_EVENT_LOG"] == nil
        let base = try AppEnvironment.open(
            databaseURL: directory.appendingPathComponent("catalog.sqlite"),
            mountResolver: MadeUpVolume(),
            thumbnailGenerator: try MadeUpThumbnails(),
            thumbnailCacheDirectoryURL: directory.appendingPathComponent("thumbnails"),
            eventLog: hasEventLog ? eventLog.log : nil
        )
        guard let identity = VolumeIdentity(networkServer: "bench.local", share: "photos") else { return }
        _ = try base.addRootFolder.execute(
            AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
        )
        let environment = AppEnvironment(
            catalogStore: base.catalogStore,
            folderLocationResolver: base.folderLocationResolver,
            addRootFolder: base.addRootFolder,
            chooseIndexScope: base.chooseIndexScope,
            chooseIndexSubtrees: base.chooseIndexSubtrees,
            getIndexCoverage: base.getIndexCoverage,
            getVolumeStatus: base.getVolumeStatus,
            getLibrarySnapshot: base.getLibrarySnapshot,
            getLibraryFolders: base.getLibraryFolders,
            listSubfolders: base.listSubfolders,
            getFolderContents: base.getFolderContents,
            getFolderContentsPage: base.getFolderContentsPage,
            getMediaItems: GetMediaItems(store: MadeUpCatalog()),
            setFolderColorLabel: base.setFolderColorLabel,
            undoableChanges: base.undoableChanges,
            photoKeywords: base.photoKeywords,
            filterMediaItems: base.filterMediaItems,
            shuffle: base.shuffle,
            resolveMediaItemAction: base.resolveMediaItemAction,
            mediaItemActionPerformer: base.mediaItemActionPerformer,
            indexer: base.indexer,
            thumbnailService: base.thumbnailService,
            thumbnailRequestBuilder: base.thumbnailRequestBuilder,
            thumbnailDecoding: base.thumbnailDecoding,
            largePhotos: base.largePhotos
        )
        var loadedSnapshot: LibrarySnapshot?
        Task { loadedSnapshot = try? await environment.getLibrarySnapshot.execute() }
        Bench.runLoop(for: 1)
        guard let librarySnapshot = loadedSnapshot else { fatalError("no library") }
        // No Dock icon, no menu bar, and the window can't take the focus.
        NSApplication.shared.setActivationPolicy(.prohibited)

        func printSelection() throws {
            print("\nSelecting: longest time the main thread is busy at once, in ms of CPU (5 runs each).\n")
            print("| Photos | Step | Median | Longest |")
            print("|---:|---|---:|---:|")
            for count in [10_000, 1_000_000] {
                try Bench(count: count, environment: environment, librarySnapshot: librarySnapshot)
                    .measureSelection()
            }
            try printLabels()
        }
        func printLabels() throws {
            print("\nA change to all photos of a folder, in ms (3 runs each), \(hasEventLog ? "with" : "without") the event log.\n")
            print("| Photos | Change | Median | Longest | Main thread busy at once (CPU) | Longest read of 40 photos meanwhile |")
            print("|---:|---|---:|---:|---:|---:|")
            guard let writer = base.catalogStore as? any CatalogWriter,
                  let root = try base.catalogStore.rootFolder() else { return }
            for count in [10_000, 100_000] {
                let found = try writer.upsertFolder(
                    volumeID: root.volumeID, parentID: root.id,
                    path: try RelativePath("Library/Photos \(count)"), foundBy: .indexJob)
                let folder = try writer.markFolderIndexed(folderID: found.id, checkedAt: 1_000)
                try Bench.measureLabels(count: count, in: folder, base, librarySnapshot)
            }
        }
        func printFilmstripDrag() throws {
            print("\nDragging the filmstrip's edge: time the main thread is busy for each step, in ms of CPU.\n")
            print("| Photos | Above it | Steps | Median | 95% | Longest |")
            print("|---:|---|---:|---:|---:|---:|")
            for count in [10_000, 1_000_000] {
                let bench = try Bench(count: count, environment: environment, librarySnapshot: librarySnapshot)
                for isLoupe in [false, true] {
                    try bench.measureFilmstripDrag(isLoupe: isLoupe)
                }
            }
        }
        func printNewThumbnails() throws {
            print("\nA screen of new thumbnails: time the main thread is busy until all are drawn, in ms of CPU,")
            print("and the memory in MB after 100 screens.\n")
            print("| Photos | In view | Altogether, median | Longest | At once, median | Longest | Thumbnails kept | Their pictures | Whole process |")
            print("|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
            try Bench(count: 200_000, environment: environment, librarySnapshot: librarySnapshot)
                .measureNewThumbnails(screens: 100)
        }
        if ProcessInfo.processInfo.environment["CHIDORI_THUMBNAILS_ONLY"] != nil {
            try printNewThumbnails()
            return
        }
        if ProcessInfo.processInfo.environment["CHIDORI_FILMSTRIP_ONLY"] != nil {
            try printFilmstripDrag()
            return
        }
        if ProcessInfo.processInfo.environment["CHIDORI_EVENT_LOG_ONLY"] != nil {
            try EventLogBench.run(in: directory.appendingPathComponent("log", isDirectory: true))
            return
        }
        if ProcessInfo.processInfo.environment["CHIDORI_LABELS_ONLY"] != nil {
            try printLabels()
            return
        }
        if ProcessInfo.processInfo.environment["CHIDORI_SELECTION_ONLY"] != nil {
            try printSelection()
            return
        }
        let counts = (ProcessInfo.processInfo.environment["CHIDORI_LOADED_ITEMS_COUNTS"] ?? "")
            .split(separator: ",").compactMap { Int($0) }.filter { $0 >= 20_000 }
        let benches = try (counts.isEmpty ? [200_000, 3_500_000] : counts).map {
            try Bench(count: $0, environment: environment, librarySnapshot: librarySnapshot)
        }
        #if DEBUG
        print("This is a debug build. Its times say nothing about the app; use `just bench-loaded-items`.\n")
        #endif
        let onlyRandomOrder = ProcessInfo.processInfo.environment["CHIDORI_RANDOM_ORDER_ONLY"] != nil
        if !onlyRandomOrder {
            print("Main thread, in ms.\n")
            print("| Photos | Loaded | Step | CPU median | CPU longest | Elapsed median | Elapsed longest |")
            print("|---:|---:|---|---:|---:|---:|---:|")
            for bench in benches {
                for limit in [5_000, 200_000] {
                    try bench.measureSteps(loaded: limit)
                }
                try bench.measurePagesWithSelection()
            }
        }
        print("\nRandom order: longest time the main thread is busy at once, in ms of CPU (5 runs each).\n")
        print("| Photos | Window | Step | Median | Longest | Until it is shown |")
        print("|---:|---|---|---:|---:|---:|")
        for bench in benches {
            try bench.measureRandomOrder()
        }
        guard !onlyRandomOrder else { return }
        try printSelection()
        try printFilmstripDrag()
        try printNewThumbnails()
        print("\nScrolling a screen at a time, CPU in ms per screen (median, longest):\n")
        print("| Photos | Scrolled to | 1st fifth | | 2nd | | 3rd | | 4th | | 5th | | Items kept | Thumbnails kept |")
        print("|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
        for bench in benches {
            try bench.measureScrolling(screens: 500)
        }
    }
}
#else
@main
struct LoadedItemsBench {
    static func main() {
        print("Run this benchmark with `just bench-loaded-items`.")
    }
}
#endif
