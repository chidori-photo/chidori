// Covers features/app/find-in-event-log.feature: what an entry says.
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

@Suite struct EventLogTextTests {
    private let texts = EventLogText(labels: .colors)

    @Test(arguments: [
        (.labels(changed(.setLabel(.red), 240)), "Red label for 240 photos in Library/Harbor."),
        (.labels(changed(.removeLabel, 1)), "Label removed from 1 photo in Library/Harbor."),
        (.labels(changed(nil, 9, changes: 9, in: nil)), "Labels changed for 9 photos."),
        (.ratings(changed(.rate(.stars(.three)), 2)), "3 stars for 2 photos in Library/Harbor."),
        (.ratings(changed(.rate(.rejected), 2)), "Rejected 2 photos in Library/Harbor."),
        (.ratings(changed(.rate(.unrated), 2)), "Rating removed from 2 photos in Library/Harbor."),
        (.keywords(changed(.addKeywords(count: 2), 1_200)), "Added 2 keywords to 1,200 photos in Library/Harbor."),
        (.keywords(changed(.removeKeyword, 1)), "Removed a keyword from 1 photo in Library/Harbor."),
        (.keywords(changed(.moveKeywords(count: 1), 0, in: nil)), "Moved a keyword."),
        (.keywords(changed(.renameKeyword, 0, in: nil, keyword: "Lake", newName: "Sea")),
         "Renamed the keyword “Lake” to “Sea”."),
        (.keywords(changed(.deleteKeyword, 3, in: nil, keyword: "Sea")), "Deleted the keyword “Sea”, which 3 photos had."),
        (.keywords(changed(nil, 3, changes: 4)), "Changed the keywords of 3 photos in Library/Harbor."),
        (.undo(undone(.setLabel(.red), 238, leftOut: 2)),
         "Undid “Set Red Label” for 238 photos in Library/Harbor. 2 photos were left out."),
        (.redo(undone(.rate(.rejected), 1)), "Redid “Reject” for 1 photo in Library/Harbor."),
        (.undo(undone(.setLabel(.red), 0, leftOut: 1)),
         "Couldn't undo “Set Red Label” in Library/Harbor. 1 photo was left out."),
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
        #expect(text(219, 12 * 60 + 20) == "Rated 214 photos within 12 min in Library/Harbor.")
        #expect(text(219, 59) == "Rated 214 photos in Library/Harbor.")
    }

    /// The names that the user gave the labels are what he knows them by.
    @Test func aLabelHasTheNameOfTheUser() throws {
        let names = try LabelNames().naming(.red, LabelName("To print"))
        let texts = EventLogText(labels: ColorLabelText(names: names))
        #expect(texts.text(for: EventLogEntry(id: 1, .labels(changed(.setLabel(.red), 2, in: nil))))
            == "To print (red label) for 2 photos.")
        #expect(texts.text(for: EventLogEntry(id: 1, .undo(undone(.setLabel(.red), 2))))
            == "Undid “Set Label ‘To print’” for 2 photos in Library/Harbor.")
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

    @Test func copiedEntriesGoIntoColumns() {
        let shown = ShownEvent(EventLogEntry(id: 1, .entriesMissing(MissingEntries(count: 2))), texts: texts)
        #expect(shown.copiedText.split(separator: "\t").dropFirst() == [
            "chidori", "Warning", "2 entries are missing, because they couldn't be saved.",
        ])
    }
}
