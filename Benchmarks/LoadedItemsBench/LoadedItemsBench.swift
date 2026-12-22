// Loaded items benchmark (#137): how long is the main thread busy while the user
// scrolls through a very large folder and it is refreshed?
//
// It shows the app's own folder view, with grid and filmstrip, in a window far
// off the screen. All photos are made up, and the catalog and thumbnail cache are
// in a temporary directory, so nothing reads the real ones or the NAS.
//
// Set CHIDORI_LOADED_ITEMS_COUNTS to other numbers of photos in the folder,
// separated by commas.
//
// `@testable import` reaches the app's internal types. A release build only
// allows that with `-enable-testing`, which `just bench-loaded-items` passes
// together with CHIDORI_BENCH. Debug builds always allow it. In any other release
// build this file is an empty program, so `just build-release` still works.
#if DEBUG || CHIDORI_BENCH
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Makes up the details of any photo from its ID.
struct MadeUpCatalog: CatalogStore {
    func mediaItems(ids: [Int64]) throws -> [MediaItem] {
        try ids.map { try Self.item($0) }
    }

    static func item(_ id: Int64, label: ChidoriDomain.Label? = nil) throws -> MediaItem {
        guard let randomKey = RandomKey(id) else { throw CatalogError.invalidMediaItem }
        return try MediaItem(
            id: id,
            volumeID: 1,
            folderID: 1,
            kind: .photo,
            path: try RelativePath("Library/IMG_\(id).jpg"),
            randomKey: randomKey,
            metadata: .photo(try PhotoMetadata(captureDate: id, width: 6_000, height: 4_000, orientation: .up)),
            fileSize: 5_000_000 + id,
            modifiedAt: 1_000,
            dateAdded: 1_000,
            contentFingerprint: nil,
            colorLabel: label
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

    func thumbnailJPEG(atPath path: String, kind: MediaKind, spec: ThumbnailSpec) async throws -> Data { jpeg }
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
        folder = Folder(id: 1, volumeID: 1, parentID: nil, path: try RelativePath("Library"), indexState: .indexed)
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
        let environment = environment
        let model = AppModel(
            openEnvironment: { environment },
            scheduledRescansEnabled: false,
            loadedItemLimit: limit
        )
        model.environment = environment
        model.selectedFolderID = 1
        try show(in: model)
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
                        folderID: 1,
                        snapshot: snapshot,
                        snapshotRevision: model.folderSnapshotRevision,
                        loadedItems: loadedItems,
                        selectedItemID: model.selectedItemID,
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
        print("| \(count) | \(shown) | " + parts.map(\.cpuRow).joined(separator: "| ") + "| \(model.folderContents?.loadedItems.count ?? 0) | \(model.thumbnailRecency.count) |")
    }
}

@main
struct LoadedItemsBench {
    @MainActor
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-bench-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let base = try AppEnvironment.open(
            databaseURL: directory.appendingPathComponent("catalog.sqlite"),
            mountResolver: MadeUpVolume(),
            thumbnailGenerator: try MadeUpThumbnails(),
            thumbnailCacheDirectoryURL: directory.appendingPathComponent("thumbnails")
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
            getFolderContents: base.getFolderContents,
            getFolderContentsPage: base.getFolderContentsPage,
            getMediaItems: GetMediaItems(store: MadeUpCatalog()),
            setFolderColorLabel: base.setFolderColorLabel,
            setMediaItemColorLabels: base.setMediaItemColorLabels,
            reshuffleFolderOrder: base.reshuffleFolderOrder,
            resolveMediaItemAction: base.resolveMediaItemAction,
            mediaItemActionPerformer: base.mediaItemActionPerformer,
            indexer: base.indexer,
            thumbnailService: base.thumbnailService,
            thumbnailRequestBuilder: base.thumbnailRequestBuilder
        )
        var loadedSnapshot: LibrarySnapshot?
        Task { loadedSnapshot = try? await environment.getLibrarySnapshot.execute() }
        Bench.runLoop(for: 1)
        guard let librarySnapshot = loadedSnapshot else { fatalError("no library") }
        // No Dock icon, no menu bar, and the window can't take the focus.
        NSApplication.shared.setActivationPolicy(.prohibited)

        let counts = (ProcessInfo.processInfo.environment["CHIDORI_LOADED_ITEMS_COUNTS"] ?? "")
            .split(separator: ",").compactMap { Int($0) }.filter { $0 >= 20_000 }
        let benches = try (counts.isEmpty ? [200_000, 3_500_000] : counts).map {
            try Bench(count: $0, environment: environment, librarySnapshot: librarySnapshot)
        }
        #if DEBUG
        print("This is a debug build. Its times say nothing about the app; use `just bench-loaded-items`.\n")
        #endif
        print("Main thread, in ms.\n")
        print("| Photos | Loaded | Step | CPU median | CPU longest | Elapsed median | Elapsed longest |")
        print("|---:|---:|---|---:|---:|---:|---:|")
        for bench in benches {
            for limit in [5_000, 200_000] {
                try bench.measureSteps(loaded: limit)
            }
        }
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
