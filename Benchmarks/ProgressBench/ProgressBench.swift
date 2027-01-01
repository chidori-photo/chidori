// Progress update benchmark (issues #107 and #123): does watching a running
// index job slow down the window, or the job itself?
//
// Run it with `just bench-progress`. Everything is synthetic: a temporary
// catalog with 60,000 made-up folders, and a file system and photo reader that
// only wait. No real catalog, NAS or settings are used.
//
// It measures the app's own model and folder tree, which are internal to
// ChidoriApp. `@testable import` makes them visible, but only if ChidoriApp was
// built with `-enable-testing`. Debug builds always are; for a release build,
// the recipe passes that flag together with PROGRESS_BENCH. Without them, for
// example in `just build-release`, only the stub at the end is compiled.
#if DEBUG || PROGRESS_BENCH
import AppKit
import SwiftUI
import ChidoriDomain
import ChidoriPersistence
import ChidoriServices
@testable import ChidoriApp

struct BenchError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// The acceptance criteria of the two issues.
enum Target {
    static let mainThreadBlock = 100.0
    static let poll = 50.0
    static let slowdown = 5.0
}

struct Options {
    /// Folders in the catalog, at least.
    let folders: Int
    /// How long the job runs while the main thread is watched.
    let watchSeconds: Int
    /// Runs with and without polling, each.
    let rounds: Int
    let foldersPerRound: Int

    static func fromEnvironment() -> Options {
        func number(_ name: String, default value: Int) -> Int {
            ProcessInfo.processInfo.environment[name].flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil } ?? value
        }
        return Options(
            folders: number("CHIDORI_PROGRESS_FOLDERS", default: 60_000),
            watchSeconds: number("CHIDORI_PROGRESS_SECONDS", default: 25),
            rounds: number("CHIDORI_PROGRESS_ROUNDS", default: 6),
            foldersPerRound: number("CHIDORI_PROGRESS_ROUND_FOLDERS", default: 30)
        )
    }
}

func milliseconds(_ duration: Duration) -> Double {
    let parts = duration.components
    return Double(parts.seconds) * 1e3 + Double(parts.attoseconds) / 1e15
}

func format(_ value: Double) -> String { String(format: "%.1f", value) }

func median(_ values: [Double]) -> Double {
    values.isEmpty ? 0 : values.sorted()[values.count / 2]
}

// MARK: - Synthetic library

let benchMountPath = "/Volumes/Bench"

/// Lists made-up folders after a delay, like a NAS that needs some time.
final class SyntheticFileSystem: FileSystem, @unchecked Sendable {
    private let lock = NSLock()
    private var listings: [String: [FileEntry]] = [:]
    private var listingDelay: TimeInterval = 0
    private var readDelay: TimeInterval = 0
    private var starts: [ContinuousClock.Instant] = []

    func add(_ entries: [FileEntry], to path: String) {
        lock.withLock { listings[path, default: []] += entries }
    }

    func setDelays(listing: TimeInterval, photo: TimeInterval) {
        lock.withLock {
            listingDelay = listing
            readDelay = photo
        }
    }

    var photoDelay: TimeInterval { lock.withLock { readDelay } }

    /// When each listing since the last call of this function started.
    func takeStarts() -> [ContinuousClock.Instant] {
        lock.withLock {
            defer { starts.removeAll() }
            return starts
        }
    }

    func listDirectory(atPath path: String) throws -> [FileEntry] {
        let (entries, wait) = lock.withLock {
            starts.append(.now)
            return (listings[path] ?? [], listingDelay)
        }
        Thread.sleep(forTimeInterval: wait)
        return entries
    }

    func entry(atPath path: String) throws -> FileEntry? {
        guard let kind = try entryKind(atPath: path) else {
            return nil
        }
        return FileEntry(name: String(path.split(separator: "/").last ?? ""), kind: kind)
    }

    func entryKind(atPath path: String) throws -> FileEntryKind? {
        lock.withLock { listings[path] == nil ? nil : .directory }
    }

    func openedEntry(atPath path: String, onVolumeAt mountPath: String) throws -> FileEntry? {
        try entry(atPath: path)
    }

    func folderModificationTime(atPath path: String) throws -> Int64? { nil }
}

struct SyntheticDecoder: ImageDecoder {
    let fileSystem: SyntheticFileSystem

