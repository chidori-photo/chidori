// Scenarios about what VoiceOver says in features/indexing/volume-status.feature.
#if DEBUG
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

private let gone = LibrarySummaryText.volumeText(.unavailable)
private let back = LibrarySummaryText.volumeText(.available)

/// The app with an empty library, whose volume a test can take away.
@MainActor
private final class WatchedVolume {
    private let directory: URL
    private let resolver = FakeMountResolver(path: "/Volumes/Test")
    let monitor = FakeVolumeMonitor()
    /// Sees the reads of the folder list, which every refresh ends with.
    let folders: BrowserReadProbe
    let model: AppModel
    let app: HostedApp
    private let launched: LaunchedApp
    private let announcements: RecordedAnnouncements

    init() async throws {
        directory = try makeTemporaryDirectory()
        var environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: FakeFileSystem(["/Volumes/Test/Library": []]),
            mountResolver: resolver,
            volumeMonitor: monitor
        )
        try addLibraryRoot(to: environment)
        folders = BrowserReadProbe(base: environment.catalogStore)
        environment.getLibraryFolders = GetLibraryFolders(store: folders)
        let opened = environment
        model = AppModel(openEnvironment: { opened }, scheduledRescansEnabled: false)
        announcements = RecordedAnnouncements()
        app = await HostedApp(model)
        launched = LaunchedApp(model)
        await waitUntil { [model] in model.currentSnapshot?.volumeStatus?.availability == .available }
    }

    func close() {
        app.close()
        launched.quit()
        announcements.stop()
        try? FileManager.default.removeItem(at: directory)
    }

    func set(_ availability: VolumeAvailability) {
        resolver.setPath(availability == .available ? "/Volumes/Test" : nil)
    }

    /// What was said since the last call.
    func said() async -> [String] {
        await announcements.said(in: app)
    }

    /// Chooses Check Volume Again, and returns once the library was read again.
    func check() async throws {
        try #require(model.canPerform(.checkVolume))
        // The action doesn't wait for the answer, but a refresh counts this up at its start.
        let before = model.mediaActionRevision
        model.perform(.checkVolume)
        await waitUntil { [model] in
            model.mediaActionRevision > before && model.pendingRefresh.isEmpty
        }
    }
}

extension WindowTests {
    enum TryWithoutTheVolume: CaseIterable {
        case indexEverything, openFolder, expandFolder
    }

    @Test(arguments: [false, true])
    func voiceOverSaysThatTheVolumeIsGoneOrBack(isBackAtTheCheck: Bool) async throws {
        let volume = try await WatchedVolume()
        defer { volume.close() }
        let model = volume.model
        #expect(await volume.said() == [], "it is there when chidori opens")

        volume.set(.unavailable)
        await model.refreshLibrary()
        #expect(await volume.said() == [gone])
        await model.refreshLibrary()
        #expect(await volume.said() == [])

        try await volume.check()
        #expect(await volume.said() == [gone])

        volume.set(.available)
        if isBackAtTheCheck {
            try await volume.check()
        } else {
            await model.refreshLibrary()
        }
        #expect(await volume.said() == [back])
        await model.refreshLibrary()
        #expect(await volume.said() == [])
    }

    @Test func voiceOverSaysOnceWhatMacOSReported() async throws {
        let volume = try await WatchedVolume()
        defer { volume.close() }
        try #require(volume.monitor.isObserved)
        for (state, news) in [(VolumeAvailability.unavailable, gone), (.available, back)] {
            volume.set(state)
            // macOS reports every volume, so one change can come with more reports.
            volume.monitor.reportChange()
            volume.monitor.reportChange()
            await waitUntil { volume.model.currentSnapshot?.volumeStatus?.availability == state }
            await volume.model.lookAtVolume()
            #expect(await volume.said() == [news])
        }
    }

