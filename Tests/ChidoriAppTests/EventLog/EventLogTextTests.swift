// Covers features/app/find-in-event-log.feature: what an entry says.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let harbor = LoggedFolder(path: "Library/Harbor", id: 7)

private func changed(
    _ action: UndoHistory.Action?, _ count: Int, changes: Int = 1, in folder: LoggedFolder? = harbor,
    keyword: String? = nil, newName: String? = nil
) -> ChangedPhotos {
    ChangedPhotos(
        action: action.map(LoggedAction.init), photoCount: count, changeCount: changes, folder: folder, firstChange: 1,
        lastChange: changes, keyword: keyword, newName: newName)
}

private func undone(_ action: UndoHistory.Action, _ count: Int, leftOut: Int = 0, keyword: String? = nil) -> TakenBackChange {
    TakenBackChange(
        action: LoggedAction(action), photoCount: count, leftOutCount: leftOut, changedNothing: count == 0,
        folder: harbor, change: 1, keyword: keyword)
}

/// A red label that was given to `all` folders.
private func undone(folders count: Int, of all: Int, leftOut: Int = 0) -> TakenBackChange {
    TakenBackChange(
        action: LoggedAction(.labelFolders(.red, count: all)), photoCount: 0, folderCount: count, leftOutCount: leftOut,
        changedNothing: count == 0, folder: harbor, change: 1)
}

@Suite struct EventLogTextTests {
    private let texts = EventLogText(labels: .colors)

    @Test(arguments: [
        (.labels(changed(.setLabel(.red), 240)), "Red label for 240 photos."),
        (.labels(changed(.removeLabel, 1)), "Label removed from 1 photo."),
        (.labels(changed(nil, 9, changes: 9, in: nil)), "Labels changed for 9 photos."),
        (.ratings(changed(.rate(.stars(.three)), 2)), "3 stars for 2 photos."),
        (.ratings(changed(.rate(.rejected), 2)), "Rejected 2 photos."),
        (.ratings(changed(.rate(.unrated), 2)), "Rating removed from 2 photos."),
        (.keywords(changed(.addKeywords(count: 2), 1_200)), "Added 2 keywords to 1,200 photos."),
        (.keywords(changed(.removeKeyword, 1)), "Removed a keyword from 1 photo."),
        (.keywords(changed(.moveKeywords(count: 1), 0, in: nil)), "Moved a keyword."),
        (.keywords(changed(.renameKeyword, 0, in: nil, keyword: "Lake", newName: "Sea")),
         "Renamed the keyword “Lake” to “Sea”."),
        (.keywords(changed(.deleteKeyword, 3, in: nil, keyword: "Sea")), "Deleted the keyword “Sea”, which 3 photos had."),
        (.keywords(changed(nil, 3, changes: 4)), "Changed the keywords of 3 photos."),
        (.folderLabels(ChangedFolders(action: .init(.labelFolders(.red, count: 1)), folder: harbor, change: 1)),
         "Red label for 1 folder."),
        (.folderLabels(ChangedFolders(action: .init(.labelFolders(nil, count: 3)), folder: nil, change: 1)),
         "Label removed from 3 folders."),
        (.collections(ChangedCollection(action: .init(.collections(.create, isFolder: true)), name: "Trips", change: 1)),
         "Made the collection folder “Trips”."),
        (.collections(ChangedCollection(action: .init(.collections(.duplicate, isFolder: false)), name: "Italy copy", change: 1)),
         "Duplicated a smart collection as “Italy copy”."),
        (.collections(ChangedCollection(action: .init(.collections(.move, isFolder: false)), name: "Italy", change: 1)),
         "Moved the smart collection “Italy”."),
        (.collections(ChangedCollection(
            action: .init(.collections(.rename, isFolder: false)), name: "Italy", newName: "Rome", change: 1)),
         "Renamed the smart collection “Italy” to “Rome”."),
        (.collections(ChangedCollection(
            action: .init(.collections(.edit, isFolder: false)), name: "Italy", newName: "Rome", change: 1)),
         "Edited the smart collection “Italy”, now “Rome”."),
        (.collections(ChangedCollection(action: .init(.collections(.delete, isFolder: false)), name: nil, change: 1)),
         "Deleted the smart collection."),
        (.undo(TakenBackChange(
            action: .init(.collections(.delete, isFolder: false)), photoCount: 0, leftOutCount: 0, changedNothing: false,
            folder: nil, change: 1, collection: "Italy")),
         "Undid “Delete Smart Collection”, “Italy”."),
        (.undo(undone(.setLabel(.red), 238, leftOut: 2)),
         "Undid “Set Red Label” for 238 photos. 2 photos were left out."),
        (.redo(undone(.rate(.rejected), 1)), "Redid “Reject” for 1 photo."),
        (.undo(undone(.setLabel(.red), 0, leftOut: 1)),
         "Couldn't undo “Set Red Label”. 1 photo was left out."),
        (.undo(undone(folders: 1, of: 1)), "Undid “Set Red Label on Folder”."),
        (.redo(undone(folders: 2, of: 2)), "Redid “Set Red Label on 2 Folders”."),
        (.undo(undone(folders: 2, of: 3, leftOut: 1)),
         "Undid “Set Red Label on 3 Folders” for 2 folders. 1 folder was left out."),
        (.undo(undone(folders: 0, of: 3, leftOut: 3)),
         "Couldn't undo “Set Red Label on 3 Folders”. 3 folders were left out."),
        (.opened(ChidoriStart(version: "0.3.0", catalogNumber: 16, updatedFrom: "0.2.2")),
         "Opened chidori 0.3.0, catalog v16. Updated from 0.2.2."),
        (.opened(ChidoriStart(version: nil, catalogNumber: 16)), "Opened a development build, catalog v16."),
        (.quit, "Quit chidori."),
        (.entriesMissing(MissingEntries(count: 1)), "1 entry is missing, because it couldn't be saved."),
        (.entriesMissing(MissingEntries(count: nil)),
         "All earlier entries are gone, because the file of the event log was damaged."),
    ] as [(LoggedEvent, String)])
    func eachEventHasAPlainText(event: LoggedEvent, text: String) {
        #expect(texts.text(for: EventLogEntry(id: 1, event)) == text)
    }

