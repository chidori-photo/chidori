import Foundation
import ChidoriDomain
import ChidoriServices

/// What the window says about the entries of the event log.
///
/// The log has only facts. This is the one place that makes texts of them, so a better wording also
/// counts for old entries.
struct EventLogText: Equatable, Sendable {
    /// With the user's names for the color labels, as they are now.
    let labels: ColorLabelText

    /// What happened, in one line. The folder isn't in it, because it has a column of its own.
    func text(for entry: EventLogEntry) -> String {
        var parts: [String]
        // Why work failed, which then says so in place of "Failed.".
        var cause: String?
        switch entry.contents {
        case .known(let event, let others):
            switch event {
            case .indexJob(let job):
                parts = [indexJobText(job, entry.state)]
                cause = Self.causeText(of: job)
            case .backupToNAS(let backup):
                parts = [Self.backupText(backup, entry.state, isOnNAS: true)]
                cause = Self.causeText(of: backup, isOnNAS: true)
            case .backupToICloud(let backup):
                parts = [Self.backupText(backup, entry.state, isOnNAS: false)]
                cause = Self.causeText(of: backup, isOnNAS: false)
            default:
                parts = [text(for: event, duration: entry.lastAt - entry.startedAt)]
            }
            // Of a newer version.
            parts += others.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)." }
        case .unknown(let kind, let json):
            parts = ["This version of chidori doesn't know this event: \(kind) \(json)"]
        }
        if entry.state == .failed, let cause {
            parts.append("Failed: \(cause).")
        } else if let state = Self.stateText(entry.state) {
            parts.append(state)
        }
        if let level = Self.unknownLevelText(entry.severity) { parts.append(level) }
        if entry.count > 1 {
            parts.append("\(entry.count.formatted()) times, last on \(Self.time(Self.date(entry.lastAt))).")
        }
        return parts.joined(separator: " ")
    }

    /// Whoever adds an event has to add its text here, or this doesn't compile.
    private func text(for event: LoggedEvent, duration: Int64) -> String {
        switch event {
        case .opened(let start):
            (start.version.map { "Opened chidori \($0)" } ?? "Opened a development build")
                + ", catalog v\(start.catalogNumber)."
                + (start.updatedFrom.map { " Updated from \($0)." } ?? "")
        case .notQuit(let run):
            "chidori wasn't quit properly before this start. The last sign of it is from \(Self.time(Self.date(run.lastHeardOf)))."
        case .quit: "Quit chidori."
        case .entriesMissing(let missing):
            switch missing.count {
            case nil: "All earlier entries are gone, because the file of the event log was damaged."
            case 1: "1 entry is missing, because it couldn't be saved."
            case let count?: "\(count.formatted()) entries are missing, because they couldn't be saved."
            }
        case .labels(let changed):
            labelText(changed) + Self.time(for: changed, duration) + "."
        case .ratings(let changed):
            ratingText(changed) + Self.time(for: changed, duration) + "."
        case .keywords(let changed):
            keywordText(changed) + Self.time(for: changed, duration) + "."
        case .folderLabels(let changed): folderLabelText(changed)
        case .collections(let changed): collectionText(changed)
        case .undo(let change): takenBack(change, .undo)
        case .redo(let change): takenBack(change, .redo)
        // They need the state too, so `text(for:)` makes them.
        case .indexJob, .backupToNAS, .backupToICloud: ""
        }
    }

    // MARK: - My changes

    private func labelText(_ changed: ChangedPhotos) -> String {
        let photos = Self.photos(changed.photoCount)
        return switch changed.action?.action {
        case .setLabel(let label): "\(labels.labelText(for: label)) for \(photos)"
        case .removeLabel: "Label removed from \(photos)"
        default: "Labels changed for \(photos)"
        }
    }

    private func ratingText(_ changed: ChangedPhotos) -> String {
        let photos = Self.photos(changed.photoCount)
        return switch changed.action?.action {
        case .rate(.unrated): "Rating removed from \(photos)"
        case .rate(.rejected): "Rejected \(photos)"
        case .rate(let rating): "\(RatingText.name(for: rating)) for \(photos)"
        default: "Rated \(photos)"
        }
    }

    private func keywordText(_ changed: ChangedPhotos) -> String {
        let photos = Self.photos(changed.photoCount)
        let name = changed.keyword.map { " “\($0)”" } ?? ""
        return switch changed.action?.action {
        case .addKeywords(let count): "Added \(Self.keywords(count)) to \(photos)"
        case .removeKeyword: "Removed a keyword from \(photos)"
        case .moveKeywords(let count):
            "Moved \(Self.keywords(count))" + (changed.photoCount > 0 ? ", and added keywords to \(photos)" : "")
        case .renameKeyword: "Renamed the keyword\(name)" + (changed.newName.map { " to “\($0)”" } ?? "")
        case .deleteKeyword:
            "Deleted the keyword\(name)" + (changed.photoCount > 0 ? ", which \(photos) had" : "")
        default: "Changed the keywords of \(photos)"
        }
    }

    private func folderLabelText(_ changed: ChangedFolders) -> String {
        guard case .labelFolders(let label, let count) = changed.action.action else {
            return "Labels changed for folders."
        }
        let folders = LibrarySummaryText.foldersText(count)
        return label.map { "\(labels.labelText(for: $0)) for \(folders)." } ?? "Label removed from \(folders)."
    }

    private func collectionText(_ changed: ChangedCollection) -> String {
        guard case .collections(let action, let isFolder) = changed.action.action else {
            return "Changed a smart collection."
        }
        let verb = switch action {
        case .create: "Made"
        case .duplicate: "Duplicated a smart collection as"
        case .rename: "Renamed"
        case .move: "Moved"
        case .edit: "Edited"
        case .delete: "Deleted"
        }
        return verb + (action == .duplicate ? "" : " the \(isFolder ? "collection folder" : "smart collection")")
            + (changed.name.map { " “\($0)”" } ?? "")
            + (changed.newName.map { action == .edit ? ", now “\($0)”" : " to “\($0)”" } ?? "") + "."
    }

    private func takenBack(_ change: TakenBackChange, _ direction: UndoDirection) -> String {
        // As in the Edit menu, but in quotes. A name inside it gets single ones.
        let name = UndoText.name(change.action.action, labels: labels)
            .replacing("“", with: "‘").replacing("”", with: "’")
        let keyword = (change.keyword ?? change.collection).map { ", “\($0)”," } ?? ""
        let start = if change.changedNothing {
            direction == .undo ? "Couldn't undo" : "Couldn't redo"
        } else {
            direction == .undo ? "Undid" : "Redid"
        }
        var target = change.photoCount > 0 ? " for \(Self.photos(change.photoCount))" : ""
        var leftOutText = Self.photos(change.leftOutCount)
        if case .labelFolders(_, let count) = change.action.action {
            leftOutText = LibrarySummaryText.foldersText(change.leftOutCount)
            // The name of the step has the number of all.
            if let changed = change.folderCount, 0 < changed, changed < count {
                target = " for \(LibrarySummaryText.foldersText(changed))"
            }
        }
        let leftOut = change.leftOutCount > 0
            ? " \(leftOutText) \(change.leftOutCount == 1 ? "was" : "were") left out." : ""
        return "\(start) “\(name)”\(keyword)\(target).\(leftOut)"
            .replacing(",.", with: ".")
    }

    // MARK: - chidori's work

    private func indexJobText(_ job: LoggedIndexJob, _ state: EventState) -> String {
        var sentences: [String]
        if state == .running || state == .interrupted {
            // The numbers are only written when a run ends.
            sentences = ["Indexing."]
        } else {
            let folders = LibrarySummaryText.foldersText(job.folderCount)
            let done = job.indexedCount == job.folderCount
                ? folders : "\(job.indexedCount.formatted()) of \(folders)"
            sentences = ["Indexed \(done) with \(Self.photos(job.photoCount))\(Self.took(job.seconds))."]
        }
        if job.failedCount > 0 {
            sentences.append("\(LibrarySummaryText.foldersText(job.failedCount)) couldn't be read.")
        }
        if job.isResumed { sentences.append("It went on with an earlier job.") }
        if job.isAutomatic { sentences.append("chidori started it for new folders.") }
        return sentences.joined(separator: " ")
    }

    /// " in 4 min, 12 sec", or nothing for less than a second.
    private static func took(_ seconds: Double?) -> String {
        guard let seconds, seconds >= 1 else { return "" }
        let duration = Duration.seconds(seconds).formatted(
            .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))
        return " in \(duration)"
    }

    private static func causeText(of job: LoggedIndexJob) -> String? {
        guard let cause = job.cause else { return nil }
        return switch IndexJobCause(rawValue: cause) {
        case .volumeUnavailable: "the volume wasn't mounted"
        case .volumeDisconnected: "the volume disconnected"
        case .tooManyFailures: "several folders in a row couldn't be read"
        case .decoderMissing: "ffprobe is missing"
        case .catalogDamaged: "the catalog is damaged"
        case .macFull: "there isn't enough space on this Mac"
        case .other: job.error ?? cause
        // Of a newer version.
        case nil: cause
        }
    }

    private static func backupText(_ backup: LoggedBackup, _ state: EventState, isOnNAS: Bool) -> String {
        switch state {
        case .done:
            let start = isOnNAS ? "Backed up to the NAS" : "Copied to iCloud Drive"
            let size = backup.byteCount.map { ": \($0.formatted(.byteCount(style: .file)))" } ?? ""
            // Under a second, there is no time to tell.
            let took = backup.seconds.flatMap { $0 < 1 ? nil : " in \(CatalogBackupText.duration($0))" } ?? ""
            let parts = backup.parts.filter { $0.seconds >= 1 }
                .map { "\(partName($0.name)) \(CatalogBackupText.duration($0.seconds))" }
            return start + size + took + (parts.isEmpty ? "" : " (\(parts.joined(separator: ", ")))") + "."
        case .running:
            let start = isOnNAS ? "Backing up to the NAS" : "Copying to iCloud Drive"
            // Of iCloud Drive, that is what it says already.
            let part = backup.part == LoggedBackupStep.copyingToICloud.rawValue ? nil : backup.part
            return start + (part.map { ", now \(partName($0))" } ?? "") + "."
        default:
            return isOnNAS ? "Backup to the NAS." : "Copy to iCloud Drive."
        }
    }

    private static func partName(_ name: String) -> String {
        switch LoggedBackupStep(rawValue: name) {
        case .copying: "copying"
        case .sending: "sending"
        case .readingBack: "reading back"
        case .copyingToICloud: "into iCloud Drive"
        // Of a newer version.
        case nil: name
        }
    }

    private static func causeText(of backup: LoggedBackup, isOnNAS: Bool) -> String? {
        guard let cause = backup.cause else { return nil }
        return switch LoggedBackupCause(rawValue: cause) {
        case .notConnected: "the volume with the backups wasn't connected"
        case .folderMissing: "the backup folder is gone"
        case .folderInsideLibrary: "the backup folder is inside the library"
        case .tookTooLong: "the NAS didn't answer in time"
        case .noPermission:
            isOnNAS ? "chidori may not write to the backup folder" : "chidori may not use iCloud Drive"
        case .nasFull: "the NAS is full"
        case .nasFailed: "the NAS reported a problem"
        case .copyDamaged: "what arrived on the NAS wasn't what was sent"
        case .macFull: "there isn't enough space on this Mac"
        case .catalogNotCopied: "the catalog couldn't be copied on this Mac"
        case .catalogDamaged: "the catalog is damaged"
        case .unavailable: "iCloud Drive is off, or nobody is signed in"
        case .failed: "iCloud Drive reported a problem"
        // Of a newer version.
        case nil: cause
        }
    }

    /// Videos are called photos here, as in menus, because a line is short.
    private static func photos(_ count: Int) -> String { count == 1 ? "1 photo" : "\(count.formatted()) photos" }
    private static func keywords(_ count: Int) -> String {
        count == 1 ? "a keyword" : "\(count.formatted()) keywords"
    }

    /// How long going through photos took. A single change took no time that matters.
    private static func time(for changed: ChangedPhotos, _ milliseconds: Int64) -> String {
        guard changed.changeCount > 1, milliseconds >= 60_000 else { return "" }
        let duration = Duration.milliseconds(milliseconds)
            .formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
        return " within \(duration)"
    }

    // MARK: - The other columns

    /// Nil for what is simply done.
    private static func stateText(_ state: EventState) -> String? {
        switch state {
        case .done: nil
        case .running: "Still running."
        case .stopped: "Stopped."
        case .failed: "Failed."
        case .interrupted: "chidori ended before it was done."
        // Of a newer version.
        default: "State: \(state.rawValue)."
        }
    }

    /// Nil for a level that this version knows. Those have a symbol instead, and a name.
    private static func unknownLevelText(_ severity: EventSeverity) -> String? {
        switch severity {
        case .routine, .warning, .error: nil
        default: "Level: \(severity.rawValue)."
        }
    }

    static func date(_ milliseconds: Int64) -> Date { Date(timeIntervalSince1970: Double(milliseconds) / 1_000) }

    /// With the day, for where no heading has it.
    static func time(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .shortened) }

    /// The heading above the entries of a day.
    ///
    /// - Parameter today: Any moment of it.
    static func heading(for day: Date, today: Date, calendar: Calendar) -> String {
        if calendar.isDate(day, inSameDayAs: today) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: today), calendar.isDate(day, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        let style = Date.FormatStyle(
            locale: calendar.locale ?? .autoupdatingCurrent, calendar: calendar, timeZone: calendar.timeZone)
            .weekday(.wide).month(.wide).day()
        return day.formatted(calendar.isDate(day, equalTo: today, toGranularity: .year) ? style : style.year())
    }

    /// From when to when it was, with the day.
    static func span(of event: ShownEvent) -> String {
        guard let end = event.endedAt else {
            return "Began \(event.startedAt.formatted(date: .complete, time: .shortened))"
        }
        // The clock can have been set back meanwhile.
        return (event.startedAt..<max(event.startedAt, end)).formatted(date: .complete, time: .shortened)
    }

    /// What the user can do about a warning or an error, or nil if there is nothing: a start after a crash and
    /// missing entries need nothing from him.
    static func advice(for entry: EventLogEntry) -> String? {
        guard entry.severity > .routine, case .unknown(let kind, _) = entry.contents,
              EventKind(rawValue: kind) == nil else { return nil }
        return "A newer version of chidori wrote this. Open the event log there to read what it means."
    }

    static func text(for problem: LoggedFolderProblem) -> String {
        switch problem {
        case .noLibrary: "Can't show the folder, because the library isn't open."
        case .gone(let name): "“\(name)” is no longer in the library. It may have been renamed or moved."
        }
    }

    static func name(of category: EventCategory) -> String {
        switch category {
        case .check: "Checks and Indexing"
        case .backup: "Backups"
        case .changes: "My Changes"
        case .chidori: "chidori"
        }
    }

    /// Nil for what is only routine, and for a level of a newer version, which the text has.
    static func name(of severity: EventSeverity) -> String? {
        switch severity {
        case .warning: "Warning"
        case .error: "Error"
        default: nil
        }
    }

    static func symbol(of severity: EventSeverity) -> String? {
        switch severity {
        case .warning: MessageKind.problem.symbol
        case .error: "xmark.octagon"
        default: nil
        }
    }

    static func name(of level: EventLogFilter.Level) -> String {
        switch level {
        case .everything: "All Levels"
        case .warnings: "Warnings and Errors"
        case .errors: "Errors Only"
        }
    }

    static func name(of time: EventLogFilter.When) -> String {
        switch time {
        case .anyTime: "Any Time"
        case .today: "Today"
        case .last7Days: "Last 7 Days"
        case .last30Days: "Last 30 Days"
        case .dates: "Dates"
        }
    }

    static func categories(_ chosen: Set<EventCategory>) -> String {
        switch chosen.count {
        case 0: "All Categories"
        case 1: chosen.first.map(name(of:)) ?? ""
        case let count: "\(count) Categories"
        }
    }

    /// - Parameter isComplete: False while older entries are still being looked through.
    /// - Parameter total: How many the log has, or nil without a filter or if that isn't known.
    /// - Parameter isShort: Without the word for what is counted.
    static func count(_ count: Int, of total: Int?, isComplete: Bool, isShort: Bool = false) -> String {
        "\(count.formatted())" + (total.map { " of \($0.formatted())" } ?? "")
            + (isShort ? "" : total ?? count == 1 ? " entry" : " entries") + (isComplete ? "" : "…")
    }

    static let reset = "Reset"
    static let empty = "There is nothing in the event log yet. It keeps what you change and what chidori does for 180 days."
    static let nothingFound = "No entries found."
    static let unreadable = "Can't read the event log. Your photos, labels and keywords have nothing to do with that."
    static let nothingSelected = "Select an entry to read all of it. Double-click it to go to its folder."
}
