#if DEBUG
import Foundation
import Synchronization
import ChidoriDomain
import ChidoriServices

/// Made-up entries for previews of the event log.
extension PreviewFixtures {
    /// The window's state with these entries, the oldest first.
    @MainActor
    static func eventLog(
        _ events: [EventToSave] = madeUpEvents, _ choose: (inout EventLogFilter) -> Void = { _ in }
    ) -> EventLogBrowser {
        let store = PreviewEventLogStore(events.map(\.event))
        let browser = EventLogBrowser(
            log: EventLog(clock: SystemCatalogClock(), failed: { _ in }, openStore: { _ in store }),
            texts: EventLogText(labels: .colors))
        choose(&browser.filter)
        return browser
    }

    /// Two days, with everything that an entry can be.
    static var madeUpEvents: [EventToSave] {
        let harbor = #""folder":{"id":7,"path":"Library/Trips/Harbor"}"#
        let start: Int64 = 1_767_000_000_000
        func event(
            _ minutes: Int64, for duration: Int64 = 0, _ kind: String, _ json: String, _ severity: EventSeverity = .routine,
            _ state: EventState = .done
        ) -> EventToSave {
            let time = start + minutes * 60_000
            return EventToSave(StoredEvent(
                startedAt: time, endedAt: time + duration * 60_000, lastAt: time + duration * 60_000, state: state, severity: severity,
                run: 1, kind: kind, contents: json))
        }
        func changed(_ action: String?, _ photos: Int, _ changes: Int = 1, _ more: String = harbor) -> String {
            "{" + (action.map { #""action":{\#($0)},"# } ?? "")
                + #""changes":\#(changes),"firstChange":1,"lastChange":\#(changes),"photos":\#(photos),\#(more)}"#
        }
        return [
            event(0, "chidori.opened", #"{"catalog":15,"version":"0.2.2"}"#),
            event(9, "changes.labels", changed(#""label":"red","name":"set-label""#, 240)),
            event(11, "changes.undo", #"{"action":{"label":"red","name":"set-label"},"change":1,"changedNothing":false,"leftOut":2,"photos":238,\#(harbor)}"#),
            event(15, for: 4, "check.index", #"{"automatic":false,"done":212,"failed":0,"folders":212,"photos":18400,"resumed":false,"seconds":252}"#),
            event(30, for: 12, "changes.ratings", changed(nil, 214, 219)),
            event(70, "changes.keywords", changed(#""count":2,"name":"add-keywords""#, 36)),
            event(74, "changes.keywords", changed(#""name":"rename-keyword""#, 0, 1, #""keyword":"Lake","newName":"Sea""#)),
            event(1_500, "chidori.not-quit", #"{"lastHeardOf":\#(start + 4_440_000)}"#, .warning),
            event(1_500, "chidori.opened", #"{"catalog":16,"updatedFrom":"0.2.2","version":"0.3.0"}"#),
            event(1_510, for: 95, "changes.labels", changed(#""label":"green","name":"set-label""#, 61, 61)),
            event(
                1_512, for: 5, "backup.nas", #"{"bytes":1200000000,"parts":[{"name":"copying","seconds":20},{"name":"sending","seconds":150},{"name":"readingBack","seconds":148}],"seconds":318}"#),
            event(1_517, "backup.icloud", #"{"bytes":1200000000,"parts":[{"name":"copying","seconds":20},{"name":"copyingToICloud","seconds":1}],"seconds":21}"#),
            event(1_525, "backup.nas", #"{"cause":"notConnected","parts":[]}"#, .warning, .failed),
            event(
                1_530, for: 2, "check.index", #"{"automatic":false,"cause":"volumeDisconnected","done":5,"failed":0,\#(harbor),"folders":12,"photos":640,"resumed":true,"seconds":121}"#,
                .warning, .failed),
            event(1_620, "chidori.entries-missing", #"{"count":3}"#, .warning),
            event(1_640, "chidori.catalog-error", #"{"cause":"SQLite error 11 (SQLITE_CORRUPT_INDEX) in idx_media_items_folder_name while the photos of this folder were read: row 2841 missing from index. The same happened when it was read once more after a second, and the check of the catalog says: wrong # of entries in index idx_media_items_folder_name, non-unique entry in index idx_media_items_canonical, Page 81233: btreeInitPage() returns error code 11. Nothing was changed.","folder":"Library/Trips/Mountains in winter/Second week/Cable car and the way down"}"#, .error),
            event(1_660, "chidori.quit", "{}"),
        ]
    }
}

/// Only reads. The entries are there from the start.
private struct PreviewEventLogStore: EventLogStore {
    private let events: [StoredEvent]

    init(_ events: [StoredEvent]) { self.events = events }

    func save(_ events: [EventToSave], removing ids: [Int64]) async throws -> [Int64] { events.map { _ in 1 } }
    func newest(kind: String, besides id: Int64?) async throws -> EventLogRow? {
        try await rows(matching: EventQuery(), before: nil, limit: events.count)
            .first { $0.event.kind == kind && $0.id != id }
    }
    func rows(matching query: EventQuery, before id: Int64?, limit: Int) async throws -> [EventLogRow] {
        Array(events.enumerated().map { EventLogRow(id: Int64($0.offset + 1), event: $0.element) }.reversed()
            .filter { $0.id < id ?? .max && query.fits(EventLogEntry($0)) }.prefix(limit))
    }
    func count() async throws -> (entries: Int, newestID: Int64?) { (events.count, Int64(events.count)) }
    func interruptRunning(before run: Int64) async throws -> Int { 0 }
    func cleanUp(lastBefore time: Int64, limit: Int, target: Int) async throws -> Int { events.count }
    func close() async {}
}
#endif
