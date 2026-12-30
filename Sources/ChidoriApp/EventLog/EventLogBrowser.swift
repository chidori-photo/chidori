import Foundation
import Observation
import ChidoriServices

/// The state of the event log's window: the filter, and the entries that fit it.
///
/// The file only knows facts, so what the user searches for is compared with the text made of each
/// entry, in the background and the newest first. Every change of the filter starts anew, and the
/// search before it is canceled.
@MainActor
@Observable
final class EventLogBrowser {
    /// Few at first, so that the window fills at once.
    private static let firstPart = 200
    private static let nextParts = 2_000

    var filter: EventLogFilter {
        didSet {
            guard filter != oldValue else { return }
            folderProblem = nil
            if isFollowing { startSearch() }
        }
    }
    var texts: EventLogText { didSet { if texts != oldValue, isFollowing { startSearch() } } }
    /// The entries that the user selected in the table.
    var selectedIDs: Set<Int64> = [] { didSet { if selectedIDs != oldValue { folderProblem = nil } } }
    /// Why the folder that the user wanted to see isn't shown, until he goes on to another entry or filter.
    var folderProblem: LoggedFolderProblem?
    /// When today began. The headings of the table go by it.
    private(set) var today: Date
    /// How many entries the log has, whatever the filter is. Nil until that is known.
    private(set) var total: Int?
    private(set) var isUnreadable = false
    private var found = FoundEvents()
    /// What was there before the search that runs. It is shown until this one has found something or
    /// nothing, or the table would be empty for a moment after each letter.
    private var before: [ShownEvent] = []
    /// Whether the filter is still the same. Then `before` is shown until all is found: with only the
    /// first part, what the user is reading would be gone.
    private var isRefreshing = false

    /// Whether the window is open.
    @ObservationIgnored private var isFollowing = false
    /// How often it was opened.
    @ObservationIgnored private var openCount = 0
    @ObservationIgnored private var search: Task<Void, Never>?
    @ObservationIgnored private let log: EventLog
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored let calendar: Calendar
    /// The newest entry that `total` counts.
    @ObservationIgnored private var newestCountedID: Int64 = 0

    /// - Parameter calendar: By default that of the Mac, which follows a new time zone.
    init(
        log: EventLog, texts: EventLogText, now: @escaping @Sendable () -> Date = { .now },
        calendar: Calendar = .autoupdatingCurrent
    ) {
        self.log = log
        self.texts = texts
        self.now = now
        self.calendar = calendar
        filter = EventLogFilter(now: now())
        today = calendar.startOfDay(for: now())
    }

    var events: [ShownEvent] {
        !found.isComplete && (isRefreshing || found.events.isEmpty) ? before : found.events
    }
    /// Whether everything was looked through.
    var isComplete: Bool { found.isComplete }
    /// The only selected entry.
    var selectedEvent: ShownEvent? {
        guard selectedIDs.count == 1, let id = selectedIDs.first else { return nil }
        let place = FoundEvents.place(of: id, in: events)
        return place < events.count && events[place].id == id ? events[place] : nil
    }

    /// Shows the entries, and new ones as they come, until the task that calls it is canceled. SwiftUI
    /// does that when the window closes.
    func follow() async {
        openCount += 1
        let number = openCount
        // Before the search, so that nothing is missed between the two.
        let news = await log.news()
        // The window can have been closed for days.
        dayMayHaveChanged()
        isFollowing = true
        startSearch()
        // What is saved meanwhile waits in `news`, so nothing is counted twice.
        await countAll()
        for await new in news {
            switch new {
            case .saved(let entries): hear(entries)
            case .removed:
                startSearch(isRefresh: true)
                await countAll()
            }
        }
        // If the window was opened again at once, the search is that of the new one.
        guard number == openCount else { return }
        isFollowing = false
        search?.cancel()
    }

    func reset() { filter = EventLogFilter(now: now()) }

    func showOnly(category: EventCategory) { filter.categories = [category] }

    /// With the folders inside it.
    func showOnly(folder: LoggedFolder) { filter.folder = try? .init(folder.path) }

    /// Once more after an error.
    func tryAgain() {
        startSearch()
        if total == nil { Task { await countAll() } }
    }

    /// At midnight, "Today" becomes "Yesterday", and the recent days of the filter are others.
    func dayMayHaveChanged() {
        let day = calendar.startOfDay(for: now())
        guard day != today else { return }
        today = day
        if isFollowing, filter.when != .anyTime, filter.when != .dates { startSearch(isRefresh: true) }
    }

    /// The number isn't worth a message: without it, the window only says how many were found.
    private func countAll() async {
        let count = try? await log.count()
        (total, newestCountedID) = (count?.entries, count?.newestID ?? 0)
    }

    private func startSearch(isRefresh: Bool = false) {
        search?.cancel()
        // One that didn't come to its end has nothing to keep.
        (before, isRefreshing) = (events, isRefresh && isComplete)
        found = FoundEvents()
        isUnreadable = false
        let (log, texts, match) = (log, texts, filter.match)
        let query = filter.query(now: now(), calendar: calendar)
        search = Task {
            do {
                var last: Int64?
                repeat {
                    let part = try await Self.part(
                        of: log, query, match, texts, before: last,
                        limit: last == nil ? Self.firstPart : Self.nextParts)
                    // Another filter can have been chosen meanwhile.
                    try Task.checkCancellation()
                    last = part.last
                    found.add(part.found, downTo: last)
                } while last != nil
                before = []
            } catch is CancellationError {
                // The next search shows its own.
            } catch {
                guard !Task.isCancelled else { return }
                isUnreadable = true
            }
        }
    }

    private func hear(_ entries: [EventLogEntry]) {
        let query = filter.query(now: now(), calendar: calendar)
        let match = filter.match
        for entry in entries {
            if entry.id > newestCountedID {
                newestCountedID = entry.id
                total? += 1
            }
            let event = ShownEvent(entry, texts: texts)
            found.hear(query.fits(entry) && match.fits(event) ? event : nil, id: entry.id)
        }
    }

    /// Reads some entries and keeps those that fit. `@concurrent` runs it away from the main thread.
    ///
    /// Making texts takes longer than reading, so several threads share that. Otherwise something that
    /// only an old entry has would be found after a second.
    ///
    /// - Returns: `last` is the oldest one that was read, or nil if there are no more.
    @concurrent
    private static func part(
        of log: EventLog, _ query: EventQuery, _ match: EventLogFilter.Match, _ texts: EventLogText,
        before id: Int64?, limit: Int
    ) async throws -> (found: [ShownEvent], last: Int64?) {
        let rows = try await log.rows(matching: query, before: id, limit: limit)
        let share = 250
        let found = await withTaskGroup(of: (Int, [ShownEvent]).self) { group in
            for start in stride(from: 0, to: rows.count, by: share) {
                group.addTask {
                    (start, rows[start..<min(start + share, rows.count)]
                        .map { ShownEvent(EventLogEntry($0), texts: texts) }.filter(match.fits))
                }
            }
            // They end in any order.
            return await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
        }
        return (found.sorted { $0.key < $1.key }.flatMap(\.value), rows.count < limit ? nil : rows.last?.id)
    }
}
