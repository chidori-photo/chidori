// Covers "Thumbnails go on loading during a refresh" in features/browsing/folder-refresh.feature,
// and "Thumbnails I scroll away from stop loading", "Thumbnails go on loading while I filter or
// open another folder" and "Thumbnails that are loaded ahead make room after a refresh" in
// features/thumbnails/thumbnail-app-integration.feature. Also "Indexing doesn't slip in while I
// scroll on" in features/indexing/making-way.feature.
import AppKit
import Foundation
import Synchronization
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriApp

private let names = (0..<100).map { String(format: "%03d.jpg", $0) }

/// A folder whose thumbnails never finish until the test lets them.
@MainActor
private struct SlowFolder {
    let folder: LargeFolder
    let generator = GatedThumbnailGenerator()

    var model: AppModel { folder.model }

    init(userWaits: UserWaits? = nil) async throws {
        folder = try await LargeFolder(
            names: names, travelNames: (0..<10).map { "t\($0).jpg" }, thumbnailGenerator: generator,
            userWaits: userWaits)
    }

    func remove() {
        generator.gate.open()
        folder.remove()
    }

    /// The requests that are running, by photo. A request that starts again has another number.
    var requests: [Int64: Int] { model.thumbnails.requests.running.mapValues(\.generation) }

    /// Passes changes on, as SwiftUI does, until these views wait for all thumbnails in view.
    func waitUntilLoading(in views: SmallGrid...) async {
        await waitUntil {
            views.forEach { $0.update() }
            return views.allSatisfy { view in
                !view.shownItemIDs.isEmpty && view.shownItemIDs.allSatisfy { requests[$0] != nil }
            }
        }
        await settle(views)
    }

    func settle(_ views: [SmallGrid]) async {
        await waitUntilMainThreadIsIdle()
        views.forEach { $0.update() }
        await waitUntilMainThreadIsIdle()
    }

    /// Refreshes the folder after these files were added to it.
    func refresh(adding added: [String], _ views: SmallGrid...) async throws {
        let listing = (names + added).sorted()
        folder.fileSystem.setListing(listing.map { LargeFolder.file($0) }, at: LargeFolder.photosPath)
        try await folder.refresh(.scheduled)
        #expect(model.folderContents?.snapshot.count == listing.count)
        await settle(views)
    }
}

@MainActor
@Test(arguments: [ThumbnailGridViewLayout.grid, .filmstrip], [[], ["0005.jpg"], ["0005.jpg", "0006.jpg", "0007.jpg"]])
func aRefreshDoesNotStartThumbnailsInViewAgain(layout: ThumbnailGridViewLayout, added: [String]) async throws {
    let slow = try await SlowFolder()
    defer { slow.remove() }
    let view = SmallGrid(model: slow.model, layout: layout)
    defer { view.coordinator.tearDown() }
    view.update()
    layout == .grid ? view.scroll(toOffset: 2_000) : view.scroll(toDistance: 2_000)
    await slow.waitUntilLoading(in: view)
    let shown = Set(view.shownItemIDs)
    let before = slow.requests
    #expect(Set(before.keys) == shown)

    try await slow.refresh(adding: added, view)
    // While a folder is being indexed, the next refresh comes soon.
    try await slow.refresh(adding: added + ["0008.jpg"], view)

    let stillShown = shown.intersection(view.shownItemIDs)
    #expect(stillShown.count > shown.count / 2)
    for id in stillShown {
        #expect(slow.requests[id] == before[id], "\(id)")
        #expect(slow.model.thumbnails[id] == .loading)
    }
    await slow.waitUntilLoading(in: view)
    #expect(Set(slow.requests.keys) == Set(view.shownItemIDs), "nothing out of view is loading")
}

