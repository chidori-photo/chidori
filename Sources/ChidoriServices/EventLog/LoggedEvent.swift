import ChidoriDomain

/// Everything that the event log can tell (decision 0030).
///
/// Only facts are here. The app has one function that makes a text of each, and because this is
/// an enum, the compiler asks for a text when a case is added.
///
/// **To add an event:** a case, its details, and a line in `EventKind`. Entries are kept for half a
/// year, so a kind and the names of its details never change their meaning. A detail that is added
/// later must be optional.
public enum LoggedEvent: Equatable, Sendable {
    case opened(ChidoriStart)
    /// The run before wasn't quit. `EventLog` notes it by itself at the next start.
    case notQuit(UnfinishedRun)
    case quit
    /// `EventLog` notes it by itself.
    case entriesMissing(MissingEntries)
    case labels(ChangedPhotos)
    case ratings(ChangedPhotos)
    case keywords(ChangedPhotos)
    case folderLabels(ChangedFolders)
    case collections(ChangedCollection)
    case undo(TakenBackChange)
    case redo(TakenBackChange)
    case indexJob(LoggedIndexJob)
    case backupToNAS(LoggedBackup)
    case backupToICloud(LoggedBackup)

    public var severity: EventSeverity {
        switch self {
        case .notQuit, .entriesMissing: .warning
        case .indexJob(let job): job.severity
        case .backupToNAS(let backup), .backupToICloud(let backup): backup.severity
        case .opened, .quit, .labels, .ratings, .keywords, .folderLabels, .collections, .undo, .redo: .routine
        }
    }

    /// Why work failed whose same failure, again and again, is counted in one entry. Nil for all
    /// else.
    var repeatedCause: String? {
        switch self {
        case .backupToNAS(let backup), .backupToICloud(let backup): backup.cause
        case .opened, .notQuit, .quit, .entriesMissing, .labels, .ratings, .keywords, .folderLabels, .collections,
            .undo, .redo, .indexJob:
            nil
        }
    }

    /// Where it was, or nil if that is nowhere in particular.
    public var folder: LoggedFolder? {
        switch self {
        case .labels(let changed), .ratings(let changed), .keywords(let changed): changed.folder
        case .folderLabels(let changed): changed.folder
        case .undo(let change), .redo(let change): change.folder
        case .indexJob(let job): job.folder
        case .opened, .notQuit, .quit, .entriesMissing, .collections, .backupToNAS, .backupToICloud: nil
        }
    }
}

/// The names of the events in the file. Never change one, nor use it for something else.
public enum EventKind: String, CaseIterable, Sendable {
    case opened = "chidori.opened"
    case notQuit = "chidori.not-quit"
    case quit = "chidori.quit"
    case entriesMissing = "chidori.entries-missing"
    case labels = "changes.labels"
    case ratings = "changes.ratings"
    case keywords = "changes.keywords"
    case folderLabels = "changes.folder-labels"
    case collections = "changes.collections"
    case undo = "changes.undo"
    case redo = "changes.redo"
    case indexJob = "check.index"
    case backupNAS = "backup.nas"
    case backupICloud = "backup.icloud"

    /// What comes before the dot, which is the name of its `EventCategory`.
    var category: String { String(rawValue.prefix { $0 != "." }) }
}

/// The details of an event, as they are in the JSON.
///
/// Every type lists the names of its details in `CodingKeys`. `CaseIterable` makes that list
/// available at run time, so that a detail that isn't in it can be shown as it is.
protocol EventDetails: Codable, Equatable, Sendable {
    associatedtype CodingKeys: CodingKey, CaseIterable
}

public struct ChidoriStart: EventDetails {
    /// Nil in a development build.
    public var version: String?
    /// The newest one that this version knows.
    public var catalogNumber: Int
    /// The version of the start before, if it was another one. `EventLog` fills it in.
    public var updatedFrom: String?

    public init(version: String?, catalogNumber: Int, updatedFrom: String? = nil) {
        self.version = version
        self.catalogNumber = catalogNumber
        self.updatedFrom = updatedFrom
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case version, updatedFrom
        case catalogNumber = "catalog"
    }
}

public struct UnfinishedRun: EventDetails {
    /// The last time that the log knows of it.
    public var lastHeardOf: Int64

