// Scenarios: "After an outage" in features/browsing/loupe-view.feature
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
@testable import ChidoriServices
import TestSupport
@testable import ChidoriApp

/// Reads photos only while the NAS answers.
private struct LoaderOnNAS: LargePhotoLoader {
    let nas: UnsteadyNAS
    let photos: NumberedPhotoLoader

    func readFile(atPath path: String, isCanceled: () -> Bool) throws -> ReadPicture {
        let file = try photos.readFile(atPath: path, isCanceled: isCanceled)
        guard nas.readFirstBytes(atPath: path) == .succeeded else {
            throw LargePhotoError.unreadable
        }
        return file
    }

    func decode(_ file: Data, at size: LargePhotoSize) throws(LargePhotoError) -> LargePhoto {
        try photos.decode(file, at: size)
    }
}

/// The app with 20 photos, on a NAS that can go away.
@MainActor
private struct LoupeOnNAS {
    let nas = UnsteadyNAS()
    let monitor = FakeVolumeMonitor()
    let pauses = ManualPauses()
    let loader = NumberedPhotoLoader()
    let directory: URL
    let app: HostedApp

    init() async throws {
        directory = try makeTemporaryDirectory()
        let environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: FakeFileSystem([
                "/Volumes/Test/Library": (1...20).map { LargeFolder.file(Self.name($0)) }
                    + [FileEntry(name: "Other", kind: .directory)],
                // For the connection check, which reads no photo from the folder of the one that failed.
                "/Volumes/Test/Library/Other": [LargeFolder.file("other.jpg")],
            ]),
            mountResolver: nas.mountResolver, connection: nas, volumeMonitor: monitor,
            thumbnailGenerator: nas, largePhotoLoader: LoaderOnNAS(nas: nas, photos: loader))
        try addLibraryRoot(to: environment)
        _ = try environment.chooseIndexScope.execute(.everything)
        _ = try await environment.indexer.runNextJob()
        let pauses = pauses
        let model = AppModel(
            openEnvironment: { environment }, scheduledRescansEnabled: false,
            pauseBetweenConnectionChecks: { try await pauses.pause(for: $0) })
        await model.start()
        app = await HostedApp(model, size: NSSize(width: 1_000, height: 700))
    }

    func close() {
        app.closeForGood()
        try? FileManager.default.removeItem(at: directory)
    }

    static func name(_ number: Int) -> String { String(format: "photo-%02d.jpg", number) }

    var model: AppModel { app.model }
    var availability: VolumeAvailability? { model.currentSnapshot?.volumeStatus?.availability }

    func readCount(_ number: Int) -> Int { loader.reads.count { $0 == Self.name(number) } }

    func show(_ number: Int) throws {
        model.selectItem(try model.itemID(Self.name(number)))
        model.openLoupe()
    }

    /// Whether the line below the photo begins with the reason for this error.
    func says(_ error: LargePhotoError) -> Bool {
        guard let message = LoupeText.messageBelowPhoto(for: error), let texts = try? app.texts() else { return false }
        return texts.contains(message)
    }

    func begin(_ outage: FolderOutage) async {
        switch outage {
        case .noticed:
            nas.setMounted(false)
            monitor.reportChange()
            await waitUntil { availability == .unavailable }
        case .unnoticed: nas.setMounted(false)
        case .stall: nas.setAnswers(false)
        }
    }

    /// Ends it, and waits until chidori has made up for it.
    func end(_ outage: FolderOutage) async {
        switch outage {
        case .noticed, .unnoticed:
            await waitUntil { availability == .unavailable }
            nas.setMounted(true)
            monitor.reportChange()
            await waitUntil { availability == .available }
        case .stall:
            nas.setAnswers(true)
            pauses.end()
        }
        await waitUntil { model.recovery == nil }
        await settleReads()
    }

    /// Returns once no photo is being read and nothing waits for a connection check.
    func settleReads() async {
        var quietTurns = 0
        while quietTurns < 3 {
            let before = loader.reads.count
            await app.settle()
            let isLoading = await model.environment?.largePhotos.isLoading == true
            quietTurns = isLoading || model.recovery != nil || loader.reads.count != before ? 0 : quietTurns + 1
            if Task.isCancelled { return }
        }
    }
}