/// The grid gives up the thumbnails out of view at once. But before it asks for those in view, the
/// details of their photos are read from the catalog, and then chidori looks into the cache. All
/// reads of an index job that were held up started in between.
@MainActor
@Test func noIndexReadStartsWhileOtherPhotosComeIntoView() async throws {
    let queue = DispatchQueue(label: "test.user-waits")
    let grace = Mutex<[@Sendable () -> Void]>([])
    let userWaits = UserWaits(queue: queue) { _ in } afterGracePeriod: { end in
        grace.withLock { $0.append(end) }
    }
    /// Lets each moment after the last wait pass that has begun so far.
    func passGracePeriod() {
        let ends = grace.withLock { ends in
            defer { ends = [] }
            return ends
        }
        ends.forEach { $0() }
        // What was to happen once nobody waits has happened by then.
        queue.sync {}
    }
    let slow = try await SlowFolder(userWaits: userWaits)
    defer { slow.remove() }
    let grid = SmallGrid(model: slow.model)
    defer { grid.coordinator.tearDown() }
    /// Returns once the thumbnail service has the requests for all photos in view.
    func waitUntilAsked() async {
        await slow.waitUntilLoading(in: grid)
        await waitUntil { slow.model.thumbnails.requests.running.values.allSatisfy { $0.sentModifiedAt != nil } }
        _ = await slow.folder.environment.thumbnailService.currentBudget
    }
    grid.update()
    await waitUntilAsked()
    try #require(userWaits.isWaiting)

    let started = OpenCounter()
    let indexing = NASReader(timeLimit: .never, makesWayFor: userWaits)
    let reads = (0..<4).map { _ in
        Task { try await indexing.read { started.increment() } }
    }
    await waitUntil { indexing.waitingCount == 4 }
    for (number, isAtEnd) in [true, false, true, false].enumerated() {
        let before = Set(grid.shownItemIDs)
        isAtEnd ? grid.scrollToEnd() : grid.scrollToStart()
        if number == 0 {
            // The view doesn't have the details of these photos yet, so nothing is asked for.
            await waitUntil { grace.withLock { !$0.isEmpty } }
            queue.sync {}
            #expect(userWaits.isWaiting)
            #expect(started.value == 0)
        }
        await waitUntilAsked()
        try #require(before.isDisjoint(with: grid.shownItemIDs))
        #expect(Set(slow.requests.keys) == Set(grid.shownItemIDs))
        passGracePeriod()
        #expect(userWaits.isWaiting)
        #expect(started.value == 0)
    }

    slow.generator.gate.open()
    await waitUntil { slow.requests.isEmpty }
    passGracePeriod()
    for read in reads { try await read.value }
    #expect(!userWaits.isWaiting)
}

@MainActor
@Test func aThumbnailLoadsUntilNoViewShowsThePhoto() async throws {
    let slow = try await SlowFolder()
    defer { slow.remove() }
    let grid = SmallGrid(model: slow.model)
    defer { grid.coordinator.tearDown() }
    grid.update()
    await slow.waitUntilLoading(in: grid)
    // The filmstrip appears while the thumbnails are loading already.
    let filmstrip = SmallGrid(model: slow.model, layout: .filmstrip)
    defer { filmstrip.coordinator.tearDown() }
    filmstrip.update()
    await slow.waitUntilLoading(in: grid, filmstrip)
    let inBoth = Set(grid.shownItemIDs).intersection(filmstrip.shownItemIDs)
    try #require(!inBoth.isEmpty)
    let before = slow.requests

    grid.scrollToEnd()
    await slow.settle([grid, filmstrip])
    #expect(inBoth.isDisjoint(with: grid.shownItemIDs))
    for id in inBoth {
        #expect(slow.requests[id] == before[id])
    }

    filmstrip.scroll(toDistance: 5_000)
    await slow.settle([grid, filmstrip])
    #expect(inBoth.isDisjoint(with: filmstrip.shownItemIDs))
    #expect(inBoth.isDisjoint(with: slow.requests.keys))
}

@MainActor
@Test func aThumbnailLoadedAheadStopsOnceARefreshMovesItAway() async throws {
    let slow = try await SlowFolder()
    defer { slow.remove() }
    let grid = SmallGrid(model: slow.model)
    defer { grid.coordinator.tearDown() }
    grid.update()
    await slow.waitUntilLoading(in: grid)
    let ids = try #require(slow.model.folderContents?.snapshot.itemIDs)
    let last = try #require(grid.shownItemIDs.compactMap { ids.firstIndex(of: $0) }.max())
    let near = ids[last + 1], far = ids[last + 2]
    slow.model.loadItemsIfNeeded(ids: [near, far])
    await waitUntil { slow.folder.item(near) != nil && slow.folder.item(far) != nil }
    grid.update()
    // What AppKit does before the user scrolls there.
    grid.coordinator.collectionView(
        grid.collectionView, prefetchItemsAt: [last + 1, last + 2].map { IndexPath(item: $0, section: 0) })
    await waitUntil { slow.requests[near] != nil && slow.requests[far] != nil }
    let before = slow.requests

    // They come right after `near`.
    let name = try #require(slow.folder.item(near)).displayName.dropLast(4)
    try await slow.refresh(adding: (10..<50).map { "\(name)a\($0).jpg" }, grid)
    let order = try #require(slow.model.folderContents?.snapshot.itemIDs)
    try #require(order.firstIndex(of: near) == last + 1 && order.firstIndex(of: far) == last + 42)
    #expect(slow.requests[near] == before[near])
    #expect(slow.requests[far] == nil)

    // AppKit doesn't know that it asked for it, so it never says that it isn't needed anymore.
    grid.scrollToEnd()
    await slow.settle([grid])
    #expect(slow.requests[near] == nil)
}

