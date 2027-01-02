// Covers features/thumbnails/thumbnails-after-an-outage.feature.
import AppKit
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

/// An open folder with 100 photos in a grid, on a NAS that can go away.
@MainActor
private struct OutageFolder {
    let nas = UnsteadyNAS()
    let monitor = FakeVolumeMonitor()
    let pauses = ManualPauses()
    let directory: URL
    let model: AppModel
    let grid: SmallGrid

    init(failing errors: [String: ImageDecodingError] = [:]) async throws {
        for (name, error) in errors {
            nas.fail(name, with: error)
        }
        directory = try makeTemporaryDirectory()
        let names = (0..<100).map { String(format: "%03d.jpg", $0) }
        let environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: FakeFileSystem(["/Volumes/Test/Library": names.map { LargeFolder.file($0) }]),
            mountResolver: nas.mountResolver,
            connection: nas,
            volumeMonitor: monitor,
            thumbnailGenerator: nas
        )
        try addLibraryRoot(to: environment)
        _ = try environment.chooseIndexScope.execute(.everything)
        _ = try await environment.indexer.runNextJob()
        let pauses = pauses
        model = AppModel(
            openEnvironment: { environment }, scheduledRescansEnabled: false,
            pauseBetweenConnectionChecks: { try await pauses.pause(for: $0) })
        await model.start()
        grid = SmallGrid(model: model)
        grid.update()
    }

    func remove() {
        grid.coordinator.tearDown()
        try? FileManager.default.removeItem(at: directory)
    }

    var availability: VolumeAvailability? { model.currentSnapshot?.volumeStatus?.availability }

    func isLoaded(_ id: Int64) -> Bool {
        if case .loaded? = model.thumbnails[id] { true } else { false }
    }

    func name(_ id: Int64) -> String? { model.folderContents?.loadedItems[id]?.displayName }

    /// Passes changes on, as SwiftUI does, until every photo in view meets the condition.
    func waitUntilShown(_ condition: @escaping @MainActor (Int64) -> Bool) async {
        await waitUntil {
            grid.update()
            return !grid.shownItemIDs.isEmpty && grid.shownItemIDs.allSatisfy(condition)
        }
    }

    /// Waits until chidori has made up for the outage, and then for the thumbnails in view.
    func waitUntilRecovered() async {
        // There is no check while the volume is away, so the window has to show it first.
        await waitUntil { availability == .available && model.recovery == nil }
        await waitUntilShownSettled()
    }

    func waitUntilShownSettled() async {
        await waitUntilShown { isLoaded($0) || model.thumbnails[$0] == .unavailable }
    }

    var showsAllThumbnails: Bool { grid.shownItemIDs.allSatisfy(isLoaded) }

    func waitUntilShownFailed() async {
        await waitUntilShown { model.thumbnails[$0] == .unavailable }
    }

    func unmount() async {
        nas.setMounted(false)
        monitor.reportChange()
        await waitUntil { availability == .unavailable }
    }

    func mount() {
        nas.setMounted(true)
        monitor.reportChange()
    }
}

@MainActor
@Suite(.timeLimit(.minutes(10)))
struct ThumbnailsAfterOutageTests {
    @Test func failedThumbnailsLoadOnceTheVolumeIsBack() async throws {
        let folder = try await OutageFolder()
        defer { folder.remove() }
        let model = folder.model, grid = folder.grid
        await folder.waitUntilShown { folder.isLoaded($0) }
        let fine = grid.shownItemIDs
        model.selectItem(fine[0])
        // Before scrolling, because the grid goes to a photo that was just selected.
        grid.update()

        await folder.unmount()
        grid.scroll(toOffset: 2_000)
        await folder.waitUntilShownFailed()
        let outOfView = grid.shownItemIDs
        grid.scroll(toOffset: 6_000)
        await folder.waitUntilShownFailed()
        let inView = grid.shownItemIDs
        try #require(Set(inView).isDisjoint(with: outOfView + fine))
        #expect(Set(model.thumbnails.failures.keys).isSuperset(of: inView + outOfView))
        let offset = grid.offset
        let asked = folder.nas.askedNames.count

        folder.mount()
        await folder.waitUntilRecovered()

        #expect(folder.showsAllThumbnails)
        #expect(model.thumbnails.failures.isEmpty, "also of those out of view")
        #expect(folder.availability == .available)
        #expect(grid.shownItemIDs == inView)
        #expect(grid.offset == offset)
        #expect(model.selectedItemID == fine[0])
        #expect(fine.allSatisfy(folder.isLoaded))
        let askedAgain = Set(folder.nas.askedNames.dropFirst(asked))
        #expect(askedAgain.isDisjoint(with: (fine + outOfView).compactMap(folder.name)))
        grid.scroll(toOffset: 2_000)
        await folder.waitUntilShownSettled()
        #expect(folder.showsAllThumbnails)
    }

