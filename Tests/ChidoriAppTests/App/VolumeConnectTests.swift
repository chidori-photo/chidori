// Covers connecting the volume in features/indexing/volume-status.feature.
#if DEBUG
import Foundation
import Observation
import Synchronization
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

/// chidori with an indexed library on a share that isn't mounted, and a macOS that the test
/// answers for.
@MainActor
private struct UnmountedLibrary {
    let directory: URL
    let resolver = FakeMountResolver(path: "/Volumes/Test")
    let mounter = FakeVolumeMounter()
    /// Lets the test make the catalog unreadable.
    let folders: BrowserReadProbe
    let model: AppModel

    /// - Parameter isLocal: Whether the library is on a drive of this Mac instead of a share.
    init(isLocal: Bool = false) async throws {
        directory = try makeTemporaryDirectory()
        var environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: FakeFileSystem([
                "/Volumes/Test/Library": [FileEntry(name: "Photos", kind: .directory)],
                "/Volumes/Test/Library/Photos": [],
            ]),
            mountResolver: resolver,
            volumeMounter: mounter
        )
        let identity = try #require(isLocal
            ? VolumeIdentity(localUUID: UUID().uuidString)
            : VolumeIdentity(networkServer: "nas.local", share: "photos"))
        _ = try environment.addRootFolder.execute(
            AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
        )
        let folders = BrowserReadProbe(base: environment.catalogStore)
        environment.getLibraryFolders = GetLibraryFolders(store: folders)
        self.folders = folders
        let opened = environment
        model = AppModel(openEnvironment: { opened }, scheduledRescansEnabled: false)
        await model.start()
        await model.indexEverything()
        resolver.setPath(nil)
        await model.lookAtVolume()
        try #require(availability == .unavailable)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    var availability: VolumeAvailability? { model.currentSnapshot?.volumeStatus?.availability }

    func connect() async throws {
        try #require(model.canPerform(.connect))
        model.perform(.connect)
        await waitUntil { [mounter] in mounter.isWaiting }
    }

    func answer(_ outcome: VolumeMountOutcome) async {
        mounter.answer(outcome)
        await waitUntil { [model] in model.volume.connecting != .connecting }
    }
}

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct VolumeConnectTests {
    @Test func connectingBringsTheLibraryBack() async throws {
        let library = try await UnmountedLibrary()
        defer { library.remove() }
        let model = library.model
        let folder = model.selectedFolderID
        try await library.connect()
        #expect(library.mounter.requests == [model.currentSnapshot?.volumeStatus?.identity])
        #expect(model.volume.connecting == .connecting)
        #expect(!model.canPerform(.connect))
        #expect(model.libraryStatus?.text.hasPrefix("Connecting") == true)
        model.perform(.connect)

        library.resolver.setPath("/Volumes/Test")
        await library.answer(.mounted)
        await waitUntil { library.availability == .available }
        #expect(model.volume.connecting == .idle)
        #expect(model.selectedFolderID == folder)
        #expect(library.mounter.requests.count == 1)
    }

    @Test(arguments: [
        (VolumeMountOutcome.canceled, VolumeConnecting.idle),
        (.failed(.noAnswer), .failed(.mount(.noAnswer))),
        // The share that was connected isn't the library's: the volume isn't accepted.
        (.mounted, .failed(.libraryNotFound)),
    ])
    func connectCanBeChosenAgain(outcome: VolumeMountOutcome, shown: VolumeConnecting) async throws {
        let library = try await UnmountedLibrary()
        defer { library.remove() }
        try await library.connect()
        await library.answer(outcome)
        // That the share isn't the library's is known only after a look.
        await waitUntil { library.model.volume.connecting == shown }
        #expect(library.availability == .unavailable)
        try await library.connect()
        #expect(library.model.volume.connecting == .connecting)
        await library.answer(.canceled)
    }

    @Test func aFailureGoesOnceTheVolumeIsBack() async throws {
        let library = try await UnmountedLibrary()
        defer { library.remove() }
        try await library.connect()
        await library.answer(.failed(.noAnswer))
        library.resolver.setPath("/Volumes/Test")
        await library.model.lookAtVolume()
        // The look that connecting makes itself can be the one that finds the volume.
        await waitUntil { library.model.volume.connecting == .idle }
    }

    @Test(arguments: [false, true])
    func aLateFailureAfterTheVolumeIsBackIsNotShown(isNoticed: Bool) async throws {
        let library = try await UnmountedLibrary()
        defer { library.remove() }
        let model = library.model
        try await library.connect()
        library.resolver.setPath("/Volumes/Test")
        if isNoticed { await model.lookAtVolume() }
        await library.answer(.failed(.noAnswer))
        await waitUntil { library.availability == .available }
        library.resolver.setPath(nil)
        await model.lookAtVolume()
        #expect(model.volume.connecting == .idle)
    }

    @Test func aFolderOpenedMeanwhileStaysOpen() async throws {
        let library = try await UnmountedLibrary()
        defer { library.remove() }
        let model = library.model
        let photos = try #require(model.folderRows.first { $0.folder.displayName == "Photos" })
        try await library.connect()
        await model.selectFolder(photos.folder.id)
        library.resolver.setPath("/Volumes/Test")
        await library.answer(.mounted)
        await waitUntil { library.availability == .available }
        #expect(model.selectedFolderID == photos.folder.id)
    }

    @Test func connectingEndsWithMacOSAnswerAlsoWhileTheNASHangs() async throws {
        let library = try await UnmountedLibrary()
        defer { library.remove() }
        let model = library.model
        try await library.connect()
        let look = ReadGate()
        defer { look.release() }
        library.resolver.setBeforeLookup { look.pass() }
        library.mounter.answer(.mounted)
        await waitUntil { look.didEnter }
        #expect(model.volume.connecting == .idle)
        #expect(model.canPerform(.connect))

        look.release()
        await waitUntil { model.volume.connecting == .failed(.libraryNotFound) }
    }

    @Test func anAnswerAfterAFailedCatalogReadSaysNothing() async throws {
        let library = try await UnmountedLibrary()
        defer { library.remove() }
        try await library.connect()
        library.folders.setFolderListReadsFail(true)
        await library.model.refreshLibrary()
        try #require(library.model.currentSnapshot == nil)
        await library.answer(.failed(.noAnswer))
        #expect(library.model.volume.connecting == .idle)
    }

    @Test func aLibraryOnADriveOffersToCheckAgain() async throws {
        let library = try await UnmountedLibrary(isLocal: true)
        defer { library.remove() }
        let model = library.model
        #expect(model.libraryStatus?.button == .checkVolume)
        #expect(model.libraryStatus?.text.contains("Connect the drive") == true)
        let menu = model.libraryMenu.joined().compactMap(\.control)
        #expect(menu.contains(.checkVolume))
        #expect(!menu.contains(.connect))
        #expect(model.canPerform(.checkVolume))
    }

    /// The menu is made anew only if something that it read reports a change.
    @Test func theLibraryMenuIsToldThatTheVolumeWentAndCameBack() async throws {
        let library = try await UnmountedLibrary()
        defer { library.remove() }
        let model = library.model
        for path in ["/Volumes/Test", nil] {
            let isTold = Mutex(false)
            let couldConnect = withObservationTracking {
                model.canPerform(.connect)
            } onChange: {
                isTold.withLock { $0 = true }
            }
            library.resolver.setPath(path)
            await model.lookAtVolume()
            #expect(isTold.withLock { $0 }, "\(path ?? "gone")")
            #expect(model.canPerform(.connect) != couldConnect)
        }
    }
}
#endif