    func photoMetadata(atPath path: String) throws -> PhotoMetadata {
        Thread.sleep(forTimeInterval: fileSystem.photoDelay)
        return try PhotoMetadata(captureDate: 100, width: 10, height: 20, orientation: .up)
    }

    func videoMetadata(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata {
        throw ImageDecodingError.unreadable
    }
}

struct SyntheticMount: VolumeMountResolver, VolumeConnection {
    func mountPath(for volume: Volume) -> String? { benchMountPath }
    func currentMount(of volume: Volume) -> VolumeMount? { VolumeMount(path: benchMountPath, sessionID: 1) }
    func readFirstBytes(atPath path: String) -> UncachedReadResult { .succeeded }
}

/// A catalog with groups of years of events, all known but not indexed.
struct SyntheticLibrary {
    let directory: URL
    let fileSystem = SyntheticFileSystem()
    /// Folders with photos and no subfolders.
    private(set) var eventIDs: [Int64] = []
    private(set) var folderCount = 0

    var catalogURL: URL { directory.appendingPathComponent("catalog.sqlite") }

    static let groups = 40
    static let years = 30
    static let photosPerEvent = 57

    init(folders: Int) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-progress-bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let catalog = try CatalogDatabase(path: catalogURL.path)
        guard let identity = VolumeIdentity(networkServer: "bench.invalid", share: "bench") else {
            throw BenchError("could not create the volume")
        }
        let root = try catalog.addRootFolder(
            AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
        )

        var paths: [NewFolderPath] = []
        func add(_ name: String, to parent: RelativePath) throws -> RelativePath {
            let path = try RelativePath("\(parent.displayPath)/\(name)")
            paths.append(NewFolderPath(path: path, parentPath: parent))
            fileSystem.add(
                [FileEntry(name: name, kind: .directory, modifiedAt: 1)],
                to: "\(benchMountPath)/\(parent.displayPath)"
            )
            return path
        }
        let photos = (0..<Self.photosPerEvent).map {
            FileEntry(name: "photo-\($0).jpg", kind: .regularFile, fileSize: 1, modifiedAt: 1)
        }
        let years = Self.groups * Self.years
        // Rounded up, so that there are never fewer folders than asked for.
        let events = max(1, (folders - Self.groups - years + years - 1) / years)
        for group in 0..<Self.groups {
            let groupPath = try add("Group \(group)", to: root.path)
            for year in 0..<Self.years {
                let yearPath = try add("Year \(year)", to: groupPath)
                for event in 0..<events {
                    let path = try add("Event \(event)", to: yearPath)
                    fileSystem.add(photos, to: "\(benchMountPath)/\(path.displayPath)")
                    // Only indexing finds this one. The last groups have none,
                    // so that `measureSlowdown` knows how many it indexes.
                    if event % 5 == 0, group < Self.groups * 3 / 4 {
                        fileSystem.add(
                            [FileEntry(name: "New", kind: .directory, modifiedAt: 1)],
                            to: "\(benchMountPath)/\(path.displayPath)"
                        )
                    }
                }
            }
        }
        // Adds all folders in one transaction. The job it also queues isn't
        // needed.
        _ = try catalog.registerSubtreeFoldersAndQueueScope(
            volumeID: root.volumeID,
            rootID: root.id,
            newFolders: paths,
            selectedPaths: [paths[0].path]
        )
        _ = try catalog.abandonActiveIndexJob()
        let all = try catalog.folders()
        folderCount = all.count
        eventIDs = all.filter { $0.displayName.hasPrefix("Event") }.map(\.id)
    }

    @MainActor
    func open() throws -> AppEnvironment {
        try AppEnvironment.open(
            databaseURL: catalogURL,
            fileSystem: fileSystem,
            decoder: SyntheticDecoder(fileSystem: fileSystem),
            mountResolver: SyntheticMount(),
            connection: SyntheticMount(),
            randomSeed: 107,
            thumbnailCacheDirectoryURL: directory.appendingPathComponent("Thumbnails", isDirectory: true)
        )
    }
}

// MARK: - Main thread

