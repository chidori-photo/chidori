// Covers features/browsing/large-folders.feature.
import AppKit
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let hundredNames = (0..<100).map { String(format: "%03d.jpg", $0) }

@MainActor
@Test func scrollingFarAwayAndBackShowsTheChangedFileAndLabel() async throws {
    let folder = try await LargeFolder(names: hundredNames, loadedItemLimit: 20)
    defer { folder.remove() }
    let grid = SmallGrid(model: folder.model)
    defer { grid.coordinator.tearDown() }
    let ids = try #require(folder.model.folderContents?.snapshot.itemIDs)
    let (changed, labeled) = (ids[0], ids[1])
    await waitUntil {
        grid.update()
        return folder.showsDetailsAndThumbnails(of: [changed, labeled])
    }
    let oldThumbnail = try #require(folder.thumbnail(of: changed))
    grid.scrollToEnd()
    folder.model.loadItemsIfNeeded(ids: ids)
    await waitUntil { folder.item(ids[99]) != nil }

    // The catalog changes, but the browser isn't refreshed: without a refresh,
    // only photos that were released from memory are read again.
    folder.fileSystem.setListing(
        hundredNames.map { LargeFolder.file($0, modifiedAt: $0 == "000.jpg" ? 2_000 : 1_000) },
        at: LargeFolder.photosPath
    )
    _ = try await folder.environment.indexer.rescanFolder(folder.photos.id, policy: .folderOpen)
    _ = try folder.environment.setMediaItemColorLabels.execute(ids: [labeled], label: .green)
    grid.update()
    grid.scrollToStart()
    await waitUntil {
        grid.update()
        return folder.item(changed)?.modifiedAt == 2_000
            && folder.item(labeled)?.colorLabel == .green
            && folder.showsDetailsAndThumbnails(of: [changed, labeled])
    }

    #expect(folder.item(changed)?.modifiedAt == 2_000)
    #expect(folder.item(labeled)?.colorLabel == .green)
    #expect(folder.thumbnail(of: changed) != nil)
    #expect(folder.thumbnail(of: changed) != oldThumbnail)
}

@MainActor
@Test func selectedPhotoKeepsItsDetailsWhileOutOfView() async throws {
    let folder = try await LargeFolder(names: hundredNames, loadedItemLimit: 10)
    defer { folder.remove() }
    let grid = SmallGrid(model: folder.model)
    defer { grid.coordinator.tearDown() }
    grid.update()
    let ids = try #require(folder.model.folderContents?.snapshot.itemIDs)
    folder.model.selectItem(ids[0])
    grid.update()
    grid.scrollToEnd()
    for start in stride(from: 0, to: ids.count, by: 20) {
        folder.model.loadItemsIfNeeded(ids: Array(ids[start..<start + 20]))
        await waitUntil { folder.model.pendingItemLoads.isEmpty && folder.model.queuedItemLoadIDs.isEmpty }
    }
    #expect(folder.item(ids[50]) == nil)

    #expect(folder.model.selectedItemID == ids[0])
    #expect(folder.item(ids[0])?.displayName == "000.jpg")
    #expect(folder.model.canPerformMediaItemAction(.quickLook))
    await folder.model.setSelectedItemLabel(.red)
    #expect(folder.item(ids[0])?.colorLabel == .red)
}

@MainActor
@Test func photosInViewStayCompleteWithALimitBelowTheirNumber() async throws {
    let folder = try await LargeFolder(names: hundredNames, loadedItemLimit: 1, thumbnailLimit: 1)
    defer { folder.remove() }
    let grid = SmallGrid(model: folder.model)
    defer { grid.coordinator.tearDown() }
    let filmstrip = SmallGrid(model: folder.model, layout: .filmstrip)
    defer { filmstrip.coordinator.tearDown() }
    // The filmstrip stays at the start, so the views show different photos.
    grid.update()
    filmstrip.update()
    grid.scrollToEnd()
    let shown = grid.shownItemIDs + filmstrip.shownItemIDs
    #expect(Set(shown).count > 4)
    #expect(Set(grid.shownItemIDs).isDisjoint(with: filmstrip.shownItemIDs))
    await waitUntil {
        grid.update()
        filmstrip.update()
        return folder.showsDetailsAndThumbnails(of: shown)
    }
    #expect(folder.showsDetailsAndThumbnails(of: shown))

    folder.probe.resetItemReads()
    let thumbnailRequests = folder.model.nextThumbnailGeneration
    for round in 1...5 {
        // Loading another photo gives the cells time to ask for something, and
        // makes chidori look for photos to release.
        let other = try #require(folder.model.folderContents?.snapshot.itemIDs[30 + round])
        folder.model.loadItemsIfNeeded(ids: [other])
        await waitUntil { folder.probe.readItemIDs.contains(other) && folder.model.pendingItemLoads.isEmpty }
        grid.update()
        filmstrip.update()
        #expect(folder.showsDetailsAndThumbnails(of: shown))
    }
    #expect(folder.probe.itemReadCount == 5)
    #expect(folder.probe.readItemIDs.isDisjoint(with: shown))
    #expect(folder.model.nextThumbnailGeneration == thumbnailRequests)
}