    @Test(arguments: TryWithoutTheVolume.allCases)
    func voiceOverSaysOnceThatSomethingFailedWithoutTheVolume(action: TryWithoutTheVolume) async throws {
        let volume = try await WatchedVolume()
        defer { volume.close() }
        let model = volume.model
        // chidori looks for changes only in a folder that is indexed, and reads the subfolders
        // only of one that isn't.
        if action != .expandFolder { await model.indexEverything() }
        _ = await volume.said()

        volume.set(.unavailable)
        switch action {
        case .indexEverything:
            await model.indexEverything()
            #expect(model.indexingError == .volumeUnavailable)
        case .openFolder:
            await model.selectFolder(try #require(model.selectedFolderID))
            #expect(model.rescanError == .volumeUnavailable)
        case .expandFolder:
            #expect(await model.listSubfolders(of: try #require(model.selectedFolderID)) == false)
            #expect(model.folderListingError?.reason == .volumeUnavailable)
            // The window hears of the volume a moment later.
            await waitUntil { model.currentSnapshot?.volumeStatus?.availability == .unavailable }
        }
        let said = await volume.said()
        #expect(said.count == 1)
        #expect(said.joined().components(separatedBy: "Mount it in Finder").count == 2, "\(said)")
    }

    @Test func voiceOverSaysOnlyHowTheVolumeIsAfterAQuickChange() async throws {
        let volume = try await WatchedVolume()
        defer { volume.close() }
        volume.set(.unavailable)
        await volume.model.refreshLibrary()
        _ = await volume.said()

        for (states, last) in [
            ([VolumeAvailability.available, .unavailable], gone),
            ([.available, .unavailable, .available], back),
        ] {
            for state in states {
                volume.set(state)
                await volume.model.refreshLibrary()
                // The window has passed it on, and it waits to be said.
                await volume.app.settle()
            }
            #expect(await volume.said() == [last])
        }
    }

    @Test func voiceOverRepeatsNothingAboutTheVolumeAfterAFailedRead() async throws {
        let volume = try await WatchedVolume()
        defer { volume.close() }
        let model = volume.model
        volume.set(.unavailable)
        await model.refreshLibrary()
        #expect(await volume.said() == [gone])

        for (state, news) in [(VolumeAvailability.unavailable, []), (.available, [back]), (.unavailable, [gone])] {
            volume.folders.setFolderListReadsFail(true)
            await model.refreshLibrary()
            #expect(model.currentSnapshot == nil)
            #expect(await volume.said() == [])

            volume.set(state)
            volume.folders.setFolderListReadsFail(false)
            await model.refreshLibrary()
            #expect(await volume.said() == news)
        }
    }

    @Test func voiceOverSaysNothingAboutACheckThatWasOvertaken() async throws {
        let volume = try await WatchedVolume()
        defer { volume.close() }
        let model = volume.model
        volume.set(.unavailable)
        await model.refreshLibrary()
        _ = await volume.said()

        let gate = ReadGate()
        volume.folders.afterNextFolderListRead { gate.pass() }
        let check = Task { await model.checkVolume() }
        await waitUntil { gate.didEnter }
        await model.refreshLibrary()
        gate.release()
        await check.value
        #expect(await volume.said() == [])
    }

    /// A new folder label starts the read over, but it still belongs to the check.
    @Test func voiceOverAnswersACheckThatHadToStartOver() async throws {
        let volume = try await WatchedVolume()
        defer { volume.close() }
        let model = volume.model
        volume.set(.unavailable)
        await model.refreshLibrary()
        _ = await volume.said()

        let gate = ReadGate()
        defer { gate.release() }
        volume.folders.afterNextFolderListRead { gate.pass() }
        let check = Task { await model.checkVolume() }
        await waitUntil { gate.didEnter }
        await model.setFolderLabel(.red, for: [try #require(model.selectedFolderID)])
        _ = await volume.said()
        gate.release()
        await check.value
        #expect(await volume.said() == [gone])
    }
}
#endif
