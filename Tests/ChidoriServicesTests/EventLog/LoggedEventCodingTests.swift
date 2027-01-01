// Covers "An entry of a newer version" in features/app/event-log.feature.
import Testing
import ChidoriDomain
@testable import ChidoriServices

private let harbor = LoggedFolder(path: "Library/Harbor", id: 7)

/// Entries of the last half year have these texts. So a test that fails here means that they can't be
/// read anymore: change the code, not the text.
private let stored: [(LoggedEvent, kind: String, json: String)] = [
    (.opened(ChidoriStart(version: "0.3.0", catalogNumber: 16, updatedFrom: "0.2.2")),
     "chidori.opened", #"{"catalog":16,"updatedFrom":"0.2.2","version":"0.3.0"}"#),
    (.opened(ChidoriStart(version: nil, catalogNumber: 16)), "chidori.opened", #"{"catalog":16}"#),
    (.notQuit(UnfinishedRun(lastHeardOf: 1_000)), "chidori.not-quit", #"{"lastHeardOf":1000}"#),
    (.quit, "chidori.quit", "{}"),
    (.entriesMissing(MissingEntries(count: 12)), "chidori.entries-missing", #"{"count":12}"#),
    (.entriesMissing(MissingEntries(count: nil)), "chidori.entries-missing", "{}"),
    (.labels(ChangedPhotos(
        action: LoggedAction(.setLabel(.red)), photoCount: 240, folder: harbor, firstChange: 3, lastChange: 3)),
     "changes.labels", #"{"action":{"label":"red","name":"set-label"},"changes":1,"firstChange":3,"#
        + #""folder":{"id":7,"path":"Library/Harbor"},"lastChange":3,"photos":240}"#),
    (.ratings(ChangedPhotos(
        action: nil, photoCount: 5, changeCount: 6, folder: nil, firstChange: 3, lastChange: 9)),
     "changes.ratings", #"{"changes":6,"firstChange":3,"lastChange":9,"photos":5}"#),
    (.keywords(ChangedPhotos(
        action: LoggedAction(.renameKeyword), photoCount: 0, folder: nil, firstChange: 1, lastChange: 1,
        keyword: "Lake", newName: "Sea")),
     "changes.keywords", #"{"action":{"name":"rename-keyword"},"changes":1,"firstChange":1,"keyword":"Lake","#
        + #""lastChange":1,"newName":"Sea","photos":0}"#),
    (.folderLabels(ChangedFolders(action: LoggedAction(.labelFolders(.red, count: 1)), folder: harbor, change: 4)),
     "changes.folder-labels", #"{"action":{"count":1,"label":"red","name":"set-folder-label"},"change":4,"#
        + #""folder":{"id":7,"path":"Library/Harbor"}}"#),
    (.undo(TakenBackChange(
        action: LoggedAction(.labelFolders(nil, count: 3)), photoCount: 0, folderCount: 2, leftOutCount: 1,
        changedNothing: false, folder: nil, change: 4)),
     "changes.undo", #"{"action":{"count":3,"name":"remove-folder-label"},"change":4,"changedNothing":false,"#
        + #""folders":2,"leftOut":1,"photos":0}"#),
    (.collections(ChangedCollection(
        action: LoggedAction(.collections(.rename, isFolder: true)), name: "Trips", newName: "Journeys", change: 2)),
     "changes.collections", #"{"action":{"name":"rename-collection-folder"},"change":2,"name":"Trips","newName":"Journeys"}"#),
    (.undo(TakenBackChange(
        action: LoggedAction(.collections(.delete, isFolder: false)), photoCount: 0, leftOutCount: 0,
        changedNothing: false, folder: nil, change: 3, collection: "Italy")),
     "changes.undo", #"{"action":{"name":"delete-collection"},"change":3,"changedNothing":false,"#
        + #""collection":"Italy","leftOut":0,"photos":0}"#),
    (.undo(TakenBackChange(
        action: LoggedAction(.rate(.rejected)), photoCount: 2, leftOutCount: 1, changedNothing: false,
        folder: LoggedFolder(path: "Library", id: nil), change: 3)),
     "changes.undo", #"{"action":{"name":"rate","rating":-1},"change":3,"changedNothing":false,"#
        + #""folder":{"path":"Library"},"leftOut":1,"photos":2}"#),
    (.redo(TakenBackChange(
        action: LoggedAction(.addKeywords(count: 2)), photoCount: 2, leftOutCount: 0, changedNothing: false,
        folder: nil, change: 3)),
     "changes.redo", #"{"action":{"count":2,"name":"add-keywords"},"change":3,"changedNothing":false,"#
        + #""leftOut":0,"photos":2}"#),
    (.indexJob(LoggedIndexJob(
        isResumed: true, isAutomatic: false, folderCount: 12, indexedCount: 5, photoCount: 900, failedCount: 1,
        folder: harbor, cause: "volumeDisconnected", error: "volumeDisconnected(folderID: 3)", seconds: 61.5)),
     "check.index", #"{"automatic":false,"cause":"volumeDisconnected","done":5,"error":"volumeDisconnected(folderID: 3)","#
        + #""failed":1,"folder":{"id":7,"path":"Library/Harbor"},"folders":12,"photos":900,"resumed":true,"seconds":61.5}"#),
    (.backupToNAS(LoggedBackup(
        byteCount: 4_096, seconds: 50, parts: [.init(.copying, seconds: 20), .init(.sending, seconds: 30)])),
     "backup.nas", #"{"bytes":4096,"parts":[{"name":"copying","seconds":20},{"name":"sending","seconds":30}],"#
        + #""seconds":50}"#),
    (.backupToICloud(LoggedBackup(part: "copyingToICloud", cause: "unavailable")),
     "backup.icloud", #"{"cause":"unavailable","part":"copyingToICloud","parts":[]}"#),
]

@Suite struct LoggedEventCodingTests {
    @Test func eachEventHasItsTextAndComesBackFromIt() throws {
        #expect(Set(stored.map(\.kind)) == Set(EventKind.allCases.map(\.rawValue)))
        for (event, kind, json) in stored {
            #expect(event.kind.rawValue == kind)
            #expect(try event.json() == json)
            #expect(EventLogEntry.Contents(kind: kind, json: json) == .known(event, others: [:]))
        }
    }

    @Test(arguments: [
        (.setLabel(.purple), #""label":"purple","name":"set-label""#), (.removeLabel, #""name":"remove-label""#),
        (.rate(.unrated), #""name":"rate","rating":0"#), (.rate(.stars(.five)), #""name":"rate","rating":5"#),
        (.moveKeywords(count: 3), #""count":3,"name":"move-keywords""#),
        (.removeKeyword, #""name":"remove-keyword""#), (.deleteKeyword, #""name":"delete-keyword""#),
        (.collections(.create, isFolder: false), #""name":"create-collection""#),
        (.collections(.duplicate, isFolder: false), #""name":"duplicate-collection""#),
        (.collections(.rename, isFolder: false), #""name":"rename-collection""#),
        (.collections(.move, isFolder: false), #""name":"move-collection""#),
        (.collections(.edit, isFolder: false), #""name":"edit-collection""#),
        (.collections(.create, isFolder: true), #""name":"create-collection-folder""#),
        (.collections(.move, isFolder: true), #""name":"move-collection-folder""#),
        (.collections(.delete, isFolder: true), #""name":"delete-collection-folder""#),
    ] as [(UndoHistory.Action, String)])
    func eachActionHasItsText(action: UndoHistory.Action, text: String) throws {
        let event = LoggedEvent.labels(ChangedPhotos(
            action: LoggedAction(action), photoCount: 1, folder: nil, firstChange: 1, lastChange: 1))
        let json = #"{"action":{\#(text)},"changes":1,"firstChange":1,"lastChange":1,"photos":1}"#
        #expect(try event.json() == json)
        #expect(EventLogEntry.Contents(kind: "changes.labels", json: json) == .known(event, others: [:]))
    }

    /// A category is what comes before the dot, also for the file.
    @Test func eachKindIsInACategory() {
        for kind in EventKind.allCases {
            #expect(EventCategory(rawValue: String(kind.rawValue.prefix { $0 != "." })) != nil)
        }
    }

    @Test func aDetailOfANewerVersionIsShownBesideTheOthers() {
        let json = #"{"count":12,"reason":"disk","sizes":[1,2],"seconds":1.5}"#
        #expect(EventLogEntry.Contents(kind: "chidori.entries-missing", json: json) == .known(
            .entriesMissing(MissingEntries(count: 12)),
            others: ["reason": "disk", "sizes": "[1,2]", "seconds": "1.5"]))
    }

    @Test(arguments: [
        ("changes.crop", #"{"photos":2}"#),
        // A kind that is known, but not what the user did.
        ("changes.labels", #"{"action":{"name":"stamp"},"changes":1,"firstChange":1,"lastChange":1,"photos":1}"#),
        ("changes.ratings", #"{"action":{"name":"rate","rating":6},"changes":1,"firstChange":1,"lastChange":1,"photos":1}"#),
        ("chidori.opened", "{}"), ("chidori.quit", "damaged"),
    ])
    func whatThisVersionCantUnderstandIsKeptAsItIs(kind: String, json: String) {
        #expect(EventLogEntry.Contents(kind: kind, json: json) == .unknown(kind: kind, json: json))
    }
}
