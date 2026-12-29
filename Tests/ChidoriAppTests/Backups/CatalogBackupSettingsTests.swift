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

@Test func theStatusIsAboutEveryPlaceThatIsOn() throws {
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
    let copied = ICloudCopyStatus(isOn: true, lastCopy: late, upload: .done, lastUploaded: late)
    expect(CatalogBackupStatus(folder: folder, lastBackup: late), .done, "Backed up today at \(time(late))")
    expect(CatalogBackupStatus(folder: folder, lastBackup: late, iCloud: copied), .done, "Backed up today at \(time(late))")
    // What was added since is only in one of them.
    expect(CatalogBackupStatus(folder: folder, lastBackup: early, iCloud: copied), .done,
           "Backed up yesterday at \(time(early))")
    // The newer copy hasn't left the Mac.
    var status = CatalogBackupStatus(folder: folder, lastBackup: late, iCloud: copied)
    status.iCloud.upload = .waiting
    status.iCloud.lastUploaded = early
    expect(status, .done, "Backed up yesterday at \(time(early))")

    // The first backup is made by itself.
    expect(CatalogBackupStatus(folder: folder), .waiting,
           "There is no backup in the folder yet. chidori makes one by itself.")
    expect(CatalogBackupStatus(folder: folder, lastBackup: late, iCloud: ICloudCopyStatus(isOn: true)), .waiting,
           "There is no backup in iCloud Drive yet. chidori makes one by itself.")
    expect(CatalogBackupStatus(folder: folder, iCloud: ICloudCopyStatus(isOn: true)), .waiting,
           "There is no backup in the folder or in iCloud Drive yet. chidori makes one by itself.")

    expect(CatalogBackupStatus(folder: nil), .problem, CatalogBackupText.noFolder)
    expect(CatalogBackupStatus(folder: nil, iCloud: copied), .done, "Backed up today at \(time(late))")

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
    expect(old, .problem, "The last backup of your catalog in the folder is from 4 days ago.")
    // The tooltip.
    #expect(try CatalogBackupText.settingsStatus(old, now: nil).text
        == "The last backup of your catalog in the folder is from \(fullDate(day(16))).")
    #expect(CatalogBackupText.settingsStatus(CatalogBackupStatus(folder: folder, lastBackup: late), now: nil).text
        == "Backed up on \(fullDate(late))")
}

/// Until then it would be lost together with the Mac.
@Test func aCopyInICloudDriveIsABackupOnlyOnceItIsUploaded() throws {
    let now = try day(20)
    let late = try day(20, 11)
    let notUploaded = "The copy in iCloud Drive isn't uploaded yet. macOS does that by itself."
    for upload in [nil, .waiting] as [ICloudUpload?] {
        let copied = ICloudCopyStatus(isOn: true, lastCopy: late, upload: upload)
        for (status, text) in [
            (CatalogBackupStatus(folder: folder, isFolderOff: true, lastBackup: late, iCloud: copied), notUploaded),
            (CatalogBackupStatus(folder: folder, lastBackup: late, iCloud: copied), notUploaded),
            (CatalogBackupStatus(folder: folder, iCloud: copied),
             "There is no backup in the folder yet. chidori makes one by itself. \(notUploaded)"),
        ] {
            let found = CatalogBackupText.settingsStatus(status, now: now)
            #expect(found.kind == .waiting)
            #expect(found.text == text)
        }
    }
    let earlier = try ICloudCopyStatus(isOn: true, lastCopy: late, upload: .waiting, lastUploaded: day(18))
    #expect(CatalogBackupText.settingsStatus(CatalogBackupStatus(folder: nil, iCloud: earlier), now: now).text
        == "Backed up 2 days ago")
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

/// As in the Settings window, where macOS draws switches instead of check boxes.
struct BackupForm: View {
    let model: AppModel

    var body: some View {
        Form { CatalogBackupSettingsView(model: model) }
            .formStyle(.grouped)
            .frame(width: SettingsView.width)
    }
}

private struct Places {
    let folder: Bool
    let iCloud: Bool
    /// What the settings say while each has a backup, the folder an older one.
    let kind: MessageKind
    let text: String
}

private func fourPlaces(_ early: Date, _ late: Date) -> [Places] {
    [
        Places(folder: true, iCloud: true, kind: .done, text: "Backed up yesterday at \(time(early))"),
        Places(folder: true, iCloud: false, kind: .done, text: "Backed up yesterday at \(time(early))"),
        Places(folder: false, iCloud: true, kind: .done, text: "Backed up today at \(time(late))"),
        Places(folder: false, iCloud: false, kind: .problem, text: CatalogBackupText.bothOff),
    ]
}

