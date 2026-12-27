import ChidoriDomain
import ChidoriPersistence
import Foundation
import GRDB

/// The one-time takeover of keywords, labels, rejected photos, dates of import and smart collections
/// from LightCraft (#470).
///
/// It only writes to its own folder: into a copy of the catalog, which nobody uses until the
/// maintainer has read the report and wants it. So a trial and the real run are the same.
public struct Takeover {
    public enum Step: Equatable, Sendable {
        case readingLibrary, copyingCatalog, matching, writing, finishing
    }

    /// The names in a run's folder.
    public enum File {
        /// The catalog as it was.
        public static let before = "before.sqlite"
        /// The same with everything that was taken over.
        public static let after = "after.sqlite"
        public static let photos = "photos.sqlite"
        public static let reportData = "report.json"
        public static let reportText = "report.txt"
        /// The same with all rows of each list.
        public static let completeReportText = "report-complete.txt"
        /// Another copy of the catalog, only to compare it with `before` when `after` is put in place.
        static let now = "now.sqlite"
        /// The answer of `check.py`.
        public static let check = "check.json"
        /// What was decided. It goes beside the runs when `after` is put in place, and away again when
        /// the catalog from before comes back. The next run checks that the two belong together.
        public static let taken = RunFolder.taken
        /// The same as the run before has left it. So the check still has it after this run is in place.
        public static let takenBefore = RunFolder.takenBefore
        /// The list of keywords to leave out, as the run has read it.
        public static let leaveOut = RunFolder.leaveOut
        /// LightCraft's files, as they were read.
        public static let library = "library"
    }

    public let library: URL
    public let catalog: URL
    /// For all runs. It needs to be on the same disk as the library, which is cloned into it.
    public let folder: URL
    /// Where the Mac shows the volume of chidori's root folder, such as `/Volumes/photos`. More
    /// than one if LightCraft knows it by several names.
    public let mountPoints: [String]
    /// Whether photos that aren't at their path anymore get what they had, too.
    public let includesMoved: Bool
    /// Whether what the maintainer has added in chidori is removed first. Also what earlier runs gave.
    public let startsClean: Bool

    public init(library: URL, catalog: URL, folder: URL, mountPoints: [String], includesMoved: Bool = false, startsClean: Bool = false) {
        self.library = library
        self.catalog = catalog
        self.folder = folder
        self.mountPoints = mountPoints
        self.includesMoved = includesMoved
        self.startsClean = startsClean
    }

    /// Returns the folder of the run and its report, or throws and leaves nothing.
    ///
    /// - Parameters:
    ///   - openPrograms: The names of chidori and LightCraft if they are running.
    ///   - mark: What this run's catalog and its `taken.sqlite` are recognized by. Not 0.
    ///   - progress: Called at the start of each step, and after each batch that was written. The run
    ///     ends if it throws.
    public func run(
        openPrograms: () -> [String], mark: Int32 = .random(in: 1...Int32.max), progress: (Step) throws -> Void = { _ in }
    ) throws -> (folder: URL, report: TakeoverReport) {
        let open = openPrograms()
        guard open.isEmpty else { throw TakeoverRefusal.programsOpen(open) }
        // Before anything is made there.
        guard !isInside(library, folder.appending(path: RunFolder.taken)) else { throw LibraryRefusal.copyInsideLibrary }
        try requireRunsElsewhere(folder, than: catalog)
        return try RunFolder.use(folder) { folder in
            let work = folder.work
            func file(_ name: String) -> URL { work.appending(path: name) }

            try progress(.readingLibrary)
            let library = try LightCraftLibrary(
                cloning: library, to: work.appending(path: File.library, directoryHint: .isDirectory))
            let leftOut = try leftOutKeywords(of: library, folder)

            try progress(.copyingCatalog)
            try copyCatalog(catalog, to: file(File.before))
            // On the same disk, this takes no time and no space.
            let working = file("working.sqlite")
            try FileManager.default.copyItem(at: file(File.before), to: working)
            let taken = try TakenBefore(folder, startsClean: startsClean)
            let report = try fill(working, library, leftOut, taken, file(File.photos), mark, progress)

            try progress(.finishing)
            try finish(working, as: file(File.after))
            try taken.mark(file(File.after), mark)
            try taken.close()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(report).write(to: file(File.reportData))
            try Data(report.text.utf8).write(to: file(File.reportText))
            try Data(report.completeText.utf8).write(to: file(File.completeReportText))
            return (try folder.finish(), report)
        }
    }

