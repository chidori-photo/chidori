// Covers features/catalog/catalog-backup.feature.
#if DEBUG
import Foundation
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// A time of a day in the Mac's own time zone, because days begin and end there.
private func day(_ day: Int, _ hour: Int = 12, _ minute: Int = 0) throws -> Date {
    try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: day, hour: hour, minute: minute)))
}

private func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }
private func fullDate(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .shortened) }

private let folder = PreviewFixtures.backupFolder

@Test func theLastDaysHaveWordsInsteadOfDates() throws {
    let now = try day(20, 0, 5)
    func words(_ date: Date) -> String? { CatalogBackupText.relativeDate(date, now: now) }
    #expect(try words(day(20, 0, 1)) == "today at \(time(day(20, 0, 1)))")
    #expect(try words(day(19, 23, 55)) == "yesterday at \(time(day(19, 23, 55)))", "it is another day, not 24 hours")
    #expect(try words(day(19, 0, 0)) == "yesterday at \(time(day(19, 0, 0)))")
    #expect(try words(day(18, 23, 59)) == "2 days ago")
    #expect(try words(day(17)) == "3 days ago")
    #expect(try words(day(14)) == "6 days ago")
    #expect(try words(day(13, 23)) == nil)
    #expect(try words(day(20, 0, 6)) == nil, "the Mac's clock was wrong")
}

@Test func aPlaceShowsItsLastBackup() throws {
    let now = try day(20)
    let status = try CatalogBackupStatus(folder: folder, lastBackup: day(20, 9))
    #expect(try CatalogBackupText.lastBackup(status, now: now) == "Today at \(time(day(20, 9)))")
    #expect(try CatalogBackupText.lastBackup(status, now: day(23)) == "3 days ago")
    #expect(try CatalogBackupText.lastBackup(status, now: day(28)) == fullDate(day(20, 9)))
    #expect(CatalogBackupText.lastBackup(CatalogBackupStatus(folder: folder), now: now) == "None yet")
    let copy = try ICloudCopyStatus(isOn: true, lastCopy: day(19, 9), upload: .waiting)
    #expect(try CatalogBackupText.lastICloudCopy(copy, now: now)
        == "Yesterday at \(time(day(19, 9))), not uploaded yet")
}

@Test func theStatusIsAboutEveryChosenPlace() throws {
    let now = try day(20)
    func expect(
        _ status: CatalogBackupStatus, _ kind: MessageKind, _ text: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let found = CatalogBackupText.settingsStatus(status, now: now)
        #expect(found.kind == kind, sourceLocation: sourceLocation)
        #expect(found.text == text, sourceLocation: sourceLocation)
    }
    let (early, late) = (try day(19, 9), try day(20, 11))
    let copied = ICloudCopyStatus(isOn: true, lastCopy: late, upload: .waiting)
    expect(CatalogBackupStatus(folder: folder, lastBackup: late), .done, "Backed up today at \(time(late))")
    expect(CatalogBackupStatus(folder: folder, lastBackup: late, iCloud: copied), .done, "Backed up today at \(time(late))")
    // What was added since is only in one of them.
    expect(CatalogBackupStatus(folder: folder, lastBackup: early, iCloud: copied), .done,
           "Backed up yesterday at \(time(early))")
    var status = CatalogBackupStatus(folder: folder, lastBackup: late, iCloud: copied)
    status.iCloud.lastCopy = early
    expect(status, .done, "Backed up yesterday at \(time(early))")

    // The first backup is made by itself.
    expect(CatalogBackupStatus(folder: folder), .waiting,
           "There is no backup in the folder yet. chidori makes one by itself.")
    expect(CatalogBackupStatus(folder: folder, lastBackup: late, iCloud: ICloudCopyStatus(isOn: true)), .waiting,
           "There is no backup in iCloud Drive yet. chidori makes one by itself.")
    expect(CatalogBackupStatus(folder: folder, iCloud: ICloudCopyStatus(isOn: true)), .waiting,
           "There is no backup in the folder or in iCloud Drive yet. chidori makes one by itself.")

    expect(CatalogBackupStatus(folder: nil), .problem, CatalogBackupText.noFolder)
    expect(CatalogBackupStatus(folder: nil, iCloud: copied), .problem, CatalogBackupText.noFolderButICloud)

    // Not a problem yet, but the reason why there is no new backup.
    let away = CatalogBackupStatus(folder: folder, lastBackup: late, failure: .notConnected, iCloud: copied)
    expect(away, .volumeAway, CatalogBackupText.failureText(.notConnected, away))
    status = away
    status.iCloud.upload = .iCloudFull
    let iCloudFull = try #require(CatalogBackupText.iCloudProblem(status.iCloud))
    expect(status, .problem, "\(CatalogBackupText.failureText(.notConnected, away)) \(iCloudFull)")
    status.failure = .nasFull
    expect(status, .problem, "\(CatalogBackupText.failureText(.nasFull, status)) \(iCloudFull)")

    let old = try CatalogBackupStatus(folder: folder, lastBackup: day(16), isOverdue: true)
    expect(old, .problem, "The last backup of your catalog is from 4 days ago.")
    // The tooltip.
    #expect(try CatalogBackupText.settingsStatus(old, now: nil).text
        == "The last backup of your catalog is from \(fullDate(day(16))).")
    #expect(CatalogBackupText.settingsStatus(CatalogBackupStatus(folder: folder, lastBackup: late), now: nil).text
        == "Backed up on \(fullDate(late))")
}

