// Covers how far a backup is, in features/catalog/catalog-backup.feature.
import Foundation
import Synchronization
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices

/// Asks a backup how far it is, from a thread of `NASReader` that the backup waits for.
private final class ProgressProbe: Sendable {
    private let backups: CatalogBackups
    private let stored = Mutex<[CatalogBackupProgress?]>([])

    init(_ backups: CatalogBackups) { self.backups = backups }

    var found: [CatalogBackupProgress?] { stored.withLock { $0 } }

    /// The steps in their order, without repeating one that goes on.
    var steps: [CatalogBackupStep] {
        found.compactMap { $0?.step }.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
    }

    var percents: [Int] { found.compactMap { $0?.percent } }

    @discardableResult
    func look() -> CatalogBackupProgress? {
        let isDone = DispatchSemaphore(value: 0)
        Task {
            let progress = await backups.progress()
            stored.withLock { $0.append(progress) }
            isDone.signal()
        }
        // The limit only ends a test that fails.
        #expect(isDone.wait(timeout: hangTimeout()) == .success, "looking has to wait for the backup")
        return found.last ?? nil
    }
}

private extension BackupLab {
    /// Looks at the progress whenever the copy on the Mac or the files of the backup are used.
    func probe(
        _ backups: CatalogBackups, before: @escaping @Sendable (BackupCall, Int) throws -> Void = { _, _ in }
    ) -> ProgressProbe {
        let probe = ProgressProbe(backups)
        copier.intercept { probe.look() }
        files.intercept { call, count in
            try before(call, count)
            probe.look()
        }
        iCloud.setBeforeListing { probe.look() }
        iCloud.setBeforeAdding { probe.look() }
        connection.setBeforeMountLookup { probe.look() }
        return probe
    }
}

