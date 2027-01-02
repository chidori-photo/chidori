// Covers what chidori notices by itself in features/indexing/volume-status.feature.
#if DEBUG
import Foundation
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices
@testable import ChidoriApp

/// chidori with a library, a volume that can go away, and a macOS that reports it.
@MainActor
private struct ChangingVolume {
    let directory: URL
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library": [FileEntry(name: "Photos", kind: .directory)],
        "/Volumes/Test/Library/Photos": [],
        "/Volumes/Other/Library": [FileEntry(name: "Photos", kind: .directory)],
        "/Volumes/Other/Library/Photos": [],
    ])
    let resolver = FakeMountResolver(path: "/Volumes/Test")
    let monitor = FakeVolumeMonitor()
    /// Sees the reads of the folder list, which a change of the volume ends with.
    let folders: BrowserReadProbe
    let model: AppModel

    /// - Parameter givesUpAtOnce: Whether a refresh doesn't wait for a slow lookup at all.
    init(givesUpAtOnce: Bool = false) throws {
        directory = try makeTemporaryDirectory()
        var environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: fileSystem,
            mountResolver: resolver,
            volumeMonitor: monitor
        )
        try addLibraryRoot(to: environment)
        folders = BrowserReadProbe(base: environment.catalogStore)
        environment.getLibraryFolders = GetLibraryFolders(store: folders)
        if givesUpAtOnce {
            environment.getLibrarySnapshot = GetLibrarySnapshot(
                store: environment.catalogStore, mountResolver: resolver,
                lookup: MountPathLookup(after: { _, end in end() }))
        }
        let opened = environment
        model = AppModel(
            openEnvironment: { opened }, pollInterval: .milliseconds(5), scheduledRescansEnabled: false)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    var availability: VolumeAvailability? { model.currentSnapshot?.volumeStatus?.availability }

    /// Mounts the volume at `path`, or unmounts it, and macOS reports that.
    func change(to path: String?) throws {
        try #require(monitor.isObserved)
        resolver.setPath(path)
        monitor.reportChange()
    }
}

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct VolumeChangeTests {
    @Test(arguments: ["/Volumes/Test", "/Volumes/Other"])
    func theWindowFollowsTheVolume(newPath: String) async throws {
        let volume = try ChangingVolume()
        defer { volume.remove() }
        let model = volume.model
        await model.start()
        await model.indexEverything()
        let photos = try #require(model.folderRows.first { $0.folder.displayName == "Photos" })
        await model.selectFolder(photos.folder.id)
        #expect(volume.availability == .available)

        try volume.change(to: nil)
        await waitUntil { volume.availability == .unavailable }
        #expect(model.libraryStatus?.controls == [.connect])

        try volume.change(to: newPath)
        await waitUntil { volume.availability == .available }
        #expect(model.libraryStatus?.controls.contains(.connect) == false)
        #expect(model.selectedFolderID == photos.folder.id)
        #expect(model.folderContents?.folder?.id == photos.folder.id)
        await model.indexEverything()
        #expect(model.indexingError == nil)
        #expect(volume.fileSystem.listedPaths.last == newPath + "/Library/Photos")
    }

    @Test func anInterruptedJobCanGoOnOnceTheVolumeIsBack() async throws {
        let volume = try ChangingVolume()
        defer { volume.remove() }
        let model = volume.model
        await model.start()
        volume.fileSystem.setFailure(.unavailable, at: "/Volumes/Test/Library/Photos")
        await model.indexEverything()
        #expect(model.indexingError == .volumeDisconnected)

        try volume.change(to: nil)
        await waitUntil { volume.availability == .unavailable }
        #expect(model.libraryStatus?.controls.contains(.resume) == false)

        try volume.change(to: "/Volumes/Test")
        await waitUntil { volume.availability == .available }
        #expect(model.libraryStatus?.controls.first == .resume)
        #expect(model.indexingError == .volumeDisconnected)
        volume.fileSystem.setFailure(nil, at: "/Volumes/Test/Library/Photos")
        await model.resumeIndexing()
        #expect(model.currentSnapshot?.coverage?.isComplete == true)
    }

    @Test func anotherVolumeDoesNotRefreshTheLibrary() async throws {
        let volume = try ChangingVolume()
        defer { volume.remove() }
        await volume.model.start()
        await volume.model.lookAtVolume()
        volume.folders.resetFolderListReads()
        let loads = volume.model.loadGeneration

        await volume.model.lookAtVolume()
        #expect(volume.model.loadGeneration == loads)
        #expect(volume.folders.folderListReads == 0)
        #expect(volume.availability == .available)
        // The same call does refresh it if this volume is gone.
        volume.resolver.setPath(nil)
        await volume.model.lookAtVolume()
        #expect(volume.folders.folderListReads == 1)
        #expect(volume.availability == .unavailable)
    }

    @Test func aRefreshThatLookedBeforeTheChangeDoesNotCount() async throws {
        let volume = try ChangingVolume()
        defer { volume.remove() }
        let model = volume.model
        await model.start()

        let gate = ReadGate()
        defer { gate.release() }
        volume.folders.afterNextFolderListRead { gate.pass() }
        volume.resolver.setPath(nil)
        let refresh = Task { await model.refreshLibrary() }
        await waitUntil { gate.didEnter }
        volume.resolver.setPath("/Volumes/Test")
        await model.lookAtVolume()
        gate.release()
        await refresh.value
        #expect(volume.availability == .available)
    }

    @Test func aNASThatAnswersLongAfterTheLaunchIsNoticed() async throws {
        let volume = try ChangingVolume(givesUpAtOnce: true)
        defer { volume.remove() }
        let gate = AppTestGate()
        defer { gate.open() }
        volume.resolver.setBeforeLookup { gate.blockUntilOpen() }
        await volume.model.start()
        try #require(volume.monitor.isObserved)
        #expect(volume.availability == .noAnswer)

        gate.open()
        await waitUntil { volume.availability == .available }
    }

    /// The connection check and the look at the volume run beside each other, and here the look is
    /// the slower one. So the library still says that nobody knows whether the volume is mounted.
    @Test func aFolderOpenedAfterTheLaunchIsCheckedOnceTheNASAnswersEvenIfTheLookTakesLonger() async throws {
        let volume = try ChangingVolume()
        defer { volume.remove() }
        await volume.model.start()
        await volume.model.indexEverything()
        let photos = try #require(volume.model.folderRows.first { $0.folder.displayName == "Photos" })
        var environment = try #require(volume.model.environment)
        let gate = AppTestGate()
        defer { gate.open() }
        let slowResolver = FakeMountResolver(path: "/Volumes/Test")
        slowResolver.setBeforeLookup { gate.blockUntilOpen() }
        environment.getLibrarySnapshot = GetLibrarySnapshot(
            store: environment.catalogStore, mountResolver: slowResolver,
            lookup: MountPathLookup(after: { _, end in end() }))
        let opened = environment
        let model = AppModel(openEnvironment: { opened }, scheduledRescansEnabled: false)
        await model.start()
        await waitUntil { model.recovery == nil }
        volume.fileSystem.resetCalls()

        await model.selectFolder(photos.folder.id)
        await waitUntil { model.recovery == nil }
        #expect(model.shownVolume == .noAnswer)
        #expect(volume.fileSystem.listedPaths.contains("/Volumes/Test/Library/Photos"))
    }

    @Test func expandingAFolderFindsOutThatTheVolumeIsGone() async throws {
        let volume = try ChangingVolume()
        defer { volume.remove() }
        let model = volume.model
        await model.start()
        volume.resolver.setPath(nil)
        #expect(await model.listSubfolders(of: try #require(model.selectedFolderID)) == false)
        await waitUntil { volume.availability == .unavailable }
        #expect(model.folderListingError?.reason == .volumeUnavailable)
    }

    /// Otherwise an app model that is gone would go on reading its catalog.
    @Test func watchingTheVolumeDoesNotKeepTheModel() async throws {
        let monitor = FakeVolumeMonitor()
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        weak var gone: AppModel?
        do {
            let environment = try makeTestEnvironment(
                databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"), volumeMonitor: monitor)
            let model = AppModel(openEnvironment: { environment }, scheduledRescansEnabled: false)
            await model.start()
            try #require(monitor.isObserved)
            gone = model
        }
        await waitUntil { gone == nil }
        monitor.reportChange()
    }
}

extension WindowTests {
    @Test func lookingAtAPhotoFindsOutThatTheVolumeIsGone() async throws {
        let loader = NumberedPhotoLoader()
        loader.fail("photo-1.jpg", with: .disconnected)
        let model = try makeLoupeModel(loader)
        let resolver = FakeMountResolver(path: "/Volumes/Preview")
        let store = try #require(model.environment?.catalogStore)
        model.environment?.getLibrarySnapshot = GetLibrarySnapshot(store: store, mountResolver: resolver)
        let app = await HostedApp(model)
        defer { app.close() }
        try await app.showNumberedPhotos(2)
        #expect(model.currentSnapshot?.volumeStatus?.availability == .available)

        resolver.setPath(nil)
        model.selectItem(10_001)
        model.openLoupe()
        await waitUntil { model.currentSnapshot?.volumeStatus?.availability == .unavailable }
    }
}
#endif