/// Measures how long the main thread takes to answer. A thread of its own asks
/// again every millisecond, so the slowest answer is about as long as the
/// longest piece of work that blocked the window.
final class MainThreadWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var isRunning = true
    private var delays: [Double] = []

    init() {
        Thread.detachNewThread { [self] in
            let answered = DispatchSemaphore(value: 0)
            while lock.withLock({ isRunning }) {
                let start = ContinuousClock.now
                DispatchQueue.main.async { answered.signal() }
                answered.wait()
                let delay = milliseconds(ContinuousClock.now - start)
                lock.withLock { delays.append(delay) }
                Thread.sleep(forTimeInterval: 0.001)
            }
        }
    }

    /// Ends the watch and returns the slowest answers, longest first.
    func stop() -> [Double] {
        lock.withLock {
            isRunning = false
            return delays.sorted(by: >)
        }
    }
}

/// Shows a view in a window far outside every screen, because SwiftUI doesn't
/// update a view without one.
@MainActor
func makeWindow(_ view: NSView) -> NSWindow {
    let window = NSWindow(
        contentRect: NSRect(x: -20_000, y: -20_000, width: 320, height: 900),
        styleMask: .borderless,
        backing: .buffered,
        defer: false
    )
    window.isReleasedWhenClosed = false
    window.contentView = view
    window.orderFrontRegardless()
    window.layoutIfNeeded()
    return window
}

@MainActor
func findOutline(in view: NSView?) -> NSOutlineView? {
    guard let view else { return nil }
    if let outline = view as? NSOutlineView { return outline }
    for subview in view.subviews {
        if let outline = findOutline(in: subview) { return outline }
    }
    return nil
}

@MainActor
func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(60)
    while !condition() {
        guard ContinuousClock.now < deadline else { throw BenchError("timed out: \(what)") }
        try await Task.sleep(for: .milliseconds(5))
    }
}

/// Indexes everything in a window that shows the folder tree, much faster than
/// from a NAS, so that every update of the tree has many changed folders.
@MainActor
func measureWindow(_ options: Options, expandsAll: Bool) async throws -> Double {
    let library = try SyntheticLibrary(folders: options.folders)
    defer { try? FileManager.default.removeItem(at: library.directory) }
    library.fileSystem.setDelays(listing: 0.002, photo: 0)
    let environment = try library.open()
    let model = AppModel(openEnvironment: { environment }, scheduledRescansEnabled: false)
    await model.start()
    let window = makeWindow(NSHostingView(rootView: LibraryFolderListView(model: model)))
    defer { window.close() }
    try await waitUntil("the folder tree appears") { findOutline(in: window.contentView) != nil }
    guard let outline = findOutline(in: window.contentView) else { throw BenchError("no folder tree") }
    if expandsAll {
        outline.expandItem(nil, expandChildren: true)
        // To the app, this looks as if the user had expanded every group, so it
        // lists them. That isn't part of indexing.
        try await waitUntil("the groups are listed") {
            model.folderRows.allSatisfy { $0.depth != 1 || $0.folder.subfoldersKnown }
        }
        try await Task.sleep(for: .seconds(2))
    }
    let rowsBefore = outline.numberOfRows
    let foldersBefore = model.folderRows.count
    var lists = 0
    var lastRows = model.folderNodes

    let watch = MainThreadWatch()
    let job = Task { await model.indexEverything() }
    let end = ContinuousClock.now + .seconds(options.watchSeconds)
    while ContinuousClock.now < end {
        try await Task.sleep(for: .milliseconds(50))
        // The nodes are equal at once while they share their storage.
        if model.folderNodes.withUnsafeBufferPointer({ $0.baseAddress })
            != lastRows.withUnsafeBufferPointer({ $0.baseAddress }) {
            lists += 1
            lastRows = model.folderNodes
        }
    }
    model.cancelIndexing()
    await job.value
    try await Task.sleep(for: .milliseconds(500))
    let delays = watch.stop()
    if let error = model.indexingError { throw BenchError("indexing stopped: \(error)") }
    let indexed = model.folderRows.count { $0.folder.indexState == .indexed }
    let found = model.folderRows.count - foldersBefore
    guard indexed > 0, found > 0, lists > 1 else { throw BenchError("the folder tree didn't update") }
    // Every known folder must also have reached the tree itself.
    outline.expandItem(nil, expandChildren: true)
    let shown = outline.numberOfRows
    guard shown == model.folderRows.count else {
        throw BenchError("the tree shows \(shown) of \(model.folderRows.count) folders")
    }
    print("  \(expandsAll ? "everything expanded" : "root folder expanded"):"
        + " longest \(delays.prefix(3).map(format).joined(separator: ", ")) ms;"
        + " \(rowsBefore) rows, \(indexed) folders indexed, \(found) found, \(lists) tree updates")
    return delays.first ?? 0
}