extension WindowTests {
    @Test(arguments: FolderOutage.allCases)
    func thePhotoInLoupeViewLoadsByItselfAfterAnOutage(outage: FolderOutage) async throws {
        let loupe = try await LoupeOnNAS()
        defer { loupe.close() }
        await loupe.begin(outage)
        try loupe.show(10)
        // Only a volume that is mounted is checked again and again.
        await waitUntil { loupe.says(.disconnected) && (outage != .stall || loupe.pauses.startedCount > 0) }
        #expect(loupe.app.sharpNumber == nil)
        let reads = loupe.readCount(10)

        await loupe.end(outage)
        #expect(loupe.app.sharpNumber == 10)
        #expect(!loupe.says(.disconnected))
        // The message about the volume goes at about the same time. If the photo gets its other size while
        // it is being read, that read is canceled and a second one begins, as in any window that is resized.
        #expect((1...2).contains(loupe.readCount(10) - reads))
    }

    /// The message about the volume goes then, which gives the photo another size. So it is asked for too early.
    @Test func thePhotoLoadsOnceTheNASAnswersAndNotOnlyWhenTheVolumeIsMounted() async throws {
        let loupe = try await LoupeOnNAS()
        defer { loupe.close() }
        await loupe.begin(.noticed)
        try loupe.show(10)
        await waitUntil { loupe.says(.disconnected) && loupe.model.recovery == nil }
        let paused = loupe.pauses.startedCount
        loupe.nas.setAnswers(false)
        loupe.nas.setMounted(true)
        loupe.monitor.reportChange()
        await waitUntil { loupe.availability == .available && loupe.pauses.startedCount == paused + 1 }
        await waitUntil { loupe.readCount(10) >= 1 }
        await loupe.app.settle()
        // Once as the mount takes the message away, and once more as the next one comes, because
        // each gives the photo another size. Only once if both happen before it is laid out.
        #expect((1...2).contains(loupe.readCount(10)))
        #expect(loupe.says(.disconnected))

        await loupe.end(.stall)
        #expect(loupe.app.sharpNumber == 10)
    }

    /// The volume message gives the photo another size as it comes and goes, and each time a read
    /// for that size takes the place of one that still hangs.
    @Test func aReadThatHangsWhileTheVolumeMessageComesAndGoesEndsWithThePhoto() async throws {
        let loupe = try await LoupeOnNAS()
        defer { loupe.close() }
        let gate = AppTestGate()
        defer { gate.open() }
        loupe.loader.block(with: gate)
        await loupe.begin(.stall)
        try loupe.show(10)
        await waitUntil { loupe.readCount(10) == 1 }

        loupe.model.suspectNAS()
        // The pause too, which can start after the message shows. Ending one that hasn't started
        // does nothing, and then no further check would come.
        await waitUntil {
            loupe.model.volumeMessage != nil && loupe.readCount(10) == 2 && loupe.pauses.startedCount == 1
        }

        // The reads before still hang. The next one answers.
        loupe.loader.block(with: nil)
        await loupe.end(.stall)
        await waitUntil { loupe.app.sharpNumber == 10 }
        #expect(loupe.readCount(10) == 3)
    }

    /// The first two say something about the photo, and the last one comes from a check that
    /// `LargePhotos` ran itself.
    @Test(arguments: [LargePhotoError.tooSlow, .unreadable, .disconnected])
    func aPhotoThatFailsItselfIsReadOnlyOnceMoreAfterAnOutage(error: LargePhotoError) async throws {
        let loupe = try await LoupeOnNAS()
        defer { loupe.close() }
        await loupe.begin(.stall)
        try loupe.show(10)
        await waitUntil { loupe.says(.disconnected) && loupe.pauses.startedCount > 0 }
        let reads = loupe.readCount(10)
        loupe.loader.fail(LoupeOnNAS.name(10), with: error)

        await loupe.end(.stall)
        #expect(loupe.says(error))
        #expect(loupe.readCount(10) == reads + 1)
    }

    @Test(arguments: [LargePhotoError.tooSlow, .unreadable])
    func aPhotoThatFailsWhileTheNASAnswersIsNotReadAgain(error: LargePhotoError) async throws {
        let loupe = try await LoupeOnNAS()
        defer { loupe.close() }
        loupe.loader.fail(LoupeOnNAS.name(10), with: error)
        try loupe.show(10)
        await waitUntil { loupe.says(error) }
        await loupe.settleReads()
        #expect(loupe.readCount(10) == 1)
    }