/// Settings, the details and the menu agree.
@MainActor
@Test func onlyPlacesThatAreOnCountAndWhatIsKnownOfTheOthersStays() throws {
    let (now, early, late) = (try day(20), try day(19, 9), try day(20, 11))
    for places in fourPlaces(early, late) {
        let isAnyOn = places.folder || places.iCloud
        let model = makeModel(CatalogBackupStatus(
            folder: folder, isFolderOff: !places.folder, lastBackup: early, lastBackupDuration: 252,
            iCloud: ICloudCopyStatus(
                isOn: places.iCloud, lastCopy: late, lastCopyDuration: 2, lastUploaded: places.iCloud ? late : nil)))
        let window = OffscreenWindow(BackupSettings(model: model, now: { now }))
        defer { window.close() }
        let texts = window.spokenNames(.staticText)
        #expect(texts.first == places.kind.spoken(places.text))
        let form = OffscreenWindow(BackupForm(model: model))
        defer { form.close() }
        #expect(form.switches().map { $0.state == .on } == [places.folder, places.iCloud])
        #expect(window.spokenNames(.button).contains("Back Up Now") == isAnyOn)
        #expect(model.canBackUpCatalog == isAnyOn)
        #expect(window.spokenNames(.button).contains("Show Backups in Finder"))
        // What is kept is there all the same.
        for text in [
            CatalogBackupText.folder(try #require(folder)), "Yesterday at \(time(early))", "Today at \(time(late))",
            "4 min, 12 sec", "2 sec, without the upload",
        ] {
            #expect(texts.contains(text), "\(text) in \(texts)")
        }

        let details = model.libraryProblems(in: model.currentSnapshot).backups
        #expect(details == (isAnyOn ? nil : CatalogBackupText.bothOff))
        let buttons = OffscreenWindow(CatalogBackupNoticeButtons(model: model))
        defer { buttons.close() }
        #expect(buttons.spokenNames(.button) == (isAnyOn ? ["Back Up Now"] : ["Open Settings…"]))
    }
}

/// Each says only what is about itself.
@Test func aPlaceThatIsOffCausesNoMessageAndHidesNone() throws {
    let old = try day(10)
    func problems(folder isFolderOn: Bool, iCloud isICloudOn: Bool) -> [String] {
        CatalogBackupText.problems(CatalogBackupStatus(
            folder: folder, isFolderOff: !isFolderOn, lastBackup: old, isOverdue: isFolderOn,
            failure: isFolderOn ? .nasFull : nil,
            iCloud: ICloudCopyStatus(
                isOn: isICloudOn, lastCopy: old, lastUploaded: isICloudOn ? old : nil, isOverdue: isICloudOn,
                failure: isICloudOn ? .noPermission : nil)))
    }
    let both = problems(folder: true, iCloud: true)
    try #require(both.count == 2)
    #expect(both[0].contains("enough space on the NAS") && both[1].contains("no permission"))
    #expect(problems(folder: true, iCloud: false) == [both[0]])
    #expect(problems(folder: false, iCloud: true) == [both[1]])
    #expect(problems(folder: false, iCloud: false) == [CatalogBackupText.bothOff])
}

@Test func aPlaceWithoutABackupIsOnlyWaitedForWhileItIsOn() {
    func text(folderOff: Bool, iCloud: Bool) -> String {
        CatalogBackupText.settingsStatus(
            CatalogBackupStatus(folder: folder, isFolderOff: folderOff, iCloud: ICloudCopyStatus(isOn: iCloud)), now: nil).text
    }
    #expect(text(folderOff: true, iCloud: true) == "There is no backup in iCloud Drive yet. chidori makes one by itself.")
    #expect(text(folderOff: false, iCloud: false) == "There is no backup in the folder yet. chidori makes one by itself.")
    #expect(text(folderOff: true, iCloud: false) == CatalogBackupText.bothOff)
}

@Test func howLongABackupTookIsShownInWords() {
    #expect(CatalogBackupText.duration(0.4) == "Less than a second")
    #expect(CatalogBackupText.duration(1.4) == "1 sec")
    #expect(CatalogBackupText.duration(252.3) == "4 min, 12 sec")
    #expect(CatalogBackupText.duration(3_900) == "1 hr, 5 min")
    #expect(CatalogBackupText.iCloudDuration(2) == "2 sec, without the upload")
}

/// One from before chidori measured it has none.
@MainActor
@Test func nothingIsSaidAboutATimeThatWasNotMeasured() throws {
    let window = OffscreenWindow(BackupSettings(model: makeModel(CatalogBackupStatus(
        folder: folder, lastBackup: .now, iCloud: ICloudCopyStatus(isOn: true, lastCopy: .now)))))
    defer { window.close() }
    let texts = window.spokenNames(.staticText)
    #expect(texts.contains("Last backup") && texts.contains("Last copy"))
    #expect(!texts.contains("Time taken"))
}

/// iCloud Drive can have the copies of another Mac.
@MainActor
@Test func theBackupsCanBeShownBeforeThereIsALibrary() throws {
    let model = makeModel(CatalogBackupStatus(folder: nil))
    model.libraryState = .noRootFolder
    let window = OffscreenWindow(BackupSettings(model: model))
    defer { window.close() }
    #expect(window.spokenNames(.button).prefix(2) == ["Show Backups in Finder", "How to Restore"])
    // But there is nothing to back up.
    let form = OffscreenWindow(BackupForm(model: model))
    defer { form.close() }
    #expect(form.switches().map(\.isEnabled) == [false, false])
}

@MainActor
@Test func theSettingsSayWhatIsBackedUpAndWhatStays() throws {
    let window = OffscreenWindow(BackupSettings(model: makeModel(CatalogBackupStatus(folder: folder, lastBackup: .now))))
    defer { window.close() }
    let texts = window.spokenNames(.staticText)
    #expect(texts.contains { $0.contains("keywords, color labels and everything else in the catalog") })
    #expect(
        texts.filter { $0.contains("from today, the newest of each of the four days before and the one with the most labels, ratings, keywords and smart collections") }.count == 2,
        "in both places")
    #expect(texts.contains { $0.contains("Turning this off keeps the folder and its backups.") })
    #expect(texts.contains { $0.contains("Turning this off keeps the existing copies.") })
    #expect(texts.contains { $0.contains("macOS uploads them afterwards") })
    #expect(!texts.contains { $0.contains("Your labels") })
}