    public init(lastHeardOf: Int64) { self.lastHeardOf = lastHeardOf }

    enum CodingKeys: String, CodingKey, CaseIterable { case lastHeardOf }
}

public struct MissingEntries: EventDetails {
    /// Nil if the file was damaged, so that all earlier ones are gone.
    public var count: Int?

    public init(count: Int?) { self.count = count }

    enum CodingKeys: String, CodingKey, CaseIterable { case count }
}

/// Where photos were, as the path was then.
public struct LoggedFolder: Codable, Hashable, Sendable {
    /// From the top of the volume.
    public var path: String
    public var id: Int64?

    public init(path: String, id: Int64?) {
        self.path = path
        self.id = id
    }

    init(_ folder: CommonFolder) { self.init(path: folder.path.displayPath, id: folder.id) }
}

/// One change to photos, or many of the same kind while the user goes through them.
public struct ChangedPhotos: EventDetails {
    /// Nil once the changes weren't all the same, such as different numbers of stars.
    public var action: LoggedAction?
    /// Each photo once.
    public var photoCount: Int
    public var changeCount: Int
    public var folder: LoggedFolder?
    /// The IDs of the changes, which count from 1 in each run of chidori. An undo names one.
    public var firstChange: Int
    public var lastChange: Int
    /// The name of a keyword that was renamed or deleted.
    public var keyword: String?
    public var newName: String?

    public init(
        action: LoggedAction?, photoCount: Int, changeCount: Int = 1, folder: LoggedFolder?, firstChange: Int,
        lastChange: Int, keyword: String? = nil, newName: String? = nil
    ) {
        self.action = action
        self.photoCount = photoCount
        self.changeCount = changeCount
        self.folder = folder
        self.firstChange = firstChange
        self.lastChange = lastChange
        self.keyword = keyword
        self.newName = newName
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case action, folder, firstChange, lastChange, keyword, newName
        case photoCount = "photos"
        case changeCount = "changes"
    }
}

/// One change to the labels of folders. The action says how many got it.
public struct ChangedFolders: EventDetails {
    public var action: LoggedAction
    /// The folder itself, or the one that all of them are in or below.
    public var folder: LoggedFolder?
    /// The ID of the change, as for photos.
    public var change: Int

    public init(action: LoggedAction, folder: LoggedFolder?, change: Int) {
        self.action = action
        self.folder = folder
        self.change = change
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case action, folder, change }
}

/// One change to a smart collection or a collection folder.
public struct ChangedCollection: EventDetails {
    public var action: LoggedAction
    /// Nil if it can't be read.
    public var name: String?
    /// If it was renamed, also in the editor.
    public var newName: String?
    /// The ID of the change, as for photos.
    public var change: Int

    public init(action: LoggedAction, name: String?, newName: String? = nil, change: Int) {
        self.action = action
        self.name = name
        self.newName = newName
        self.change = change
    }

    enum CodingKeys: String, CodingKey, CaseIterable { case action, name, newName, change }
}

/// An undo or a redo.
public struct TakenBackChange: EventDetails {
    /// What was undone or done again.
    public var action: LoggedAction
    public var photoCount: Int
    /// How many folders have another label now. Nil if it was about something else.
    public var folderCount: Int?
    /// Photos or folders that kept what they had (`UndoneChange.leftOutCount`).
    public var leftOutCount: Int
    /// Whether nothing at all could be undone.
    public var changedNothing: Bool
    public var folder: LoggedFolder?
    /// The ID of the change that it is about.
    public var change: Int
    /// The names of a renamed or deleted keyword as they are now.
    public var keyword: String?
    /// The same for a smart collection or a collection folder.
    public var collection: String?

    public init(
        action: LoggedAction, photoCount: Int, folderCount: Int? = nil, leftOutCount: Int, changedNothing: Bool,
        folder: LoggedFolder?, change: Int, keyword: String? = nil, collection: String? = nil
    ) {
        self.action = action
        self.photoCount = photoCount
        self.folderCount = folderCount
        self.leftOutCount = leftOutCount
        self.changedNothing = changedNothing
        self.folder = folder
        self.change = change
        self.keyword = keyword
        self.collection = collection
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case action, changedNothing, folder, change, keyword, collection
        case photoCount = "photos"
        case folderCount = "folders"
        case leftOutCount = "leftOut"
    }
}