    /// Stops the run if a keyword can't be the same in chidori. The list stays beside the runs.
    private func leftOutKeywords(of library: LightCraftLibrary, _ folder: RunFolder) throws -> [Bool] {
        let file = folder.base.appending(path: RunFolder.leaveOut)
        if !FileManager.default.fileExists(atPath: file.path) { try Data().write(to: file) }
        // The check reads what the run has read, whatever he writes into the list for the next one.
        let copy = folder.work.appending(path: File.leaveOut)
        try FileManager.default.copyItem(at: file, to: copy)
        let leftOut = try keywordsToLeaveOut(copy, among: library.keywords)
        let problems = keywordProblems(library.keywords, leftOut: leftOut)
        let list = folder.base.appending(path: RunFolder.keywordProblems)
        guard problems.isEmpty else {
            try Data(problems.map { $0.text + "\n" }.joined().utf8).write(to: list)
            throw TakeoverRefusal.keywordNames(problems)
        }
        // From an earlier run, and done by now.
        try? FileManager.default.removeItem(at: list)
        return leftOut
    }

    /// Matches the photos with the copy of the catalog, and writes what they get into it.
    private func fill(
        _ working: URL, _ library: LightCraftLibrary, _ leftOut: [Bool], _ taken: TakenBefore, _ photos: URL,
        _ mark: Int32, _ progress: (Step) throws -> Void
    ) throws -> TakeoverReport {
        let catalog = try CatalogDatabase(path: working.path)
        guard let root = try catalog.rootFolder() else { throw TakeoverRefusal.noRootFolder }
        // For what chidori itself never does.
        let direct = try DatabaseQueue(path: working.path)
        if !startsClean { try direct.read(taken.requireSameCatalog) }
        let removed = startsClean ? try startClean(catalog, direct) : nil
        try skipKeywordIDs(direct, by: mark)
        let folders = try catalog.folders()
        let places = try PhotoPlaces(mountPoints: mountPoints, root: root.path, folders: folders)

        try progress(.matching)
        let output = try DatabaseQueue(path: photos.path)
        var matches = try output.write { output in
            try direct.read { db in
                try matchPhotos(
                    of: library, in: db, places: places, before: taken, includesMoved: includesMoved, writingTo: output)
            }
        }
        try output.close()

        try progress(.writing)
        let treeBefore = try catalog.keywordTree()
        let keywordPlaces = try placeKeywords(library.keywords, leftOut: leftOut, before: taken.keywordIDs(), in: catalog)
        let gifts = try Gifts(matches, keywordPlaces, before: taken)
        let given = try gifts.write(keywordPlaces, to: catalog) { try progress(.writing) }
        let datesChanged = try setDatesAdded(gifts.datesAdded, direct) { try progress(.writing) }
        try direct.close()
        let folderLabels = try giveFolderLabels(
            library.labeledFolders, matches.places, to: catalog, before: taken.labeledFolderIDs())
        let labelNames = try giveLabelNames(library.labelNames, to: catalog, before: taken.labelNames())
        let tree = try catalog.keywordTree()
        let shared = try matches.records.map { try SharedPhotos($0, library, keywordPlaces, in: catalog, file: working) }
        // It would stay in memory twice.
        matches.records = nil
        var collections = try CollectionPlacer(
            library, RuleTranslator(library, keywordPlaces, tree, matches.places), shared, before: taken.collections(), in: catalog)
        try collections.placeAll { try progress(.writing) }
        var keywordIDs: [ExactText: Int64] = [:]
        for (keyword, place) in zip(library.keywords, keywordPlaces) {
            if let id = place.id { keywordIDs[comparedPath(keyword.path)] = id }
        }
        try taken.add(
            gifts.taken, keywords: keywordIDs, labelNames: labelNames.compactMap { $0.result.isDecided ? $0.label : nil },
            folderIDs: folderLabels.compactMap { $0.result.isDecided ? $0.id : nil }, collections: collections.taken)

        var report = TakeoverReport()
        report.mountPoints = mountPoints
        report.add(library)
        report.add(matches, includesMoved: includesMoved)
        report.labels = .init(given: gifts.labels.values.reduce(0) { $0 + $1.count }, alreadyThere: gifts.labelsAlreadyThere)
        report.rejections = .init(given: gifts.rejected.count, alreadyThere: gifts.rejectionsAlreadyThere)
        report.labelNames = labelNames
        report.folderLabels = folderLabels
        report.datesAdded = .init(given: datesChanged, alreadyThere: gifts.datesAdded.count - datesChanged)
        report.removed = removed
        report.respelledFolders = matches.photosInRespelledFolders
            .sorted { $0.key.text.utf8.lexicographicallyPrecedes($1.key.text.utf8) }
            .compactMap { path, photos in
                matches.places.folder(at: path.text).respelled.map { folder in
                    var folder = folder
                    folder.photos = photos
                    return folder
                }
            }
        report.onlyOnCopies = gifts.onlyOnCopies
        report.unsupportedWithKeywords = gifts.unsupportedWithKeywords
        report.unsupportedRejected = gifts.unsupportedRejected
        report.decidedBefore = gifts.decidedBefore
        report.collections = try collections.report()
        report.comparedPhotos = shared?.count ?? 0
        report.newCollectionFolders = collections.taken.folders.count
        let namesBefore = Set(treeBefore.keywords.map(\.name.canonicalText))
        report.keywords = library.keywords.indices.map { position in
            let place = keywordPlaces[position]
            let path = place.id.map { tree.path(of: $0) }
            return TakeoverReport.Keyword(
                path: library.keywords[position].path, state: place.state, chidoriPath: path?.map(\.name.text), id: place.id,
                photos: matches.keywordPhotoCounts[position], given: given[position],
                alreadyThere: place.id == nil ? 0 : gifts.keywords[position].count - given[position],
                skipped: gifts.skippedKeywords[position],
                nameIsElsewhere: place.state == .new && (path?.last.map { namesBefore.contains($0.name.canonicalText) } ?? false))
        }
        try report.add(gifts, matches.moved, from: catalog, folders.map(\.id))
        return report
    }