@MainActor
private func makeModel(_ status: CatalogBackupStatus) -> AppModel {
    let model = PreviewFixtures.makeModel()
    model.catalogBackupStatus = status
    return model
}

/// VoiceOver goes from top to bottom.
@MainActor
@Test func theSettingsBeginWithTheStatus() throws {
    let now = try day(20)
    let statuses = try [
        CatalogBackupStatus(folder: folder, lastBackup: day(20, 9)),
        CatalogBackupStatus(folder: nil),
        CatalogBackupStatus(
            folder: folder, lastBackup: day(16), isOverdue: true, failure: .notConnected,
            iCloud: ICloudCopyStatus(isOn: true, lastCopy: day(20, 9), upload: .iCloudFull)),
    ]
    for status in statuses {
        let window = OffscreenWindow(BackupSettings(model: makeModel(status), now: { now }))
        defer { window.close() }
        let expected = CatalogBackupText.settingsStatus(status, now: now)
        let texts = window.spokenNames(.staticText)
        #expect(texts.first == expected.kind.spoken(expected.text))
        #expect(texts.filter { $0.contains(expected.text) }.count == 1, "said once")
        let buttons = status.folder == nil
            ? ["Show Backups in Finder", "How to Restore", "Choose Backup Folder…"]
            : ["Back Up Now", "Show Backups in Finder", "How to Restore", "Choose Backup Folder…"]
        #expect(window.spokenNames(.button) == buttons)
    }
}

@MainActor
@Test func theSettingsSayWhatIsBackedUpAndWhatStays() throws {
    let window = OffscreenWindow(BackupSettings(model: makeModel(CatalogBackupStatus(folder: folder, lastBackup: .now))))
    defer { window.close() }
    let texts = window.spokenNames(.staticText)
    #expect(texts.contains { $0.contains("keywords, color labels and everything else in the catalog") })
    #expect(texts.contains { $0.contains("Turning this off keeps the existing copies.") })
    #expect(!texts.contains { $0.contains("Your labels") })
}

/// The settings can stay open for days, while nothing else about the backups changes.
@MainActor
@Test(.timeLimit(.minutes(5)))
func atMidnightTodayBecomesYesterday() async throws {
    let backup = try day(20, 9)
    var now = try day(20, 23, 59)
    let window = OffscreenWindow(BackupSettings(
        model: makeModel(CatalogBackupStatus(folder: folder, lastBackup: backup)), now: { now }))
    defer { window.close() }
    #expect(window.spokenNames(.staticText).first == "Backed up today at \(time(backup))")

    now = try day(21, 0, 0)
    NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
    let yesterday = "Backed up yesterday at \(time(backup))"
    await waitUntil { window.spokenNames(.staticText).first == yesterday }
    #expect(window.spokenNames(.staticText).first == yesterday)
}

extension WindowTests {
    @Test func theStateOfTheICloudCopyFitsOnItsLine() async throws {
        // As wide as they get: tomorrow it is "2 days ago", and after a week the full date.
        for (date, now) in [(try day(20, 22, 58), try day(21)), (try day(20, 22, 58), try day(30))] {
            let copy = ICloudCopyStatus(isOn: true, lastCopy: date, upload: .waiting)
            let model = makeModel(CatalogBackupStatus(folder: folder, lastBackup: date, iCloud: copy))
            let drawn = try await DrawnView(
                Form { CatalogBackupSettingsView(model: model, now: { now }) }.formStyle(.grouped),
                width: SettingsView.width, height: 760, .aqua)
            defer { drawn.close() }
            let state = try #require(drawn.textsInPanel(named: CatalogBackupText.lastICloudCopy(copy, now: now)).first)
            let line = try #require(drawn.textsInPanel(named: "Last backup").first)
            #expect(state.height == line.height)
        }
    }
}
#endif