@MainActor
@Test func thumbnailsLookedAtLastStayLongest() async throws {
    let folder = try await LargeFolder(names: hundredNames, thumbnailLimit: 10)
    defer { folder.remove() }
    let grid = SmallGrid(model: folder.model)
    defer { grid.coordinator.tearDown() }
    /// Scrolls to a row and returns the photos there once they have thumbnails.
    func look(atRow row: Int) async -> [Int64] {
        grid.update()
        grid.scroll(toOffset: CGFloat(row) * 208)
        await waitUntil {
            grid.update()
            return folder.showsDetailsAndThumbnails(of: grid.shownItemIDs)
        }
        return grid.shownItemIDs
    }
    let first = await look(atRow: 0)
    let second = await look(atRow: 10)
    #expect(first.count + second.count <= 10)
    #expect(await look(atRow: 0).sorted() == first.sorted())
    let third = await look(atRow: 20)
    #expect(first.count + second.count + third.count > 10)

    #expect(folder.showsDetailsAndThumbnails(of: third))
    #expect(folder.showsDetailsAndThumbnails(of: first))
    #expect(second.contains { folder.thumbnail(of: $0) == nil })
}

@MainActor
@Test func thumbnailRequestedBeforeAChangeIsOneOfTheNewFile() async throws {
    let generator = GatedThumbnailGenerator()
    let folder = try await LargeFolder(names: ["a.jpg"], thumbnailGenerator: generator)
    defer { folder.remove() }
    defer { generator.gate.open() }
    let grid = SmallGrid(model: folder.model)
    defer { grid.coordinator.tearDown() }
    let old = try #require(folder.item(named: "a.jpg"))
    folder.fileSystem.setListing(
        [LargeFolder.file("a.jpg", modifiedAt: 2_000)],
        at: LargeFolder.photosPath
    )
    _ = try await folder.environment.indexer.rescanFolder(folder.photos.id, policy: .folderOpen)
    let new = try #require(try folder.environment.getMediaItems.execute(ids: [old.id]).first)

    // The cell asks for a thumbnail on the main actor's next turn. By then, the
    // new details have arrived.
    grid.update()
    folder.model.showReadItems([new])
    await waitUntil { folder.model.thumbnailRequests[old.id] != nil }

    #expect(folder.model.thumbnailRequests[old.id]?.modifiedAt == 2_000)
}

@MainActor
@Test func photoKeepsItsDetailsUntilItsThumbnailArrives() async throws {
    let generator = GatedThumbnailGenerator()
    let folder = try await LargeFolder(
        names: hundredNames,
        thumbnailGenerator: generator,
        loadedItemLimit: 1
    )
    defer { folder.remove() }
    defer { generator.gate.open() }
    // The first photo is about to come into view, so it is loaded ahead.
    let ids = try #require(folder.model.folderContents?.snapshot.itemIDs)
    folder.model.loadItemsIfNeeded(ids: [ids[0]])
    await waitUntil { folder.item(ids[0]) != nil }
    folder.model.requestThumbnail(for: try #require(folder.item(ids[0])), priority: .prefetch)
    folder.model.loadItemsIfNeeded(ids: Array(ids[10..<20]))
    await waitUntil { folder.probe.readItemIDs.contains(ids[10]) && folder.model.pendingItemLoads.isEmpty }

    #expect(folder.item(ids[0]) != nil)
    generator.gate.open()
    await waitUntil { folder.thumbnail(of: ids[0]) != nil }
    #expect(folder.thumbnail(of: ids[0]) != nil)
}

/// The view that shows the thumbnail or placeholder of a cell.
@MainActor
private func imageView(of cell: ThumbnailCollectionItem) -> NSImageView? {
    cell.view.subviews.lazy.compactMap { $0 as? NSImageView }.first
}

/// How light the placeholder symbol is drawn, from 0 (black) to 1 (white), or
/// nil if nothing is drawn.
@MainActor
private func brightnessOfSymbol(in cell: ThumbnailCollectionItem) throws -> CGFloat? {
    let view = try #require(imageView(of: cell))
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    var mostOpaque: NSColor?
    for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
            if let color = bitmap.colorAt(x: x, y: y),
               color.alphaComponent > max(0.4, mostOpaque?.alphaComponent ?? 0) {
                mostOpaque = color
            }
        }
    }
    return mostOpaque?.usingColorSpace(.deviceRGB)?.brightnessComponent
}

@MainActor
@Test func placeholdersAreDrawnOnceAndStayVisibleInEveryAppearance() throws {
    let cells = [ThumbnailCollectionItem(), ThumbnailCollectionItem()]
    for cell in cells {
        _ = cell.view
        cell.configurePlaceholder(itemID: 1, thumbnailSide: 96)
        cell.view.frame = NSRect(x: 0, y: 0, width: 104, height: 134)
        cell.view.layoutSubtreeIfNeeded()
    }
    let symbol = try #require(imageView(of: cells[0])?.image)
    #expect(imageView(of: cells[1])?.image === symbol)

    for name in [
        NSAppearance.Name.aqua, .darkAqua,
        .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
    ] {
        for side in [96.0, 320.0] {
            let cell = cells[0]
            cell.view.appearance = NSAppearance(named: name)
            cell.configurePlaceholder(itemID: 2, thumbnailSide: side)
            cell.view.frame = NSRect(x: 0, y: 0, width: side + 8, height: side + 38)
            cell.view.layoutSubtreeIfNeeded()
            #expect(imageView(of: cell)?.image === symbol)
            let brightness = try #require(try brightnessOfSymbol(in: cell))
            let isDark = [.darkAqua, .accessibilityHighContrastDarkAqua].contains(name)
            #expect(isDark ? brightness > 0.6 : brightness < 0.4)
        }
    }
}
