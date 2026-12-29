// Covers backups that make way for what the user waits for, in
// features/catalog/catalog-backup.feature.
import Foundation
import Synchronization
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices

/// Everything that a backup asks the NAS for, except where it is mounted.
private let nasCalls: Set<BackupCall> = [.listFiles, .write, .read, .rename, .remove]

/// A backup whose fourth part makes way, because the user began to wait while the third was sent.
private struct HeldBackup {
    let lab: BackupLab
    let earlier: Set<String>
    let longestDelay = ManualTimeLimit()
    let timeLimit = ManualTimeLimit()
    let wait: UserWaits.Wait
    let backups: CatalogBackups
    let task: Task<Bool, Never>

    init() async throws {
        lab = try BackupLab()
        earlier = try lab.addEarlierBackups()
        let userWaits = UserWaits { [longestDelay] in longestDelay.schedule($0) }
        let wait = userWaits.makeWait()
        self.wait = wait
        lab.files.intercept { call, count in
            if call == .write, count == 3 { wait.set(isWaiting: true) }
        }
        let backups = lab.makeBackups(
            reader: NASReader(
                maxReads: 1, maxThreads: 4, makesWayFor: userWaits, readsPerTurn: CatalogBackups.readsPerTurn
            ) { [timeLimit] in timeLimit.schedule($0) },
            partSize: 4_096)
        self.backups = backups
        task = Task { await backups.backUp() }
        try await waitUntilHeld()
    }

    func waitUntilHeld() async throws {
        try await waitUntil { [longestDelay] in longestDelay.waitingCount == 1 }
    }

    var sentCount: Int { lab.files.count(of: .write) }
}

@Suite(.timeLimit(.minutes(2)))
struct BackupsMakeWayTests {
    @Test func theNextPartWaitsAndGoesOnAfterTwoSecondsAtTheLatest() async throws {
        let held = try await HeldBackup()
        #expect(held.sentCount == 3)

        // Longer than a part may take. That says nothing about the NAS.
        for _ in 1...3 {
            try await waitUntil { held.timeLimit.waitingCount > 0 }
            held.timeLimit.pass()
        }
        #expect(held.sentCount == 3)
        #expect(await held.backups.progress()?.step == .sending)

        held.longestDelay.pass()
        try await held.waitUntilHeld()
        #expect(held.sentCount == 3 + CatalogBackups.readsPerTurn)

        held.wait.set(isWaiting: false)
        #expect(await held.task.value)
        #expect(await held.backups.status().failure == nil)
        try held.lab.requireNoHarm(to: held.earlier, "made way")
        #expect(try held.lab.backupNames().subtracting(held.earlier).count == 1)
    }

    @Test func whoLooksForABackupDoesNotWait() async throws {
        let held = try await HeldBackup()
        let newest = await held.backups.newestBackup()
        #expect(newest.path != nil)
        #expect(held.sentCount == 3, "the backup still makes way")
        held.wait.set(isWaiting: false)
        #expect(await held.task.value)
    }

    @Test func aBackupThatMakesWayCanBeCanceledAtOnce() async throws {
        let held = try await HeldBackup()
        held.task.cancel()
        #expect(await !held.task.value)
        held.longestDelay.pass()
        #expect(held.sentCount == 3)
        #expect(try held.lab.backupNames() == held.earlier)

        held.lab.clock.advance(bySeconds: BackupLab.day)
        held.lab.files.intercept(nil)
        #expect(await held.lab.makeBackups().backUp())
        try held.lab.requireNoHarm(to: held.earlier, "after canceling")
        #expect(try held.lab.fileNames().count == 5, "nothing unfinished is left")
    }

    /// 2 seconds for every 8 calls are 88 for 170 parts that are sent and read back, with the few
    /// calls before and after. For each call they would be more than 11 minutes.
    /// - Parameter hasBreaks: Whether the user has what he waited for while a call makes way, so that
    ///   it goes on, and then waits for something else.
    @Test(arguments: [false, true])
    func howeverLongTheUserWaitsABackupTakesOnlyALittleLonger(hasBreaks: Bool) async throws {
        let lab = try BackupLab()
        let earlier = try lab.addEarlierBackups()
        let delays = Counter()
        let current = Mutex<UserWaits.Wait?>(nil)
        let userWaits = UserWaits { [clock = lab.clock] goOn in
            delays.increment()
            clock.advance(bySeconds: 2)
            DispatchQueue.global().async {
                if hasBreaks { current.withLock { $0 }?.set(isWaiting: false) } else { goOn() }
            }
        }
        let wait = userWaits.makeWait()
        current.withLock { $0 = wait }
        wait.set(isWaiting: true)
        let calls = Counter()
        lab.connection.setBeforeMountLookup { calls.increment() }
        lab.files.intercept { call, _ in
            guard nasCalls.contains(call) else { return }
            calls.increment()
            wait.set(isWaiting: true)
        }
        let backups = lab.makeBackups(
            reader: CatalogBackups.makeReader(makingWayFor: userWaits), partSize: 4_096)

        #expect(await backups.backUp())

        try #require(calls.value > 100)
        #expect(delays.value > calls.value / 10, "it makes way all the time")
        #expect(delays.value <= (calls.value + 7) / 8)
        #expect(lab.settings.loadHistory().duration == Double(delays.value) * 2)
        try lab.requireNoHarm(to: earlier, "made way")
        wait.set(isWaiting: false)
    }

    /// macOS slows down threads with a low priority while others use the same volume
    /// (docs/benchmarks/fingerprint-reads.md).
    @Test func aBackupUsesTheNASWithTheUsualPriority() async throws {
        let quality = try await CatalogBackups.makeReader().read { Thread.current.qualityOfService }
        #expect(quality == .userInitiated)
    }
}