// MARK: - Single tree updates

typealias Node = OutlineNodeSnapshot<Int64>

extension OutlineNodeSnapshot where ID == Int64 {
    /// The same node with changed children, or another mark. What doesn't change
    /// is shared with the old tree, as in `makeTree(from:reusing:)`.
    func with(mark: OutlineMark? = nil, children: [Node]? = nil) -> Node {
        Node(
            id: id,
            title: title,
            mark: mark ?? self.mark,
            detail: detail,
            mayHaveChildren: mayHaveChildren,
            children: children ?? self.children
        )
    }

    /// The tree with every node replaced, children first.
    func mapped(_ change: (Node) -> Node) -> Node {
        let newChildren = children.map { $0.mapped(change) }
        return change(newChildren == children ? self : with(children: newChildren))
    }
}

/// Times single updates of the tree, including the layout they cause.
@MainActor
func measureTreeUpdates(_ nodes: [Node], expandsAll: Bool) throws {
    guard let root = nodes.first, let group = root.children.first, let year = group.children.first else {
        throw BenchError("the tree is too small")
    }
    var nextID: Int64 = 10_000_000
    func newFolders(_ count: Int) -> [Node] {
        (0..<count).map { index in
            nextID += 1
            return Node(id: nextID, title: "New \(index)", mark: FolderMark.indexing.outlineMark, detail: nil, children: [])
        }
    }
    func adding(_ count: Int, to id: Int64) -> Node {
        root.mapped { $0.id == id ? $0.with(children: newFolders(count) + $0.children) : $0 }
    }
    let changed = FolderMark.needsALook(.mayHaveChanged).outlineMark
    let updates: [(String, Node)] = [
        ("one folder changed", root.mapped { $0.id == year.id ? $0.with(mark: changed) : $0 }),
        ("all folders changed", root.mapped { $0.with(mark: changed) }),
        ("10 folders added to one", adding(10, to: year.id)),
        ("10,000 folders added to one", adding(10_000, to: year.id)),
        ("1,200 folders added to 1,200", root.mapped {
            $0.title.hasPrefix("Year") ? $0.with(children: newFolders(1) + $0.children) : $0
        }),
        ("one folder with subfolders removed", root.with(children: Array(root.children.dropFirst()))),
        ("folders in another order (reload)", root.with(children: root.children.reversed())),
    ]
    for (name, update) in updates {
        var times: [Double] = []
        for _ in 0..<3 {
            let controller = OutlineTreeController<Int64>()
            let window = makeWindow(controller.scrollView)
            controller.setNodes([root])
            controller.setExpanded(true, for: group.id)
            controller.setExpanded(true, for: year.id)
            if expandsAll {
                controller.outlineView.expandItem(nil, expandChildren: true)
            }
            window.layoutIfNeeded()
            let start = ContinuousClock.now
            controller.setNodes([update])
            window.layoutIfNeeded()
            times.append(milliseconds(ContinuousClock.now - start))
            window.close()
        }
        print("  \(name): \(format(median(times))) ms")
    }
}

// MARK: - Polling

/// Times a poll that finds no changes, and reading the whole folder list.
@MainActor
func measurePolls(_ library: SyntheticLibrary) async throws -> Double {
    let environment = try library.open()
    // The poll must find a job. It is never started.
    _ = try environment.chooseIndexScope.execute(.folders([library.eventIDs[0]]))
    let model = AppModel(openEnvironment: { environment }, scheduledRescansEnabled: false)
    await model.start()

    func times(_ count: Int, _ load: () async -> Void) async -> [Double] {
        var result: [Double] = []
        for _ in 0..<count {
            let start = ContinuousClock.now
            await load()
            result.append(milliseconds(ContinuousClock.now - start))
        }
        return result
    }
    let polls = await times(100) { await model.loadLibrary(using: environment) }
    let lists = await times(5) { await model.loadLibrary(using: environment, refreshing: .folderList) }
    guard model.currentSnapshot?.coverage?.activeJob != nil else {
        throw BenchError("the poll found no job")
    }
    _ = try await environment.indexer.abandonJob()
    print("  poll without changes: median \(format(median(polls))) ms, slowest \(format(polls.max() ?? 0)) ms")
    print("  poll that reads the folder list: median \(format(median(lists))) ms")
    return polls.max() ?? 0
}