@Suite(.timeLimit(.minutes(2)))
struct BackupProgressTests {
    @Test(arguments: PlacesOn.all.prefix(3))
    func theProgressCoversEveryStepAndNeverGoesBack(places: PlacesOn) async throws {
        let lab = try BackupLab()
        let backups = lab.makeBackups()
        await backups.setBacksUpToFolder(places.folder)
        await backups.setCopiesToICloud(places.iCloud)
        #expect(await backups.progress() == nil)
        let probe = lab.probe(backups)

        #expect(await backups.backUp())

        #expect(probe.steps == [.preparing] + (places.folder ? [.sending, .readingBack] : [])
            + (places.iCloud ? [.copyingToICloud] : []))
        // Looking for the mount, or not, listing the files there, and making a folder on the Mac.
        #expect(probe.found.prefix { $0 == nil }.count == (places.folder ? 3 : 2), "waiting for a place is no step")
        if places.folder, places.iCloud {
            // Listing the files there, looking at the size of the one on the Mac, adding it, and then
            // removing the folder on the Mac.
            #expect(probe.found.count { $0?.step == .copyingToICloud } == 4)
        }
        #expect(probe.percents.first == 0)
        #expect(probe.percents == probe.percents.sorted())
        #expect(probe.percents.allSatisfy { $0 < 100 })
        if places.folder {
            // Not only at the beginning of each step.
            #expect(Set(probe.percents).count > 5)
        }
        #expect(await backups.progress() == nil, "it is over")
    }

    /// The whole copy is counted, so half of the bar means half of the bytes.
    @Test func sendingAndReadingBackAreCountedInBytes() async throws {
        let lab = try BackupLab()
        let backups = lab.makeBackups()
        let probe = lab.probe(backups)
        #expect(await backups.backUp())
        let name = try #require(try lab.backupNames().first)
        let size = try Data(contentsOf: lab.folder.appendingPathComponent(name)).count
        let parts = (size + 16 * 1_024 - 1) / (16 * 1_024)
        let sending = probe.found.compactMap(\.self).filter { $0.step == .sending }.map(\.percent)
        #expect(lab.files.count(of: .write) == parts)
        // Each part is read on the Mac and then sent.
        try #require(sending.count > parts)
        #expect(abs(sending[parts] - (sending[0] + 53) / 2) <= 2, "half of it is sent")
    }

    /// Sending takes 30 seconds for each part and reading back 10.
    @Test func eachStepHasTheShareThatItTookLastTime() async throws {
        let lab = try BackupLab()
        let clock = lab.clock
        let slow: @Sendable (BackupCall, Int) -> Void = { call, _ in
            if call == .write { clock.advance(bySeconds: 30) }
            if call == .read { clock.advance(bySeconds: 10) }
        }
        lab.files.intercept(slow)
        #expect(await lab.makeBackups().backUp())
        #expect(Set(lab.settings.loadHistory().stepTimes.keys) == [.sending, .readingBack])

        // Also after chidori was opened again.
        let backups = lab.makeBackups()
        clock.advance(bySeconds: 60)
        let probe = lab.probe(backups, before: slow)
        #expect(await backups.backUp())
        let checking = try #require(probe.found.compactMap(\.self).first { $0.step == .readingBack })
        #expect((73...76).contains(checking.percent))

        // Nobody knows how fast another folder is.
        await #expect(throws: Never.self) { try await backups.setFolder(lab.makeFolder("another")) }
        #expect(lab.settings.loadHistory().stepTimes.isEmpty)
    }

    /// Each part takes two seconds, there and back.
    @Test func theTimeIsKnownOnceTheSpeedIsSteadyAndGoesAwayWhileTheNASDoesNotAnswer() async throws {
        let lab = try BackupLab()
        let clock = lab.clock
        let backups = lab.makeBackups(partSize: 4_096)
        let probe = lab.probe(backups) { call, count in
            if call == .write || call == .read { clock.advance(bySeconds: 2) }
            if call == .write, count == 20 { clock.advance(bySeconds: 15) }
        }
        #expect(await backups.backUp())

        let sending = probe.found.compactMap(\.self).filter { $0.step == .sending }
        try #require(sending.count > 40)
        #expect(sending[1].timeLeft == nil)
        #expect(sending[30].timeLeft != nil, "after half a minute")
        // Each part is read on the Mac and then sent, so this is while the 20th is sent.
        #expect(sending[39].timeLeft == nil, "the NAS hasn't answered for a while")
        #expect(sending.last?.timeLeft != nil)
        let checking = probe.found.compactMap(\.self).filter { $0.step == .readingBack }
        #expect(checking.last?.timeLeft == TimeLeft(seconds: 0))
    }

    /// chidori then cleans up, which takes a while on a slow NAS.
    @Test(arguments: [false, true], [false, true])
    func aProblemEndsTheProgressAtOnceUnlessTheOtherPlaceIsLeft(isGone: Bool, iCloud: Bool) async throws {
        let lab = try BackupLab()
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(iCloud)
        let files = lab.files
        let probe = lab.probe(backups) { call, count in
            if call == .write, count == 3 {
                if isGone { files.disconnect() } else { throw CatalogBackupError.nasFull }
            }
        }
        #expect(await !backups.backUp())

        #expect(await backups.status().failure == (isGone ? .notConnected : .nasFull))
        #expect(probe.steps == [.preparing, .sending] + (iCloud ? [.copyingToICloud] : []))
        if !isGone {
            // While it removes what was sent so far.
            let place = try #require(probe.found.lastIndex { $0?.step == .sending })
            #expect(probe.found[place + 1] == nil)
        }
        #expect(probe.percents == probe.percents.sorted())
        #expect(await backups.progress() == nil)
    }

    /// The connection check can take a while too.
    @Test func whileChidoriLooksForTheReasonOfAProblemThereIsNoProgress() async throws {
        let lab = try BackupLab()
        let backups = lab.makeBackups()
        let probe = lab.probe(backups) { call, count in
            if call == .write, count == 3 { throw NASReadError.timedOut }
        }
        #expect(await !backups.backUp())
        #expect(await backups.status().failure == .tookTooLong)
        // Reading each of three parts on the Mac, and sending the first two. The check looks for the mount.
        #expect(probe.found.count { $0?.step == .sending } == 5)
    }

    /// The backup still ends as always (decision 0014).
    @Test(arguments: [false, true])
    func switchingTheFolderOffOrChoosingAnotherEndsItsProgressAtOnce(isOther: Bool) async throws {
        let lab = try BackupLab()
        let other = try lab.makeFolder("another")
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)
        let isDone = DispatchSemaphore(value: 0)
        let probe = lab.probe(backups) { call, count in
            guard call == .write, count == 3 else { return }
            _ = Task {
                if isOther { try await backups.setFolder(other) } else { await backups.setBacksUpToFolder(false) }
                isDone.signal()
            }
            #expect(isDone.wait(timeout: hangTimeout()) == .success)
        }
        #expect(await !backups.backUp())

        #expect(probe.steps == [.preparing, .sending, .copyingToICloud], "the other place goes on")
        // Reading each of three parts on the Mac, and sending the first two.
        #expect(probe.found.filter { $0?.step == .sending }.count == 5)
        #expect(lab.files.count(of: .rename) == 1)
        #expect(try lab.backupNames().count == 1)
        #expect(await backups.status().failure == nil)
    }

    /// Without the NAS, nothing is kept free for it.
    @Test func withoutTheNASTheBarIsForTheCopyInICloudDrive() async throws {
        let lab = try BackupLab()
        lab.connection.setMount(nil, of: lab.share)
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)
        let probe = lab.probe(backups)
        #expect(await !backups.backUp())
        #expect(probe.steps == [.preparing, .copyingToICloud])
        #expect(probe.percents.last == 95, "the copy in iCloud Drive has a part of the bar too")
    }

    @Test func aDamagedCatalogEndsTheProgressToo() async throws {
        let lab = try BackupLab()
        let backups = lab.makeBackups()
        let probe = lab.probe(backups)
        lab.copier.intercept {
            probe.look()
            throw CatalogBackupError.catalogDamaged
        }
        #expect(await !backups.backUp())
        #expect(probe.steps == [.preparing])
        // The last call removes the temporary folder.
        #expect(probe.found.last == .some(nil))
        #expect(lab.settings.loadHistory().stepTimes.isEmpty)
    }
}