    @Test func nothingIsAskedForBeforeTheConnectionCheckPasses() async throws {
        let folder = try await OutageFolder()
        defer { folder.remove() }
        await folder.unmount()
        folder.grid.scroll(toOffset: 2_000)
        await folder.waitUntilShownFailed()
        await waitUntil { folder.model.recovery == nil }
        let asked = folder.nas.askedNames.count
        // A request that the unmount cut off may have led to a check before macOS reported it.
        let paused = folder.pauses.startedCount

        folder.nas.setAnswers(false)
        folder.mount()
        await waitUntil { folder.pauses.startedCount == paused + 1 }
        #expect(folder.availability == .available)
        folder.grid.update()
        await waitUntilMainThreadIsIdle()
        #expect(folder.nas.askedNames.count == asked)

        folder.nas.setAnswers(true)
        folder.pauses.end()
        await folder.waitUntilRecovered()
        #expect(folder.showsAllThumbnails)
    }

    @Test func thumbnailsLoadAfterAStallThatNeverChangedTheStatus() async throws {
        let folder = try await OutageFolder()
        defer { folder.remove() }
        await folder.waitUntilShown { folder.isLoaded($0) }
        let news = folder.model.volume.newsSequence
        folder.nas.setAnswers(false)
        folder.grid.scroll(toOffset: 2_000)
        await folder.waitUntilShownFailed()
        try #require(folder.model.recovery != nil)
        await waitUntil { folder.pauses.startedCount == 1 }
        // These fail between two connection checks, of which the second one passes.
        folder.grid.scroll(toOffset: 6_000)
        await folder.waitUntilShownFailed()

        folder.nas.setAnswers(true)
        folder.pauses.end()
        await folder.waitUntilRecovered()
        #expect(folder.showsAllThumbnails)
        #expect(folder.model.volume.newsSequence == news)
    }

    @Test func anUnmountedVolumeIsNotChecked() async throws {
        let folder = try await OutageFolder()
        defer { folder.remove() }
        await folder.waitUntilShown { folder.isLoaded($0) }
        await folder.unmount()
        let checks = folder.nas.checkCount
        folder.grid.scroll(toOffset: 2_000)
        await folder.waitUntilShownFailed()
        await waitUntil { folder.model.recovery == nil }
        #expect(folder.nas.checkCount == checks)
        #expect(folder.pauses.startedCount == 0)

        folder.mount()
        await folder.waitUntilRecovered()
        #expect(folder.showsAllThumbnails)
        #expect(folder.availability == .available)
    }

    @Test func aDamagedPhotoIsNotAskedForAgain() async throws {
        let folder = try await OutageFolder(failing: ["000.jpg": .unreadable])
        defer { folder.remove() }
        await folder.waitUntilShownSettled()
        let damaged = try #require(folder.grid.shownItemIDs.first)
        #expect(folder.model.thumbnails[damaged] == .unavailable)
        await waitUntil { folder.model.recovery == nil }

        await folder.unmount()
        folder.grid.scroll(toOffset: 2_000)
        await folder.waitUntilShownFailed()
        folder.mount()
        await folder.waitUntilRecovered()
        #expect(folder.showsAllThumbnails)

        folder.grid.scroll(toOffset: 0)
        folder.grid.update()
        await waitUntilMainThreadIsIdle()
        #expect(folder.model.thumbnails[damaged] == .unavailable)
        #expect(folder.nas.askedNames.count { $0 == "000.jpg" } == 1)
    }

    @Test func aPhotoThatTakesTooLongIsTriedOnceMore() async throws {
        let folder = try await OutageFolder(failing: ["000.jpg": .timedOut])
        defer { folder.remove() }
        // Twice would be enough to load it again. The third time shows that this has ended.
        for _ in 1...3 {
            await folder.waitUntilShownSettled()
            await folder.waitUntilRecovered()
        }
        let slow = try #require(folder.grid.shownItemIDs.first)
        #expect(folder.model.thumbnails[slow] == .unavailable)
        #expect(folder.nas.askedNames.count { $0 == "000.jpg" } == 2)
    }

    /// Otherwise it would stay unavailable the next time that the NAS is slow for a moment.
    @Test func aPhotoThatLoadedCanBeTriedOnceMoreAgain() async throws {
        let folder = try await OutageFolder(failing: ["000.jpg": .timedOut])
        defer { folder.remove() }
        await folder.waitUntilShownSettled()
        await folder.waitUntilRecovered()
        let slow = try #require(folder.grid.shownItemIDs.first)
        try #require(folder.model.outage.triedAgain == [.thumbnail(slow)])

        folder.nas.fail("000.jpg", with: nil)
        folder.model.clearUnavailableThumbnailStates()
        await folder.waitUntilShown { folder.isLoaded($0) }
        #expect(folder.model.outage.triedAgain.isEmpty)
    }
}
