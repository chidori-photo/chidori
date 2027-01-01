import ChidoriDomain

/// The entries that can still grow, because the user goes through photos one by one.
struct GrowingEntries {
    /// Changes that belong together have the same one.
    struct Key: Hashable {
        let kind: EventKind
        let view: PhotoSource?
    }

    struct Entry {
        /// Nil until it is saved.
        var id: Int64?
        let startedAt: Int64
        var lastAt: Int64
        var changed: ChangedPhotos
        var folder: CommonFolder?
        var itemIDs: Set<Int64>
        /// Its place in the batch that is made now.
        var place: Int?
    }

    var entries: [Key: Entry] = [:]
}

/// Makes the entries that are saved together.
struct EventBatch {
    private(set) var events: [EventToSave] = []
    private(set) var newCount = 0
    private let run: Int64
    private let pause: Int64
    private var growing: GrowingEntries
    /// The IDs of the entries of work that ran before this batch.
    private var works: [Int: Int64]
    /// Where work that still runs after this batch is in it.
    private var workPlaces: [Int: Int] = [:]

    init(run: Int64, growing: GrowingEntries, works: [Int: Int64], pause: Int64) {
        self.run = run
        self.growing = growing
        self.works = works
        self.pause = pause
    }

    mutating func add(_ event: LoggedEvent, at time: Int64, growing change: GrowingChange? = nil) throws {
        switch event {
        case .labels(let changed):
            try add(changed, LoggedEvent.labels, at: time, growing: change)
        case .ratings(let changed):
            try add(changed, LoggedEvent.ratings, at: time, growing: change)
        case .keywords(let changed):
            try add(changed, LoggedEvent.keywords, at: time, growing: change)
        case .undo, .redo:
            // What comes after it is something new, or the undo would seem to be about that too.
            growing.entries = [:]
            try append(event, from: time, to: time)
        case .opened, .notQuit, .quit, .entriesMissing, .folderLabels, .collections, .indexJob,
            .backupToNAS, .backupToICloud:
            try append(event, from: time, to: time)
        }
    }

    /// The one entry of some work: new with its start, or if that couldn't be saved, and replaced
    /// after that.
    mutating func add(_ event: LoggedEvent, at time: Int64, as state: WorkState) throws {
        let number = state.work.number
        var stored = try stored(event, from: state.work.startedAt, to: time)
        stored.state = state.state
        let id = works[number]
        if state.state == .running {
            stored.endedAt = nil
            workPlaces[number] = events.count
        } else {
            works[number] = nil
        }
        events.append(EventToSave(id: id, stored))
        if id == nil { newCount += 1 }
    }

    /// An entry that a failure can be counted in.
    struct Earlier {
        /// Its place in this batch, if it is in it.
        var place: Int? = nil
        let id: Int64?
        let event: StoredEvent
    }

    func newest(_ kind: EventKind) -> Earlier? {
        events.lastIndex { $0.event.kind == kind.rawValue }
            .map { Earlier(place: $0, id: events[$0].id, event: events[$0].event) }
    }

    /// The ID of the entry that says that this work runs, if it is saved.
    func savedID(of work: LoggedWork) -> Int64? { works[work.number] }

    /// Counts the failure of some work in an earlier entry, in place of an entry of its own.
    ///
    /// - Returns: The ID of the entry that said that the work runs, which has to go.
    mutating func count(_ event: LoggedEvent, at time: Int64, as state: WorkState, in earlier: Earlier) throws -> Int64? {
        var stored = try stored(event, from: earlier.event.startedAt, to: time)
        stored.state = state.state
        stored.count = earlier.event.count + 1
        let counted = EventToSave(id: earlier.id, stored)
        if let place = earlier.place { events[place] = counted } else { events.append(counted) }
        return works.removeValue(forKey: state.work.number)
    }

    private mutating func add(
        _ changed: ChangedPhotos, _ event: (ChangedPhotos) -> LoggedEvent, at time: Int64, growing change: GrowingChange?
    ) throws {
        guard let change else {
            // As after an undo: if an older entry went on, this one would seem to be the last change.
            let kind = event(changed).kind
            growing.entries = growing.entries.filter { $0.key.kind != kind }
            try append(event(changed), from: time, to: time)
            return
        }
        // If the clock was set back, that isn't a short pause but none that anybody knows.
        growing.entries = growing.entries.filter { (0...pause).contains(time - $0.value.lastAt) }
        let key = GrowingEntries.Key(kind: event(changed).kind, view: change.view)
        guard var entry = growing.entries[key] else {
            growing.entries[key] = .init(
                startedAt: time, lastAt: time, changed: changed, folder: change.folder,
                itemIDs: Set(change.itemIDs), place: events.count)
            try append(event(changed), from: time, to: time)
            return
        }
        entry.lastAt = time
        entry.itemIDs.formUnion(change.itemIDs)
        entry.folder = entry.folder.flatMap { before in change.folder.flatMap(before.shared(with:)) }
        entry.changed.folder = entry.folder.map(LoggedFolder.init)
        entry.changed.photoCount = entry.itemIDs.count
        entry.changed.changeCount += changed.changeCount
        entry.changed.lastChange = changed.lastChange
        if entry.changed.action != changed.action { entry.changed.action = nil }
        let stored = try stored(event(entry.changed), from: entry.startedAt, to: time)
        if let place = entry.place {
            events[place] = EventToSave(id: entry.id, stored)
        } else {
            entry.place = events.count
            events.append(EventToSave(id: entry.id, stored))
        }
        growing.entries[key] = entry
    }

    private mutating func append(_ event: LoggedEvent, from start: Int64, to end: Int64) throws {
        events.append(EventToSave(try stored(event, from: start, to: end)))
        newCount += 1
    }

    private func stored(_ event: LoggedEvent, from start: Int64, to end: Int64) throws -> StoredEvent {
        StoredEvent(
            startedAt: start, endedAt: end, lastAt: end, severity: event.severity, run: run,
            kind: event.kind.rawValue, contents: try event.json())
    }

    /// The entries of work that still runs.
    ///
    /// - Parameter ids: The IDs of `events`.
    func works(savedAs ids: [Int64]) -> [Int: Int64] {
        works.merging(workPlaces.mapValues { ids[$0] }) { _, new in new }
    }

    /// What can grow in the next batch.
    ///
    /// - Parameter ids: The IDs of `events`.
    func growing(savedAs ids: [Int64]) -> GrowingEntries {
        var growing = growing
        for (key, var entry) in growing.entries {
            if let place = entry.place { entry.id = ids[place] }
            entry.place = nil
            growing.entries[key] = entry
        }
        return growing
    }
}