    @Test(arguments: [false, true])
    func aPhotoThatILeftIsNotReadAfterTheOutage(goesToGrid: Bool) async throws {
        let loupe = try await LoupeOnNAS()
        defer { loupe.close() }
        await loupe.begin(.stall)
        try loupe.show(3)
        await waitUntil { loupe.says(.disconnected) && loupe.pauses.startedCount > 0 }
        if goesToGrid {
            loupe.model.closeLoupe()
        } else {
            try loupe.show(15)
            await waitUntil { loupe.readCount(15) == 1 && loupe.model.loupe?.failedItem?.displayName == LoupeOnNAS.name(15) }
        }
        await loupe.app.settle()
        let reads = loupe.readCount(3)

        await loupe.end(.stall)
        #expect(loupe.readCount(3) == reads)
        #expect(loupe.app.sharpNumber == (goesToGrid ? nil : 15))
    }

    /// The whole photo is there then, and only its pixels for 100% are missing.
    @Test(arguments: [false, true])
    func everyPixelOfAZoomedPhotoLoadsAfterAnOutage(failsAgain: Bool) async throws {
        let loupe = try await LoupeOnNAS()
        defer { loupe.close() }
        try loupe.show(10)
        await waitUntil { loupe.app.sharpNumber == 10 }
        await loupe.settleReads()
        await loupe.begin(.stall)
        loupe.model.toggleLoupeZoom()
        await waitUntil { loupe.says(.disconnected) && loupe.pauses.startedCount > 0 }
        #expect(loupe.app.sharpNumber == 10)
        let reads = loupe.readCount(10)
        loupe.loader.fail(LoupeOnNAS.name(10), with: failsAgain ? .tooSlow : nil)

        await loupe.end(.stall)
        #expect(loupe.readCount(10) == reads + 1)
        #expect(loupe.says(.tooSlow) == failsAgain)
        #expect((loupe.app.drawnImage?.width == NumberedPhotoLoader.fullSize.width) == !failsAgain)
    }

    /// It began while the NAS was away, so nobody knows whether the photo itself is the reason.
    ///
    /// An outage has just ended, so one failed check shows no message about the volume yet. It would give
    /// the photo another size as it comes and goes, and each time another read would take the place of this one.
    ///
    /// - Parameter isSecond: Whether one failed before, during the same outage.
    @Test(arguments: [false, true])
    func aReadThatHangsUntilAfterTheOutageIsTriedOnceMore(isSecond: Bool) async throws {
        let loupe = try await LoupeOnNAS()
        defer { loupe.close() }
        await loupe.begin(.stall)
        try loupe.show(3)
        await waitUntil { loupe.says(.disconnected) && loupe.pauses.startedCount == 1 }
        await loupe.end(.stall)
        await loupe.begin(.stall)
        if isSecond {
            try loupe.show(10)
            await waitUntil { loupe.says(.disconnected) && loupe.pauses.startedCount == 2 }
        }
        let reads = loupe.readCount(10)
        let gate = AppTestGate()
        defer { gate.open() }
        loupe.loader.block(with: gate)
        loupe.loader.fail(LoupeOnNAS.name(10), with: .tooSlow)
        if isSecond {
            loupe.model.loadLoupePhotoAgain()
        } else {
            try loupe.show(10)
            loupe.model.suspectNAS()
        }
        await waitUntil { loupe.readCount(10) == reads + 1 && loupe.pauses.startedCount == 2 }
        #expect(loupe.model.volumeMessage == nil)
        loupe.nas.setAnswers(true)
        loupe.pauses.end()
        await waitUntil { loupe.model.recovery == nil }
        #expect(loupe.readCount(10) == reads + 1)

        loupe.loader.fail(LoupeOnNAS.name(10), with: nil)
        gate.open()
        await waitUntil { loupe.app.sharpNumber == 10 }
        await loupe.settleReads()
        #expect(loupe.readCount(10) == reads + 2)
    }

    /// As the line below the photo says.
    @Test(arguments: [LargePhotoError.unreadable, .missing])
    func checkForChangesTriesThePhotoAgain(after error: LargePhotoError) async throws {
        let loupe = try await LoupeOnNAS()
        defer { loupe.close() }
        loupe.loader.fail(LoupeOnNAS.name(10), with: error)
        try loupe.show(10)
        await waitUntil { loupe.says(error) }
        await waitUntil { !loupe.model.isAboutToCheck }
        await loupe.settleReads()
        #expect(loupe.says(error))
        loupe.loader.fail(LoupeOnNAS.name(10), with: nil)

        #expect(await loupe.model.rescanIndexedFolders())
        await loupe.settleReads()
        #expect(loupe.app.sharpNumber == 10)
        #expect(loupe.readCount(10) == 2)
    }
}
#endif