    @Test func goingThroughPhotosSaysHowLongItTook() {
        func text(_ changes: Int, _ seconds: Int64) -> String {
            texts.text(for: EventLogEntry(
                id: 1, .ratings(changed(nil, 214, changes: changes)), startedAt: 0, lastAt: seconds * 1_000))
        }
        #expect(text(219, 12 * 60 + 20) == "Rated 214 photos within 12 min.")
        #expect(text(219, 59) == "Rated 214 photos.")
    }

    /// The names that the user gave the labels are what he knows them by.
    @Test func aLabelHasTheNameOfTheUser() throws {
        let names = try LabelNames().naming(.red, LabelName("To print"))
        let texts = EventLogText(labels: ColorLabelText(names: names))
        #expect(texts.text(for: EventLogEntry(id: 1, .labels(changed(.setLabel(.red), 2, in: nil))))
            == "To print (red label) for 2 photos.")
        #expect(texts.text(for: EventLogEntry(id: 1, .undo(undone(.setLabel(.red), 2))))
            == "Undid “Set Label ‘To print’” for 2 photos.")
    }

    @Test func whatANewerVersionWroteIsShownAsItIs() {
        let known = EventLogEntry(id: 1, .quit, others: ["reason": "update", "after": "3"])
        #expect(texts.text(for: known) == "Quit chidori. after: 3. reason: update.")
        let paused = EventLogEntry(
            id: 1, .quit, state: EventState(rawValue: "paused"), severity: EventSeverity(rawValue: 3))
        #expect(texts.text(for: paused) == "Quit chidori. State: paused. Level: 3.")
        let row = EventLogRow(id: 1, event: StoredEvent(
            startedAt: 0, endedAt: nil, lastAt: 0, state: .interrupted, severity: .error, run: 1, kind: "changes.crop",
            contents: #"{"photos":2}"#))
        let shown = ShownEvent(EventLogEntry(row), texts: texts)
        #expect(shown.text == "This version of chidori doesn't know this event: changes.crop {\"photos\":2} "
            + "chidori ended before it was done.")
        #expect(shown.category == .changes && shown.kind == "My Changes")
    }

    @Test(arguments: [
        (LoggedIndexJob(folderCount: 12, indexedCount: 12, photoCount: 3_400), 252, EventState.done,
         "Indexed 12 folders with 3,400 photos in 4 min, 12 sec."),
        (LoggedIndexJob(folderCount: 12, indexedCount: 10, photoCount: 3_400, failedCount: 2), 252, .done,
         "Indexed 10 of 12 folders with 3,400 photos in 4 min, 12 sec. 2 folders couldn't be read."),
        (LoggedIndexJob(folderCount: 12, indexedCount: 5, photoCount: 900), 60, .stopped,
         "Indexed 5 of 12 folders with 900 photos in 1 min. Stopped."),
        (LoggedIndexJob(folderCount: 2, indexedCount: 1, photoCount: 1, cause: "volumeDisconnected"), 0, .failed,
         "Indexed 1 of 2 folders with 1 photo. Failed: the volume disconnected."),
        (LoggedIndexJob(
            folderCount: 13, indexedCount: 1, photoCount: 0, failedCount: 5, cause: "tooManyFailures"), 0, .failed,
         "Indexed 1 of 13 folders with 0 photos. 5 folders couldn't be read. "
            + "Failed: several folders in a row couldn't be read."),
        (LoggedIndexJob(folderCount: 1, cause: "other", error: "invalidStoredData"), 0, .failed,
         "Indexed 0 of 1 folder with 0 photos. Failed: invalidStoredData."),
        // A cause of a newer version.
        (LoggedIndexJob(folderCount: 1, cause: "cosmicRays"), 0, .failed,
         "Indexed 0 of 1 folder with 0 photos. Failed: cosmicRays."),
        (LoggedIndexJob(), 0, .running, "Indexing. Still running."),
        (LoggedIndexJob(), 0, .interrupted, "Indexing. chidori ended before it was done."),
        (LoggedIndexJob(isResumed: true, folderCount: 1, indexedCount: 1, photoCount: 2), 0, .done,
         "Indexed 1 folder with 2 photos. It went on with an earlier job."),
        (LoggedIndexJob(isAutomatic: true, folderCount: 1, indexedCount: 1, photoCount: 2), 0, .done,
         "Indexed 1 folder with 2 photos. chidori started it for new folders."),
    ] as [(LoggedIndexJob, Int64, EventState, String)])
    func anIndexJobSaysHowFarItCameAndHowLongItTook(
        job: LoggedIndexJob, seconds: Int64, state: EventState, text: String
    ) {
        var job = job
        job.seconds = Double(seconds)
        let entry = EventLogEntry(
            id: 1, startedAt: 0, endedAt: seconds * 1_000, lastAt: seconds * 1_000, state: state, severity: .routine,
            count: 1, contents: .known(.indexJob(job), others: [:]))
        #expect(texts.text(for: entry) == text)
    }

    @Test func indexingHasACategoryOfItsOwn() {
        #expect(EventLogText.name(of: EventCategory.check) == "Checks and Indexing")
    }

    @Test(arguments: [
        (true, LoggedBackup(
            byteCount: 1_200_000_000, seconds: 320,
            parts: [.init(.copying, seconds: 20), .init(.sending, seconds: 150), .init(.readingBack, seconds: 150)]),
         .done, "Backed up to the NAS: 1.2 GB in 5 min, 20 sec "
            + "(copying 20 sec, sending 2 min, 30 sec, reading back 2 min, 30 sec)."),
        (false, LoggedBackup(
            byteCount: 1_200_000_000, seconds: 21,
            parts: [.init(.copying, seconds: 20), .init(.copyingToICloud, seconds: 1)]),
         .done, "Copied to iCloud Drive: 1.2 GB in 21 sec (copying 20 sec, into iCloud Drive 1 sec)."),
        // Under a second, there is no time to tell.
        (true, LoggedBackup(byteCount: 4_096, seconds: 0, parts: [.init(.sending, seconds: 0)]),
         .done, "Backed up to the NAS: 4 kB."),
        (true, LoggedBackup(cause: "nasFull"), .failed, "Backup to the NAS. Failed: the NAS is full."),
        (true, LoggedBackup(cause: "noPermission"), .failed,
         "Backup to the NAS. Failed: chidori may not write to the backup folder."),
        (false, LoggedBackup(cause: "noPermission"), .failed,
         "Copy to iCloud Drive. Failed: chidori may not use iCloud Drive."),
        (false, LoggedBackup(cause: "unavailable"), .failed,
         "Copy to iCloud Drive. Failed: iCloud Drive is off, or nobody is signed in."),
        (true, LoggedBackup(part: "sending"), .running, "Backing up to the NAS, now sending. Still running."),
        (false, LoggedBackup(), .running, "Copying to iCloud Drive. Still running."),
        (true, LoggedBackup(), .stopped, "Backup to the NAS. Stopped."),
        (false, LoggedBackup(), .interrupted, "Copy to iCloud Drive. chidori ended before it was done."),
    ] as [(Bool, LoggedBackup, EventState, String)])
    func aBackupSaysHowLargeItWasAndHowLongItTookOrWhyNot(
        isOnNAS: Bool, backup: LoggedBackup, state: EventState, text: String
    ) {
        let entry = EventLogEntry(
            id: 1, startedAt: 0, endedAt: 0, lastAt: 0, state: state, severity: .routine, count: 1,
            contents: .known(isOnNAS ? .backupToNAS(backup) : .backupToICloud(backup), others: [:]))
        #expect(texts.text(for: entry) == text)
    }

    @Test func backupsHaveACategoryOfTheirOwn() {
        #expect(EventLogText.name(of: EventCategory.backup) == "Backups")
    }

    /// Also when midnight was a moment ago. The year is only there if it is another one.
    @Test(arguments: [
        ("2026-12-29T00:00:00Z", "Today"), ("2026-12-28T00:00:00Z", "Yesterday"),
        ("2026-12-27T00:00:00Z", "Sunday, December 27"), ("2026-01-01T00:00:00Z", "Thursday, January 1"),
        ("2025-12-28T00:00:00Z", "Sunday, December 28, 2025"),
        // The clock was set back since.
        ("2026-12-30T00:00:00Z", "Wednesday, December 30"),
    ])
    func eachDayHasAHeading(day: String, expected: String) throws {
        var calendar = Calendar(identifier: .gregorian)
        (calendar.timeZone, calendar.locale) = (.gmt, Locale(identifier: "en_US"))
        let day = try Date(day, strategy: .iso8601)
        for today in try ["2026-12-29T00:00:00Z", "2026-12-29T23:59:59Z"].map({ try Date($0, strategy: .iso8601) }) {
            #expect(EventLogText.heading(for: day, today: today, calendar: calendar) == expected)
        }
    }

    @Test(arguments: [
        (4, nil, true, "4 entries"), (1, nil, true, "1 entry"), (4, 340, true, "4 of 340 entries"),
        (1, 340, false, "1 of 340 entries…"), (0, 1, true, "0 of 1 entry"),
    ] as [(Int, Int?, Bool, String)])
    func theNumberSaysOfHowMany(count: Int, total: Int?, isComplete: Bool, expected: String) {
        #expect(EventLogText.count(count, of: total, isComplete: isComplete) == expected)
    }

    /// The day is there once, and two times only if it took a while.
    @Test func anEntrySaysWhenItBeganAndEnded() {
        let start: Int64 = 1_000_000_020_000
        func span(to end: Int64?) -> String {
            EventLogText.span(of: ShownEvent(EventLogEntry(
                id: 1, startedAt: start, endedAt: end, lastAt: end ?? start, state: .done, severity: .routine, count: 1,
                contents: .known(.quit, others: [:])), texts: texts))
        }
        let (moment, minutes) = (span(to: start), span(to: start + 12 * 60_000))
        #expect(moment.ranges(of: "2001").count == 1 && moment.ranges(of: ":").count == 1, "\(moment)")
        #expect(minutes.ranges(of: "2001").count == 1 && minutes.ranges(of: ":").count == 2, "\(minutes)")
        #expect(span(to: start - 60_000) == moment, "the clock was set back meanwhile")
        #expect(span(to: nil).hasPrefix("Began "))
    }

    /// Only for a warning or an error, and only if there is something to do.
    @Test func whatToDoIsSaidOnlyIfThereIsSomething() {
        func advice(_ contents: EventLogEntry.Contents, _ severity: EventSeverity) -> String? {
            ShownEvent(EventLogEntry(
                id: 1, startedAt: 0, endedAt: 0, lastAt: 0, state: .done, severity: severity, count: 1, contents: contents),
                texts: texts).advice
        }
        #expect(advice(.unknown(kind: "nas.away", json: "{}"), .error)?.contains("newer version") == true)
        #expect(advice(.unknown(kind: "nas.away", json: "{}"), .routine) == nil)
        #expect(advice(.unknown(kind: "changes.labels", json: "{}"), .error) == nil, "it is damaged, not new")
        #expect(advice(.known(.notQuit(UnfinishedRun(lastHeardOf: 0)), others: [:]), .warning) == nil)
        #expect(advice(.known(.entriesMissing(MissingEntries(count: 2)), others: [:]), .warning) == nil)
    }

    @Test func aCopiedEntryHasItsDayAndTheWholePath() {
        let shown = ShownEvent(EventLogEntry(id: 1, .labels(changed(.setLabel(.red), 2)), startedAt: 1_000_000_000_000), texts: texts)
        let columns = shown.copiedText.split(separator: "\t", omittingEmptySubsequences: false)
        #expect(columns.first?.contains("2001") == true)
        #expect(columns.dropFirst() == ["My Changes", "", "Red label for 2 photos.", "Library/Harbor"])
    }

    @Test func copiedEntriesGoIntoColumns() {
        let shown = ShownEvent(EventLogEntry(id: 1, .entriesMissing(MissingEntries(count: 2))), texts: texts)
        #expect(shown.copiedText.split(separator: "\t").dropFirst() == [
            "chidori", "Warning", "2 entries are missing, because they couldn't be saved.",
        ])
    }
}
