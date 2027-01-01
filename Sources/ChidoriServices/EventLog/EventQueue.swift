import ChidoriDomain
import Synchronization

/// What lets an entry grow while the user goes through photos one by one, instead of a new one each
/// time (decision 0030, section 4). Only in memory.
public struct GrowingChange: Equatable, Sendable {
    /// A change to more photos is an entry of its own.
    public static let mostPhotos = 1_000

    /// What the user had open. Changes in another view are another entry.
    public let view: PhotoSource?
    /// The photos of this change, so that each counts once.
    public let itemIDs: [Int64]
    public let folder: CommonFolder?

    public init(view: PhotoSource?, itemIDs: [Int64], folder: CommonFolder?) {
        self.view = view
        self.itemIDs = itemIDs
        self.folder = folder
    }
}

/// An event that isn't saved yet.
struct WaitingEvent: Sendable {
    let event: LoggedEvent
    let time: Int64
    var growing: GrowingChange? = nil
    /// Set if the entry is about work that has one from its start to its end.
    var work: WorkState? = nil

    /// Not so while the work runs: its end brings the entry up to date, or makes it. So an entry
    /// that is lost is counted once, with its end.
    var countsAsMissing: Bool { work?.state != .running }
}

/// Which work an event is about, and how far that is with it.
struct WorkState: Sendable {
    let work: LoggedWork
    let state: EventState
}

/// The events that wait to be saved. Never more than `limit`, however long the log hangs.
///
/// A class with a lock and not an actor, because whoever adds an event must not wait, not even for
/// its turn. The lock is only held for a moment.
final class EventQueue: Sendable {
    private struct State {
        var waiting: [WaitingEvent] = []
        var missing = 0
        var lastWorkNumber = 0
        /// The work whose start was handed over to be saved, and whose end wasn't yet.
        var open: Set<Int> = []
        /// Ends of such work that couldn't be saved, or didn't fit. Without them, their entries
        /// would say until the next start that the work runs, and then that it was interrupted.
        /// At most one for each work, so there are never more than ran at the same time.
        var keptEnds: [WaitingEvent] = []
        var isSaving = false
        var whenSaved: [@Sendable () -> Void] = []
    }

    private let limit: Int
    private let state = Mutex(State())

    init(limit: Int) { self.limit = limit }

    func nextWorkNumber() -> Int {
        state.withLock { state in
            state.lastWorkNumber += 1
            return state.lastWorkNumber
        }
    }

    /// A newer event of the same work takes the place of one that still waits: both are about
    /// the same row.
    ///
    /// - Returns: Whether the caller has to start saving, because nobody does.
    func add(_ event: WaitingEvent) -> Bool {
        state.withLock { state in
            if let number = event.work?.work.number,
               let place = state.waiting.firstIndex(where: { $0.work?.work.number == number }) {
                state.waiting[place] = event
            } else if state.waiting.count < limit {
                state.waiting.append(event)
            } else {
                var leftOut = event
                // What matters more takes the place of something that matters less.
                if let place = state.waiting.firstIndex(where: { $0.event.severity < event.event.severity }) {
                    leftOut = state.waiting.remove(at: place)
                    state.waiting.append(event)
                }
                if let work = leftOut.work, work.state != .running, state.open.contains(work.work.number) {
                    state.keptEnds.append(leftOut)
                } else if leftOut.countsAsMissing {
                    state.missing += 1
                }
            }
            defer { state.isSaving = true }
            return !state.isSaving
        }
    }

    /// Everything that waits, and how many are missing by now. Nil if nothing waits. Then whoever
    /// saves has to stop, and the next event starts it again.
    func takeAll() -> (events: [WaitingEvent], missing: Int)? {
        let (batch, whenSaved) = state.withLock { state -> ((events: [WaitingEvent], missing: Int)?, [@Sendable () -> Void]) in
            guard !state.waiting.isEmpty else {
                state.isSaving = false
                defer { state.whenSaved = [] }
                return (nil, state.whenSaved)
            }
            let events = state.keptEnds + state.waiting
            for work in events.compactMap(\.work) {
                if work.state == .running {
                    state.open.insert(work.work.number)
                } else {
                    state.open.remove(work.work.number)
                }
            }
            defer { (state.waiting, state.keptEnds, state.missing) = ([], [], 0) }
            return ((events, state.missing), [])
        }
        whenSaved.forEach { $0() }
        return batch
    }

    /// Takes back a batch that couldn't be saved. The next batch says how many entries are missing.
    /// Only the end of work whose entry is there is kept for it instead. It doesn't start saving
    /// by itself, or a full disk would keep chidori trying.
    ///
    /// - Parameter entries: The work that has an entry in the log, by its number.
    func notSaved(_ events: [WaitingEvent], missing: Int, entries: Set<Int>) {
        state.withLock { state in
            state.missing += missing
            for event in events {
                if let work = event.work {
                    if !entries.contains(work.work.number) {
                        state.open.remove(work.work.number)
                    } else if work.state != .running {
                        state.keptEnds.append(event)
                        continue
                    }
                }
                if event.countsAsMissing { state.missing += 1 }
            }
        }
    }

    /// Calls `action` once nothing waits anymore, at once if that is so now.
    func whenSaved(_ action: @escaping @Sendable () -> Void) {
        let isSaving = state.withLock { state in
            if state.isSaving { state.whenSaved.append(action) }
            return state.isSaving
        }
        if !isSaving { action() }
    }
}