@MainActor
@Test func aThumbnailLoadedAheadStopsWhenAppKitSaysSo() async throws {
    let slow = try await SlowFolder()
    defer { slow.remove() }
    let grid = SmallGrid(model: slow.model)
    defer { grid.coordinator.tearDown() }
    grid.update()
    await slow.waitUntilLoading(in: grid)
    let ids = try #require(slow.model.folderContents?.snapshot.itemIDs)
    let index = try #require(grid.shownItemIDs.compactMap { ids.firstIndex(of: $0) }.max()) + 1
    slow.model.loadItemsIfNeeded(ids: [ids[index]])
    await waitUntil { slow.folder.item(ids[index]) != nil }
    let path = IndexPath(item: index, section: 0)
    grid.coordinator.collectionView(grid.collectionView, prefetchItemsAt: [path])
    await waitUntil { slow.requests[ids[index]] != nil }
    grid.coordinator.collectionView(grid.collectionView, cancelPrefetchingForItemsAt: [path])
    await slow.settle([grid])
    #expect(slow.requests[ids[index]] == nil)
    #expect(Set(slow.requests.keys) == Set(grid.shownItemIDs))
}

/// AppKit keeps the cells that it doesn't need anymore, to use them again.
@MainActor
@Test func thumbnailsWithoutRoomInASmallerWindowStop() async throws {
    let slow = try await SlowFolder()
    defer { slow.remove() }
    let grid = SmallGrid(model: slow.model)
    defer { grid.coordinator.tearDown() }
    grid.window.setContentSize(NSSize(width: 700, height: 300))
    grid.update()
    await slow.waitUntilLoading(in: grid)
    let before = grid.shownItemIDs.count
    grid.window.setContentSize(NSSize(width: 200, height: 300))
    grid.collectionView.layoutSubtreeIfNeeded()
    await slow.settle([grid])
    try #require(grid.shownItemIDs.count < before)
    #expect(Set(slow.requests.keys) == Set(grid.shownItemIDs))
}

/// AppKit asks to load a photo ahead right before it shows it.
@MainActor
@Test func aPhotoThatComesIntoViewIsMoreUrgentAndStopsWhenItLeaves() async throws {
    let slow = try await SlowFolder()
    defer { slow.remove() }
    let grid = SmallGrid(model: slow.model)
    defer { grid.coordinator.tearDown() }
    grid.update()
    await slow.waitUntilLoading(in: grid)
    let ids = try #require(slow.model.folderContents?.snapshot.itemIDs)
    let last = ids.count - 1
    slow.model.loadItemsIfNeeded(ids: [ids[last]])
    await waitUntil { slow.folder.item(ids[last]) != nil }
    func prefetchLast() {
        grid.coordinator.collectionView(
            grid.collectionView, prefetchItemsAt: [IndexPath(item: last, section: 0)])
    }
    prefetchLast()
    await waitUntil { slow.model.thumbnails.requests.running[ids[last]]?.priority == .prefetch }
    grid.scrollToEnd()
    await slow.settle([grid])
    try #require(grid.shownItemIDs.contains(ids[last]))
    #expect(slow.model.thumbnails.requests.running[ids[last]]?.priority == .visible)

    grid.scrollToStart()
    await slow.settle([grid])
    #expect(slow.requests[ids[last]] == nil)
    // It comes and goes before the view has asked for it.
    prefetchLast()
    grid.scrollToEnd()
    grid.scrollToStart()
    await slow.settle([grid])
    #expect(slow.requests[ids[last]] == nil)
}