@MainActor
@Test func theTooltipsHaveTheFullDates() throws {
    let (backup, copy) = (try day(16, 9), try day(18, 9))
    let now = try day(18, 10)
    let window = OffscreenWindow(BackupSettings(
        model: makeModel(CatalogBackupStatus(
            folder: folder, lastBackup: backup,
            iCloud: ICloudCopyStatus(isOn: true, lastCopy: copy, upload: .done, lastUploaded: copy))),
        now: { now }))
    defer { window.close() }
    #expect(window.spokenNames(.staticText).first == "Backed up 2 days ago")
    let tooltips = window.tooltips()
    for text in ["Backed up on \(fullDate(backup))", fullDate(backup), fullDate(copy)] {
        #expect(tooltips.contains(text), "\(text) in \(tooltips)")
    }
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
    /// macOS would put a long text below its title, or on two lines.
    @Test func aLongFolderAndTheStateOfTheICloudCopyFitOnTheirLines() async throws {
        let long = FolderLocation(
            volumeIdentity: try #require(VolumeIdentity(networkServer: "server.local", share: "Some Share")),
            relativePath: try RelativePath("Backups of this Mac/Applications/Chidori Catalog"))
        // As wide as the dates get: tomorrow it is "2 days ago", and after a week the full date.
        for (date, now) in [(try day(20, 22, 58), try day(21)), (try day(20, 22, 58), try day(30))] {
            let copy = ICloudCopyStatus(isOn: true, lastCopy: date, upload: .waiting)
            let model = makeModel(CatalogBackupStatus(folder: long, lastBackup: date, iCloud: copy))
            let drawn = try await DrawnView(
                Form { CatalogBackupSettingsView(model: model, now: { now }) }.formStyle(.grouped),
                width: SettingsView.width, height: 760, .aqua)
            defer { drawn.close() }
            let texts = drawn.texts()
            for (title, text) in [
                ("Folder", CatalogBackupText.folder(long)), ("Last copy", CatalogBackupText.lastICloudCopy(copy, now: now)),
            ] {
                let title = try #require(texts.first { $0.text == title })
                let text = try #require(texts.first { $0.text == text })
                #expect(text.frame.minY == title.frame.minY, "\(text.text)")
                #expect(text.frame.height == title.frame.height, "\(text.text)")
            }
        }
    }
}
#endif