    /// Makes one file of the working copy, checks it, and removes the working copy.
    private func finish(_ working: URL, as file: URL) throws {
        // In a function of its own, so that nobody has the working copy open when it is removed.
        func copy() throws { _ = try CatalogDatabase(path: working.path).copyCatalog(toFileAtPath: file.path) }
        try copy()
        try FileManager.default.removeItem(at: working)
        try removeCatalogLogs(working)
    }
}

/// Keywords made from now on get numbers that no other catalog gives: `mark` is another one for each run.
///
/// chidori's settings remember the keywords used last, and the one for ⇧K, by their numbers. After going back to the
/// catalog from before, which has to stay as it was, its next keyword would otherwise get the number of one that was
/// made in this copy, and ⇧K would add that to photos.
func skipKeywordIDs(_ copy: DatabaseQueue, by mark: Int32) throws {
    try copy.write { db in
        // SQLite's own table for `AUTOINCREMENT`, with the last number of each table that ever had one.
        try db.execute(sql: "UPDATE sqlite_sequence SET seq = seq + ? WHERE name = 'keywords'", arguments: [mark])
        guard db.changesCount == 0 else { return }
        try db.execute(sql: "INSERT INTO sqlite_sequence (name, seq) VALUES ('keywords', ?)", arguments: [mark])
    }
}

