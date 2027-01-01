// Covers "A backup is in the log" and the scenarios after it in features/app/event-log.feature.
import Foundation
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices

private struct Entry {
    let kind: EventKind
    let state: EventState
    let severity: EventSeverity
    let count: Int
    let details: LoggedBackup
}

/// The backups in the log, the oldest first.
private func entries(in test: LogTest) async -> [Entry] {
    await test.log.waitUntilSaved()
    return test.store.events.compactMap { event in
        let (kind, details): (EventKind, LoggedBackup)
        switch EventLogEntry(EventLogRow(id: 1, event: event)).event {
        case .backupToNAS(let backup): (kind, details) = (.backupNAS, backup)
        case .backupToICloud(let backup): (kind, details) = (.backupICloud, backup)
        default: return nil
        }
        return Entry(kind: kind, state: event.state, severity: event.severity, count: event.count, details: details)
    }
}

/// How the log can be of no use.
enum LogTrouble: CaseIterable {
    case cannotBeOpened, cannotBeWritten, isDamaged, hangs

    func befall(_ test: LogTest) {
        switch self {
        case .cannotBeOpened: test.failToOpen(.failed(code: "1"), .failed(code: "2"), .failed(code: "3"))
        case .cannotBeWritten: test.store.setError(.failed(code: "full"))
        case .isDamaged: test.store.setError(.damaged)
        case .hangs: test.store.hang()
        }
    }
}