/// Indexes some folders at about the speed of a real NAS, with and without
/// polling in turn, and returns how much longer a folder takes with it.
@MainActor
func measureSlowdown(_ library: SyntheticLibrary, options: Options) async throws -> Double {
    // 57 photos with 16 reads at once take four times 50 ms.
    library.fileSystem.setDelays(listing: 0.2, photo: 0.05)
    let environment = try library.open()
    // From the end, where indexing finds no new subfolders.
    var remaining = library.eventIDs
    var perFolder: [Bool: [Double]] = [:]
    for round in 0..<(options.rounds * 2) {
        // In the order with, without, without, with, so that neither always
        // comes first.
        let polls = round % 4 == 0 || round % 4 == 3
        let ids = Array(remaining.suffix(options.foldersPerRound))
        remaining.removeLast(ids.count)
        guard ids.count == options.foldersPerRound else { throw BenchError("too few folders") }
        _ = try environment.chooseIndexScope.execute(.folders(ids))
        let model = polls
            ? AppModel(openEnvironment: { environment }, scheduledRescansEnabled: false)
            : AppModel(
                openEnvironment: { environment },
                pollInterval: .seconds(3_600),
                scheduledRescansEnabled: false
            )
        await model.start()
        _ = library.fileSystem.takeStarts()
        await model.resumeIndexing()
        if let error = model.indexingError { throw BenchError("indexing stopped: \(error)") }
        let starts = library.fileSystem.takeStarts()
        guard starts.count == ids.count, let first = starts.first, let last = starts.last else {
            throw BenchError("not every folder was indexed")
        }
        perFolder[polls, default: []].append(milliseconds(last - first) / Double(starts.count - 1))
    }
    let without = perFolder[false] ?? []
    let with = perFolder[true] ?? []
    func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(max(values.count, 1)) }
    let slowdown = (mean(with) / mean(without) - 1) * 100
    print("  without polling: \(format(mean(without))) ms per folder (\(without.map(format).joined(separator: ", ")))")
    print("  with polling: \(format(mean(with))) ms per folder (\(with.map(format).joined(separator: ", ")))")
    print("  slowdown: \(String(format: "%.2f", slowdown))%")
    return slowdown
}

// MARK: - Run

@MainActor
func run() async throws -> Bool {
    let options = Options.fromEnvironment()
    #if DEBUG
    print("This is a debug build, which is much slower. Use `just bench-progress`.")
    #endif
    let library = try SyntheticLibrary(folders: options.folders)
    defer { try? FileManager.default.removeItem(at: library.directory) }
    print("Catalog: \(library.folderCount) folders")

    print("Polls")
    let poll = try await measurePolls(library)

    let environment = try library.open()
    let nodes = FolderList(rows: try environment.getLibraryFolders.execute()).nodes
    for expandsAll in [false, true] {
        print("Single tree updates, \(expandsAll ? "everything" : "one branch") expanded")
        try measureTreeUpdates(nodes, expandsAll: expandsAll)
    }

    print("Index run")
    let slowdown = try await measureSlowdown(library, options: options)

    print("Main thread blocked while indexing")
    var blocked = 0.0
    for expandsAll in [false, true] {
        blocked = max(blocked, try await measureWindow(options, expandsAll: expandsAll))
    }

    func check(_ name: String, _ value: Double, below target: Double, unit: String) -> Bool {
        let passed = value < target
        print("\(passed ? "PASS" : "FAIL") \(name): \(format(value)) \(unit) (target below \(format(target)))")
        return passed
    }
    return [
        check("longest main thread block", blocked, below: Target.mainThreadBlock, unit: "ms"),
        check("slowest poll without changes", poll, below: Target.poll, unit: "ms"),
        check("indexing slowed down by polling", slowdown, below: Target.slowdown, unit: "%"),
    ].allSatisfy { $0 }
}

@main
enum ProgressBench {
    @MainActor
    static func main() {
        // Shows neither a Dock icon nor a menu bar.
        NSApplication.shared.setActivationPolicy(.accessory)
        Task {
            do {
                exit(try await run() ? 0 : 1)
            } catch {
                print("Benchmark failed: \(error)")
                exit(2)
            }
        }
        // Runs the event loop that AppKit and SwiftUI need, and never returns.
        NSApplication.shared.run()
    }
}
#else
@main
enum ProgressBench {
    static func main() {
        print("Run this benchmark with `just bench-progress`.")
    }
}
#endif