/// The user chose this order, so there is no place to keep. But all photos are still in view.
@MainActor
@Test func anotherOrderDoesNotStartThumbnailsInViewAgain() async throws {
    let generator = GatedThumbnailGenerator()
    let folder = try await LargeFolder(names: ["a.jpg", "b.jpg"], thumbnailGenerator: generator)
    defer { folder.remove() }
    defer { generator.gate.open() }
    let grid = SmallGrid(model: folder.model)
    defer { grid.coordinator.tearDown() }
    grid.update()
    await waitUntil { folder.model.thumbnails.requests.running.count == 2 }
    let before = folder.model.thumbnails.requests.running.mapValues(\.generation)
    await folder.model.setFolderSortOrder(.random)
    // Outside a window, AppKit doesn't lay out the cells by itself. In one, it does so
    // whenever it likes, which is usually early enough.
    grid.window.contentView = nil
    grid.update(layingOut: false)
    try #require(grid.shownItemIDs.isEmpty)
    await waitUntilMainThreadIsIdle()
    grid.update()
    await waitUntilMainThreadIsIdle()
    #expect(folder.model.thumbnails.requests.running.mapValues(\.generation) == before)
}

/// The view asks a moment after AppKit does. Until then it can be gone.
@MainActor
@Test func aViewThatIsGoneLoadsNothing() async throws {
    let slow = try await SlowFolder()
    defer { slow.remove() }
    let loading = SmallGrid(model: slow.model)
    loading.update()
    await slow.waitUntilLoading(in: loading)
    loading.coordinator.tearDown()
    let starting = SmallGrid(model: slow.model)
    starting.update()
    starting.coordinator.tearDown()
    // AppKit can still lay out a view that SwiftUI is removing.
    await waitUntilMainThreadIsIdle()
    starting.scrollToEnd()
    starting.scrollToStart()
    await waitUntilMainThreadIsIdle()
    #expect(slow.requests.isEmpty)
}

/// The user filters, so there may be no place to keep. But some photos are still in view.
@MainActor
@Test func aFilterDoesNotStartThumbnailsInViewAgain() async throws {
    let slow = try await SlowFolder()
    defer { slow.remove() }
    let grid = SmallGrid(model: slow.model)
    let filmstrip = SmallGrid(model: slow.model, layout: .filmstrip)
    defer { [grid, filmstrip].forEach { $0.coordinator.tearDown() } }
    [grid, filmstrip].forEach { $0.update() }
    await slow.waitUntilLoading(in: grid, filmstrip)
    let before = slow.requests
    let hidden = try #require(grid.shownItemIDs.first)
    let catalog = slow.folder.environment.catalogStore
    slow.model.probeFilter { _, population in
        try Set(catalog.mediaItems(inFolder: #require(population.source.folderID)).map(\.id))
            .subtracting([hidden])
    }
    await slow.model.filter(labels: [nil])
    await slow.waitUntilLoading(in: grid, filmstrip)
    #expect(slow.requests[hidden] == nil)
    let stillShown = Set(before.keys).subtracting([hidden])
    #expect(stillShown.count > 1)
    for id in stillShown {
        #expect(slow.requests[id] == before[id])
    }
    #expect(Set(slow.requests.keys) == Set(grid.shownItemIDs + filmstrip.shownItemIDs))
}

/// The photos of the folder from before stay in view until the others are ready.
@MainActor
@Test func thumbnailsGoOnLoadingUntilAnotherFolderAppears() async throws {
    let slow = try await SlowFolder()
    defer { slow.remove() }
    let grid = SmallGrid(model: slow.model)
    let filmstrip = SmallGrid(model: slow.model, layout: .filmstrip)
    defer { [grid, filmstrip].forEach { $0.coordinator.tearDown() } }
    [grid, filmstrip].forEach { $0.update() }
    await slow.waitUntilLoading(in: grid, filmstrip)
    let before = slow.requests

    let gate = ReadGate()
    defer { gate.release() }
    slow.folder.pageProbe.afterNextItemIDsRead { gate.pass() }
    let opening = Task { await slow.model.selectFolder(slow.folder.travel.id) }
    await waitUntil { gate.didEnter }
    try #require(slow.model.isLeavingFolder)
    await slow.settle([grid, filmstrip])
    #expect(slow.requests == before)

    gate.release()
    await opening.value
    try #require(slow.model.folderContents?.folder?.id == slow.folder.travel.id)
    await slow.waitUntilLoading(in: grid, filmstrip)
    #expect(Set(slow.requests.keys).isDisjoint(with: before.keys))
    #expect(Set(slow.requests.keys) == Set(grid.shownItemIDs + filmstrip.shownItemIDs))
}