@Suite(.timeLimit(.minutes(2)))
struct LoggedBackupTests {
    @Test func aBackupHasOneEntryForEachPlace() async throws {
        let lab = try BackupLab()
        lab.settings.saveICloudCopies(ICloudCopyHistory(turnedOn: lab.clock.now))
        let test = LogTest()
        lab.files.intercept { [clock = lab.clock] call, count in
            if call == .write, count == 1 { clock.advance(bySeconds: 30) }
            if call == .read, count == 1 { clock.advance(bySeconds: 20) }
        }

        #expect(await lab.makeBackups(eventLog: test.log).backUp())

        let logged = await entries(in: test)
        #expect(logged.map(\.kind) == [.backupNAS, .backupICloud])
        #expect(logged.map(\.state) == [.done, .done])
        #expect(logged.map(\.severity) == [.routine, .routine])
        #expect(logged.map(\.count) == [1, 1])
        let name = try #require(try lab.backupNames().first)
        let size = try Data(contentsOf: lab.folder.appendingPathComponent(name)).count
        #expect(logged.map(\.details.byteCount) == [Int64(size), Int64(size)])
        #expect(logged.map(\.details.seconds) == [50, 0])
        #expect(logged.map(\.details.parts) == [
            [.init(.copying, seconds: 0), .init(.sending, seconds: 30), .init(.readingBack, seconds: 20)],
            [.init(.copyingToICloud, seconds: 0)],
        ])
        #expect(logged.map(\.details.part) == [nil, nil])
    }

    @Test func theEntrySaysThatItRunsAndWhatItDoes() async throws {
        let lab = try BackupLab()
        let test = LogTest()
        let gate = StalledReads()
        defer { gate.open() }
        lab.files.intercept { call, count in if call == .read, count == 1 { try gate.block() } }
        let backups = lab.makeBackups(eventLog: test.log)
        let backup = Task { await backups.backUp() }
        try await gate.waitForBlocked(1)

        var logged = await entries(in: test)
        #expect(logged.map(\.state) == [.running])
        #expect(logged.map(\.details.part) == [LoggedBackupStep.readingBack.rawValue])
        #expect(logged.map { $0.details.parts.map(\.name) }
            == [[LoggedBackupStep.copying.rawValue, LoggedBackupStep.sending.rawValue]])

        gate.open()
        #expect(await backup.value)
        logged = await entries(in: test)
        #expect(logged.map(\.state) == [.done])
    }

    @Test func aFailedBackupSaysWhyAndTheOtherPlaceHasItsOwnEntry() async throws {
        let lab = try BackupLab()
        lab.settings.saveICloudCopies(ICloudCopyHistory(turnedOn: lab.clock.now))
        lab.files.intercept { call, _ in if call == .write { throw CatalogBackupError.nasFull } }
        let test = LogTest()

        #expect(await !lab.makeBackups(eventLog: test.log).backUp())

        let logged = await entries(in: test)
        #expect(logged.map(\.state) == [.failed, .done])
        #expect(logged.map(\.severity) == [.error, .routine])
        #expect(logged.map(\.details.cause) == [LoggedBackupCause.nasFull.rawValue, nil])
    }

    @Test func aNASThatIsNotThereIsOnlyAWarning() async throws {
        let lab = try BackupLab()
        lab.connection.setMount(nil, of: lab.share)
        let test = LogTest()

        #expect(await !lab.makeBackups(eventLog: test.log).backUp())

        let logged = await entries(in: test)
        #expect(logged.map(\.state) == [.failed])
        #expect(logged.map(\.severity) == [.warning])
        #expect(logged.map(\.details.cause) == [LoggedBackupCause.notConnected.rawValue])
        #expect(logged.map(\.details.byteCount) == [nil])
    }

    @Test func aFailureOfICloudDriveHasItsCause() async throws {
        let lab = try BackupLab(choosesFolder: false)
        lab.settings.saveICloudCopies(ICloudCopyHistory(turnedOn: lab.clock.now))
        lab.iCloud.setFailure(.unavailable)
        let test = LogTest()

        #expect(await !lab.makeBackups(eventLog: test.log).backUp())

        let logged = await entries(in: test)
        #expect(logged.map(\.kind) == [.backupICloud])
        #expect(logged.map(\.severity) == [.warning])
        #expect(logged.map(\.details.cause) == [LoggedBackupCause.unavailable.rawValue])
    }

    @Test func theSameFailureAgainRaisesTheCountOfTheEntry() async throws {
        let lab = try BackupLab()
        lab.connection.setMount(nil, of: lab.share)
        let test = LogTest()
        let backups = lab.makeBackups(eventLog: test.log)
        for _ in 1...3 {
            await backups.backUp()
            await test.log.waitUntilSaved()
            test.clock.advance(by: 60_000)
        }

        var logged = await entries(in: test)
        #expect(logged.map(\.count) == [3])
        let times = try #require(test.store.events.first)
        #expect(times.lastAt - times.startedAt == 120_000)
        #expect(times.endedAt == times.lastAt)

        // Also after chidori was opened again.
        let next = LogTest(test.store)
        next.clock.advance(by: 180_000)
        await lab.makeBackups(eventLog: next.log).backUp()
        logged = await entries(in: next)
        #expect(logged.map(\.count) == [4])
        #expect(next.store.events.map(\.run) == [2])
    }

    /// The log of the entries of other backups and of much else doesn't matter.
    @Test func theSameFailureIsCountedHoweverMuchWasLoggedSince() async throws {
        let lab = try BackupLab()
        lab.connection.setMount(nil, of: lab.share)
        let test = LogTest()
        let backups = lab.makeBackups(eventLog: test.log)
        await backups.backUp()
        for change in 1...30 { test.log.record(LogTest.labels(change)) }
        for _ in 1...30 {
            let work = test.log.begin(.backupToICloud(LoggedBackup()))
            test.log.end(work, .done, .backupToICloud(LoggedBackup()))
        }
        await test.log.waitUntilSaved()

        await backups.backUp()
        await test.log.waitUntilSaved()

        #expect(test.store.events.filter { $0.kind == "backup.nas" }.map(\.count) == [2])
    }

    /// The second failure is then saved together with the first one.
    @Test func twoEqualFailuresThatAreSavedTogetherAreOneEntry() async throws {
        let lab = try BackupLab()
        lab.connection.setMount(nil, of: lab.share)
        let test = LogTest()
        test.store.hang()
        let backups = lab.makeBackups(eventLog: test.log)
        await backups.backUp()
        await test.store.waitUntilItHangs()
        await backups.backUp()
        test.store.goOn()

        let logged = await entries(in: test)
        #expect(logged.map(\.count) == [2])
        #expect(logged.map(\.state) == [.failed])
    }

    @Test func anotherFailureASuccessOrADayInBetweenBeginsANewEntry() async throws {
        let lab = try BackupLab()
        let test = LogTest()
        let backups = lab.makeBackups(eventLog: test.log)
        func backUp(nasIsThere: Bool) async {
            lab.connection.setMount(nasIsThere ? lab.mount : nil, of: lab.share)
            await backups.backUp()
            await test.log.waitUntilSaved()
        }
        await backUp(nasIsThere: false)
        lab.files.intercept { call, _ in if call == .write { throw CatalogBackupError.nasFull } }
        await backUp(nasIsThere: true)
        lab.files.intercept(nil)
        await backUp(nasIsThere: true)
        await backUp(nasIsThere: false)
        test.clock.advance(by: 25 * 60 * 60 * 1_000)
        await backUp(nasIsThere: false)

        let logged = await entries(in: test)
        #expect(logged.map(\.state) == [.failed, .failed, .done, .failed, .failed])
        #expect(logged.map(\.count) == [1, 1, 1, 1, 1])
    }

    /// Each place counts its own, although both fail alike and take turns.
    @Test func eachPlaceCountsItsOwnFailures() async throws {
        let lab = try BackupLab()
        lab.settings.saveICloudCopies(ICloudCopyHistory(turnedOn: lab.clock.now))
        lab.files.intercept { call, _ in if call == .write { throw CatalogBackupError.noPermission } }
        lab.iCloud.setFailure(.noPermission)
        let test = LogTest()
        let backups = lab.makeBackups(eventLog: test.log)
        for _ in 1...2 {
            await backups.backUp()
            await test.log.waitUntilSaved()
        }

        let logged = await entries(in: test)
        #expect(logged.map(\.kind) == [.backupNAS, .backupICloud])
        #expect(logged.map(\.count) == [2, 2])
    }

    @Test func aCanceledCopyToICloudWasStopped() async throws {
        let lab = try BackupLab(choosesFolder: false)
        lab.settings.saveICloudCopies(ICloudCopyHistory(turnedOn: lab.clock.now))
        let test = LogTest()
        let gate = StalledReads()
        defer { gate.open() }
        lab.iCloud.setBeforeListing { try gate.block() }
        let backups = lab.makeBackups(eventLog: test.log)
        let backup = Task { await backups.backUp() }
        try await gate.waitForBlocked(1)
        backup.cancel()
        #expect(await !backup.value)

        let logged = await entries(in: test)
        #expect(logged.map(\.state) == [.stopped])
        #expect(logged.map(\.details.cause) == [nil])
    }

    @Test func aCanceledBackupWasStopped() async throws {
        let lab = try BackupLab()
        let test = LogTest()
        let gate = StalledReads()
        defer { gate.open() }
        lab.files.intercept { call, count in if call == .write, count == 1 { try gate.block() } }
        let backups = lab.makeBackups(eventLog: test.log)
        let backup = Task { await backups.backUp() }
        try await gate.waitForBlocked(1)
        backup.cancel()
        #expect(await !backup.value)

        let logged = await entries(in: test)
        #expect(logged.map(\.state) == [.stopped])
        #expect(logged.map(\.severity) == [.routine])
        #expect(logged.map(\.details.cause) == [nil])
    }

    /// System invariant S10.
    @Test(arguments: LogTrouble.allCases)
    func backupsAreTheSameWhateverIsWrongWithTheLog(trouble: LogTrouble) async throws {
        let (plain, logged) = (try BackupLab(), try BackupLab())
        for lab in [plain, logged] {
            lab.settings.saveICloudCopies(ICloudCopyHistory(turnedOn: lab.clock.now))
        }
        let test = LogTest()
        trouble.befall(test)
        let without = plain.makeBackups()
        let with = logged.makeBackups(eventLog: test.log)

        for _ in 1...2 {
            #expect(await without.backUp())
            #expect(await with.backUp())
        }
        // And one that fails.
        for lab in [plain, logged] {
            lab.files.intercept { call, _ in if call == .write { throw CatalogBackupError.nasFull } }
        }
        #expect(await !without.backUp())
        #expect(await !with.backUp())

        #expect(await with.status() == without.status())
        #expect(try logged.backupNames() == plain.backupNames())
        test.store.goOn()
    }
}