/// Gives LightCraft's names to the labels that have none of their own in chidori.
func giveLabelNames(
    _ names: [Label: String], to catalog: CatalogDatabase, before: Set<Label>
) throws -> [TakeoverReport.LabelName] {
    // In a fixed order, because two labels can't have the same name.
    try Label.allCases.compactMap { label in
        guard let typed = names[label] else { return nil }
        let result: TakeoverReport.LabelName.Result
        do {
            if before.contains(label) {
                result = .takenBefore
            } else if let own = try catalog.labelNames()[label] {
                result = .alreadyThere(own.text)
            } else if let name = try LabelName(typed), let given = try catalog.setLabelName(name, for: label)[label] {
                result = .given(given.text)
            } else {
                result = .noOwnName
            }
        } catch CatalogError.labelNameTooLong {
            result = .tooLong
        } catch CatalogError.labelNameTaken(let other) {
            result = .taken(by: other)
        } catch CatalogError.labelNameMeansNone {
            result = .meansNoLabel
        }
        return .init(label: label, name: typed, result: result)
    }
}

private extension TakeoverReport.LabelName.Result {
    /// A refused name isn't, because he can still change it in LightCraft.
    var isDecided: Bool {
        switch self {
        case .given, .alreadyThere, .takenBefore: true
        case .noOwnName, .tooLong, .taken, .meansNoLabel: false
        }
    }
}

private extension KeywordPlace {
    var state: TakeoverReport.Keyword.State {
        switch self {
        case .chidori(_, isNew: true): .new
        case .chidori: .existing
        case .leftOut: .leftOut
        case .removedInChidori: .removedInChidori
        }
    }
}

private extension TakeoverReport {
    mutating func add(_ library: LightCraftLibrary) {
        photos = library.photoCount
        synonyms = library.keywords.reduce(0) { $0 + $1.synonymCount }
        keywordsWithExportOptions = library.keywords.count(where: \.hasExportOptions)
        keywordsForPersons = library.keywords.count(where: \.isPerson)
        damagedLogs = library.damagedLogs
        keptCopies = library.keptCopies
        normalCollections = library.albums.count { $0.photoCount > 0 }
        covers = library.albums.count(where: \.hasCover)
        orderedByHand = library.albums.count(where: \.isOrderedByHand)
    }

    mutating func add(_ matches: Matches, includesMoved: Bool) {
        starred = matches.starred
        picked = matches.picked
        deleted = matches.deleted
        browsed = matches.browsed
        copies = matches.copies
        results = Dictionary(uniqueKeysWithValues: matches.results.map { ($0.key.rawValue, $0.value) })
        movedWereTaken = includesMoved
    }

    /// Looks up the paths, and what comes after the takeover.
    mutating func add(_ gifts: Gifts, _ moved: [Moved], from catalog: CatalogDatabase, _ folderIDs: [Int64]) throws {
        func paths(_ ids: [Int64]) throws -> [Int64: String] {
            Dictionary(uniqueKeysWithValues: try catalog.mediaItems(ids: ids).map { ($0.id, $0.path.displayPath) })
        }
        let newPaths = try paths(moved.map(\.itemID))
        self.moved = moved
        for position in moved.indices { self.moved[position].to = newPaths[moved[position].itemID] ?? "" }
        let conflictPaths = try paths(gifts.conflicts.map(\.itemID))
        conflicts = gifts.conflicts.map { .init(itemID: $0.itemID, path: conflictPaths[$0.itemID] ?? "", kind: $0.kind) }

        missing = gifts.missing.count
        let given = gifts.itemIDs.sorted()
        for start in stride(from: 0, to: given.count, by: 10_000) {
            withTwin += try catalog.itemIDsWithTwins(
                among: Array(given[start..<min(start + 10_000, given.count)]), includingCopies: false).count
        }
        // As the daily check asks for them.
        for start in stride(from: 0, to: folderIDs.count, by: 50) {
            withoutFingerprint += try catalog.annotatedItemIDsWithoutFingerprint(
                inFolders: Array(folderIDs[start..<min(start + 50, folderIDs.count)])).count
        }
    }
}
