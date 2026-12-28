import ChidoriDomain
import Foundation

/// What a run did. As JSON in `report.json` for the check afterwards, and as text for the
/// maintainer. `photos.sqlite` has each photo that has something or wasn't found.
public struct TakeoverReport: Encodable, Equatable, Sendable {
    public struct PhotoCount: Encodable, Equatable, Sendable {
        /// Records of LightCraft.
        public var all = 0
        /// Those that have keywords, a label, or are rejected.
        public var withSomething = 0

        mutating func add(_ hasSomething: Bool) {
            all += 1
            if hasSomething { withSomething += 1 }
        }
    }

    public struct Given: Encodable, Equatable, Sendable {
        public var given = 0
        public var alreadyThere = 0
    }

    public struct Moved: Encodable, Equatable, Sendable {
        public let photoID: UInt64
        /// In LightCraft.
        public let from: String
        /// In chidori.
        public internal(set) var to = ""
        public let itemID: Int64
    }

    public struct Keyword: Encodable, Equatable, Sendable {
        public enum State: String, Encodable, Sendable {
            case new, existing, leftOut, removedInChidori
        }

        /// In LightCraft.
        public let path: [String]
        public let state: State
        /// In chidori, if it is there. After an earlier run or with another spelling, it can differ.
        public let chidoriPath: [String]?
        public let id: Int64?
        /// Records of LightCraft that have it themselves, not only one inside it.
        public let photos: Int
        /// Photos in chidori.
        public let given: Int
        public let alreadyThere: Int
        /// Photos that chidori has, but that don't get it, because it was left out or removed.
        public let skipped: Int
        /// For a new one: chidori had this name in another place already.
        public let nameIsElsewhere: Bool
    }

    public struct Conflict: Encodable, Equatable, Sendable {
        public enum Kind: Encodable, Equatable, Sendable {
            case otherLabel(lightCraft: Label, chidori: Label)
            case labelsOfSeveralRecords([Label], isMissingOnOne: Bool)
            /// chidori's stars stay, and the photo isn't rejected.
            case stars(Int)
            case notRejectedInAllRecords
        }

        public let itemID: Int64
        public let path: String
        public let kind: Kind
    }

    public struct LabelName: Encodable, Equatable, Sendable {
        public enum Result: Encodable, Equatable, Sendable {
            /// As chidori stores it, without what can't be seen.
            case given(String)
            case alreadyThere(String)
            /// An earlier run gave it, and it may have been changed since.
            case takenBefore
            /// It is the word for the color, or has nothing that can be seen.
            case noOwnName
            case tooLong
            case taken(by: Label)
            /// chidori calls the choice without a label that.
            case meansNoLabel
        }

        public let label: Label
        public let name: String
        public let result: Result
    }

    /// A folder that has a color label in LightCraft.
    public struct FolderLabel: Encodable, Equatable, Sendable {
        public enum Result: Encodable, Equatable, Sendable {
            case given, alreadyThere
            /// chidori's stays.
            case otherLabel(Label)
            /// LightCraft has the folder more than once, with several labels, so it gets none.
            case severalLabels
            /// An earlier run gave it, or found another one, and it may have been changed since.
            case takenBefore
            /// chidori doesn't know the folder. A later run can.
            case unknownFolder
            case secondName
            /// On another volume, or not below chidori's root folder.
            case outsideRoot
        }

        /// In LightCraft.
        public let path: String
        public let label: Label
        public let id: Int64?
        public let chidoriPath: String?
        public let result: Result
    }

    /// A folder with photos that has another name in LightCraft than in chidori, or two names on the NAS.
    public struct RespelledFolder: Encodable, Equatable, Sendable {
        public enum Spelling: String, Encodable, Sendable {
            /// Only upper and lower case differ, and there is no other folder that it can be. Its photos
            /// were taken.
            case otherCase
            /// It, or one above it, has a second name that differs only by case or accents. Both programs
            /// use the same one, so its photos were taken.
            case sameOfTwo
            /// They don't, so nothing was taken.
            case otherOfTwo
        }

        /// In LightCraft.
        public let path: String
        /// The folder that it is in chidori, or probably is.
        public let chidoriPath: String?
        public let spelling: Spelling
        /// Directly in it, in LightCraft.
        public internal(set) var photos: Int
    }

    /// What was in chidori and is gone, because the run was told to start clean.
    public struct Removed: Encodable, Equatable, Sendable {
        public struct Keyword: Encodable, Equatable, Sendable {
            public let path: [String]
            public let photos: Int
        }

        public struct FolderLabel: Encodable, Equatable, Sendable {
            public let path: String
            public let label: String
        }

        public internal(set) var keywords: [Keyword] = []
        /// Each with the folders that it was in.
        public internal(set) var collections: [[String]] = []
        public internal(set) var collectionFolders: [[String]] = []
        public internal(set) var folderLabels: [FolderLabel] = []
        /// How many photos had each label.
        public internal(set) var labels: [String: Int] = [:]
        public internal(set) var starred = 0
        public internal(set) var rejected = 0
    }

    /// A smart collection of LightCraft.
    public struct Collection: Encodable, Equatable, Sendable {
        public enum State: String, Encodable, Sendable {
            case new, takenBefore, removedInChidori, refused
            /// An earlier run took it over. It stays in chidori.
            case removedInLightCraft
        }

        /// The keywords that a rule about their text stands for now.
        public struct KeywordRule: Encodable, Equatable, Sendable {
            public struct Named: Encodable, Equatable, Sendable {
                /// In LightCraft.
                public let path: [String]
                /// Whether those inside it count too, also later ones.
                public let includesNested: Bool
            }

            public let text: String
            public let keywords: [Named]
        }

        /// Photos that both programs have, and that only one of them finds.
        public struct Difference: Encodable, Equatable, Sendable {
            /// What chidori knows about these photos, or can't have for them, unlike LightCraft.
            public enum Reason: String, Encodable, CaseIterable, Sendable {
                case hidden, severalRecords, unsupported, keywordLeftOut, mergedKeywords, otherKeywords, fileDate, otherDate, otherLabel,
                     otherRejection, moved
                /// Only for one that an earlier run took over. Its rules, or those of one that it uses,
                /// were changed in one of the programs, or there are more keywords or folders by now.
                case otherRules
                /// Also only for such a one: the rules would be wrong for these photos if it was taken
                /// over now. The earlier run didn't have them to compare.
                case wrongTranslation
            }

            public let reason: Reason
            /// Only chidori finds them.
            public let more: Int
            /// Only LightCraft finds them.
            public let fewer: Int
            /// Of a few of them, in chidori.
            public let paths: [String]
        }

        /// Photos that LightCraft has in it, virtual copies among them, and that nobody can compare.
        public struct Uncompared: Encodable, Equatable, Sendable {
            public let reason: PhotoResult
            public let count: Int
        }

        /// What was done in LightCraft since an earlier run took it over.
        public enum Change: String, Encodable, Sendable {
            case rules, place
        }

        public let albumID: UInt64
        /// In LightCraft, with the folders that it is in.
        public let path: [String]
        public let state: State
        public let id: Int64?
        /// In chidori, if it is there. A name that was taken has got a number.
        public let chidoriPath: [String]?
        /// How many photos a new one finds in chidori, missing ones among them.
        public let photos: Int?
        /// For one that is refused, everything that chidori doesn't have.
        public let reasons: [CollectionRefusal]
        public let keywordRules: [KeywordRule]
        /// Empty if it finds the same.
        public let differences: [Difference]
        /// False if nobody knows, because LightCraft's rules changed to some that this program doesn't
        /// know, or because chidori can't open it anymore. Only for one that an earlier run took over.
        public let isCompared: Bool
        /// How many of the photos that both programs have are in it, in either of the two. If there are
        /// none, no difference means nothing.
        public let comparedPhotos: Int
        public let uncompared: [Uncompared]
        public let changes: [Change]

        /// It has no photo that both programs have, so nobody knows whether they agree about it.
        public var hasNothingCompared: Bool { (state == .new || state == .takenBefore) && isCompared && comparedPhotos == 0 }
    }

    /// For the check, which can't know it otherwise.
    public var mountPoints: [String] = []

    // LightCraft's library
    public var photos = 0
    public var starred = 0
    public var picked = 0
    public var deleted = 0
    public var browsed = 0
    public var copies = 0
    public var synonyms = 0
    public var keywordsWithExportOptions = 0
    public var keywordsForPersons = 0
    public var damagedLogs: [String] = []
    /// Files that LightCraft kept when it upgraded the library.
    public var keptCopies = 0
    /// Collections that photos were put in by hand.
    public var normalCollections = 0
    public var covers = 0
    /// Collections and folders with a place, or an order of their photos, that was chosen by hand.
    public var orderedByHand = 0

    // What was found
    public var results: [String: PhotoCount] = [:]
    public var movedWereTaken = false
    public var moved: [Moved] = []
    public var respelledFolders: [RespelledFolder] = []

    /// Nil if the run wasn't told to start clean.
    public var removed: Removed?

    // What was given
    public var keywords: [Keyword] = []
    public var labels = Given()
    public var rejections = Given()
    public var labelNames: [LabelName] = []
    /// All folders that have a label in LightCraft.
    public var folderLabels: [FolderLabel] = []
    /// Photos that have LightCraft's date of import as Date Added now.
    public var datesAdded = Given()
    /// All smart collections, also those that weren't given.
    public var collections: [Collection] = []
    public var newCollectionFolders = 0
    /// Photos that both programs have. Only these count for the differences.
    public var comparedPhotos = 0

    // What wasn't
    public var conflicts: [Conflict] = []
    /// Labels and rejections that only a virtual copy has.
    public var onlyOnCopies = 0
    public var unsupportedWithKeywords = 0
    public var unsupportedRejected = 0
    /// Photos in chidori with a record that is new since an earlier run, which had others of the
    /// same file. What was decided then stays.
    public var decidedBefore = 0

    // What to know about chidori afterwards
    /// Got something, but the file isn't there now.
    public var missing = 0
    /// Got something, and another photo has the same size and time.
    public var withTwin = 0
    /// Everything in chidori that has a label, a rating or keywords and no fingerprint yet.
    public var withoutFingerprint = 0

    /// How long reading them takes at least: 41 ms for each, one after the other
    /// (docs/benchmarks/index-reads.md).
    public var hoursOfReading: Double { Double(withoutFingerprint) * 0.041 / 3_600 }

    public subscript(result: PhotoResult) -> PhotoCount { results[result.rawValue] ?? PhotoCount() }
}

extension Label: Encodable {}

extension TakeoverReport {
    /// The report for the maintainer, with only the beginning of long lists. `report-complete.txt` and
    /// `report.json` have all of each.
    public var text: String { text(rowsInList: 20) }
    public var completeText: String { text(rowsInList: .max) }

    /// In chidori. LightCraft can have one of its folders by several paths.
    private func folderCount(_ result: FolderLabel.Result) -> Int {
        Set(folderLabels.lazy.filter { $0.result == result }.map(\.id)).count
    }

    /// First what was taken, then what wasn't and why, then what he has to decide. The lists that he only
    /// has to look at come last.
    private func text(rowsInList limit: Int) -> String {
        var lines = ["LightCraft has \(photos) photos, virtual copies among them."]
        func part(_ title: String) { lines += ["", "", title] }
        func section(_ title: String, _ rows: [String]) {
            guard !rows.isEmpty else { return }
            lines += ["", title] + rows.prefix(limit).map { "  " + visible($0) }
            if rows.count > limit { lines.append("  … and \(rows.count - limit) more, in \(Takeover.File.completeReportText)") }
        }
        func count(_ number: Int, _ text: String) -> [String] { number == 0 ? [] : ["\(number) \(text)"] }
        func counts(_ results: [(PhotoResult, String)]) -> [String] {
            results.compactMap { result, text in
                let count = self[result]
                return count.all == 0 ? nil : "\(count.all) \(text) (\(count.withSomething) of them with something to take)"
            }
        }
        func differing(_ state: Collection.State) -> [String] {
            collections.filter { $0.state == state && !$0.differences.isEmpty }.flatMap { [$0.text] + $0.differences.map(\.text) }
        }

        part("1. WHAT WAS TAKEN")
        if let removed {
            section("Removed first, because this run was told to start clean", [
                "\(removed.labels.values.reduce(0, +)) labels, \(removed.starred) ratings with stars and \(removed.rejected) rejections of photos",
                "\(removed.keywords.count) keywords, \(removed.collections.count) smart collections, \(removed.collectionFolders.count) folders for them "
                    + "and \(removed.folderLabels.count) labels of folders, each listed below",
            ])
        }
        section("Photos that chidori has too", counts([
            (.found, "at the same path"),
            (.moved, movedWereTaken ? "moved, and taken" : "probably moved, not taken"),
            (.takenBefore, "taken by an earlier run"),
        ]))
        section("They got", [
            "\(keywords.count { $0.state == .new }) new keywords, \(keywords.reduce(0) { $0 + $1.given }) times on photos "
                + "(\(keywords.reduce(0) { $0 + $1.alreadyThere }) were there already)",
            "\(labels.given) labels (\(labels.alreadyThere) were there already)",
            "\(rejections.given) rejected photos (\(rejections.alreadyThere) were already)",
            "\(datesAdded.given) dates of import as Date Added (\(datesAdded.alreadyThere) were the same already). Photos that LightCraft doesn't have keep theirs",
        ])
        section("chidori also got", [
            "\(folderCount(.given)) labels of folders (\(folderCount(.alreadyThere)) were there already)",
            "\(collections.count { $0.state == .new }) smart collections in \(newCollectionFolders) new folders",
        ] + count(collections.count { $0.state == .new && !$0.differences.isEmpty },
                  "OF THEM FIND OTHER PHOTOS than in LightCraft, see part 3")
            + count(collections.count { $0.state == .new && $0.hasNothingCompared }, "of them have NO PHOTO that could be compared, see part 3"))
        section("Among the photos, and taken like all others", count(copies, "virtual copies") + count(deleted, "recently deleted photos")
            + count(browsed, "photos that were only browsed. They keep their Date Added"))

        part("2. WHAT WASN'T TAKEN, AND WHY")
        section("Photos that weren't found, so nothing of them was taken", counts([
            (.notIndexed, "in folders that chidori hasn't indexed completely. A later run finds them"),
            (.gone, "gone: chidori knows the folder, and they aren't in it"),
            (.otherSize, "with another file size at the same path"),
            (.otherPixels, "with another size in pixels at the same path"),
            (.ambiguous, "maybe moved, but more than one photo fits"),
            (.severalMissing, "that fit several missing photos in chidori"),
            (.secondSpelling, "that have, or whose folder has, a second name that differs only by case or accents, see part 3"),
            (.unknownSize, "whose file size LightCraft doesn't know"),
            (.otherVolume, "that aren't on this volume"),
            (.outsideRoot, "outside chidori's root folder"),
            (.noPath, "without a usable path"),
            (.otherFileBefore, "that were another file in an earlier run"),
        ]))
        section("Smart collections that were REFUSED, because chidori doesn't have their rules", collections.filter { $0.state == .refused }.map {
            "\($0.shownPath): \($0.reasons.map(\.text).joined(separator: "; "))"
        })
        section("Labels and rejections that contradict something. What chidori has stays", conflicts.map { "\($0.path): \($0.kind.text)" })
        section("Folders that didn't get their label", folderLabels.filter { !$0.result.isGood }.map(\.text))
        section("Labels, rejections and keywords that couldn't be given", count(onlyOnCopies, "labels and rejections that only a virtual copy has")
            + count(unsupportedWithKeywords, "files with keywords that chidori can't show. They can only have a label")
            + count(unsupportedRejected, "rejected files that chidori can't show")
            + count(decidedBefore, "photos that an earlier run has taken, and that have a new record in LightCraft since"))
        section("LightCraft has these too, and chidori has no place for them or wasn't asked to take them",
            ["Crops and all other edits, titles, captions, capture dates, cameras and lenses. KEEP THE LIGHTCRAFT LIBRARY for them"]
            + count(starred, "photos with stars") + count(picked, "picked photos") + count(synonyms, "synonyms of keywords")
            + count(keywordsWithExportOptions, "keywords with export options")
            + count(keywordsForPersons, "keywords that are marked as persons. Each comes along as a keyword like any other")
            + count(normalCollections, "collections that photos were put in by hand") + count(covers, "covers of collections")
            + count(orderedByHand, "collections or folders ordered by hand"))
        section("LightCraft set these logs aside once, so changes may be missing", damagedLogs)
        section("Beside the library, and not read", count(keptCopies, "copies from before LightCraft upgraded it"))

        part("3. WHAT YOU HAVE TO DECIDE")
        section("Are these differences right? Smart collections that find OTHER PHOTOS than in LightCraft, of the \(comparedPhotos) that both have",
            differing(.new))
        section("Look at these in chidori. Smart collections without any photo that both programs have. NOBODY KNOWS YET whether they find the same",
            collections.filter { $0.hasNothingCompared && !$0.isChanged }.map(\.text))
        if !movedWereTaken {
            section("Are these the same photos? They were probably moved, and weren't taken. If all are right, run it again with --include-moved",
                moved.map(\.text))
        }
        section("Folders that have two names on the NAS, and the programs use different ones. Nothing was taken. Give one of the two another name, or leave it",
            respelledFolders.filter { $0.spelling == .otherOfTwo }.map(\.text))
        section("Names of labels that chidori refuses. Change them in LightCraft, or type others in chidori later",
            labelNames.filter(\.result.isRefused).map(\.text))
        section("Do you want all keywords?", [
            "The list of them is in \(Takeover.File.completeReportText). Write those that you don't want into \(RunFolder.leaveOut), one on each line, and run it again",
        ])

        part("4. WHAT COMES NEXT")
        section("If this is right", Self.nextSteps)
        section("Afterwards", [
            "\(missing) of the photos that got something aren't in their place now",
            "\(withTwin) of them have the size and time of another one, so nobody can tell if the two changed places",
            "\(withoutFingerprint) photos with a label, a rating or keywords have no fingerprint yet. Reading them takes at least "
                + String(format: "%.1f hours", locale: Locale(identifier: "en_US_POSIX"), hoursOfReading)
                + ". Don't move or rename files on the NAS before",
        ])

        part("5. LISTS TO LOOK AT")
        if movedWereTaken { section("Moved photos, taken", moved.map(\.text)) }
        section("Smart collections that find the same photos of those that both programs have, with the number of photos in chidori, also those that LightCraft doesn't have",
            collections.filter { $0.state == .new && $0.differences.isEmpty && !$0.hasNothingCompared }.map(\.text))
        section("Smart collections of earlier runs that were changed or deleted since. They stay as they are in chidori",
            collections.filter { $0.isChanged }.map(\.text))
        section("Smart collections of earlier runs that find other photos by now", differing(.takenBefore))
        section("Other smart collections of earlier runs",
            collections.filter { $0.state == .takenBefore && !$0.isChanged && $0.differences.isEmpty && !$0.hasNothingCompared }.map(\.text))
        section("Keywords that rules about their text stand for now. Later ones are only found inside those with “and all inside”",
            collections.flatMap { collection in
                collection.keywordRules.map { rule in
                    "\(collection.shownPath): “\(rule.text)” stands for "
                        + rule.keywords.map { $0.path.joined(separator: "|") + ($0.includesNested ? " and all inside" : "") }
                        .joined(separator: ", ")
                }
            })
        section("Folders that chidori writes in other upper and lower case, with their photos in LightCraft. They were taken",
            respelledFolders.filter { $0.spelling == .otherCase }.map(\.text))
        section("Folders that have two names on the NAS. Both programs use the same one, so their photos were taken",
            respelledFolders.filter { $0.spelling == .sameOfTwo }.map(\.text))
        section("Folders that have their label", folderLabels.filter(\.result.isGood).map(\.text))
        section("Names of the labels", labelNames.filter { !$0.result.isRefused }.map(\.text))
        section("Keywords, with the number of photos in LightCraft", keywords
            .map { (key: $0.path.map { $0.lowercased() }, text: $0.text) }
            // Each one before those inside it.
            .sorted { $0.key.lexicographicallyPrecedes($1.key) }.map(\.text))
        if let removed {
            section("Keywords that were removed, with the number of their photos",
                removed.keywords.map { "\($0.path.joined(separator: "|")) — \($0.photos)" })
            section("Smart collections that were removed", removed.collections.map { $0.joined(separator: " > ") })
            section("Folders for them that were removed", removed.collectionFolders.map { $0.joined(separator: " > ") })
            section("Folders whose label was removed", removed.folderLabels.map { "\($0.path), \($0.label)" })
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The commands are in the Justfile, and `README.md` beside this program says more.
    static let nextSteps = [
        "Let this run be checked in a second way: just take-over-check FOLDER_OF_THIS_RUN",
        "Before you put it in place, chidori needs a backup from today. If there is none, make one with Back Up Now, and then a new run",
        "Put \(Takeover.File.after) in place: just take-over place CATALOG FOLDER_OF_THIS_RUN --backups FOLDER_OF_THE_BACKUPS",
        "To go back to the catalog from before: just take-over back CATALOG FOLDER_OF_THIS_RUN",
        "Don't move these files by hand: a catalog and its \(Takeover.File.taken) are of no use without each other",
    ]
}

/// Names from outside can have line breaks and characters that change the direction of the text.
package func visible(_ text: String) -> String {
    String(text.unicodeScalars.reduce(into: String.UnicodeScalarView()) { result, scalar in
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator:
            result.append(contentsOf: "\\u{\(String(scalar.value, radix: 16, uppercase: true))}".unicodeScalars)
        default: result.append(scalar)
        }
    })
}

private extension TakeoverReport.Keyword {
    var text: String {
        // First as in the file with the keywords to leave out.
        var text = "\(path.joined(separator: "|")) — \(photos)"
        switch state {
        case .new: text += nameIsElsewhere ? ", new, but chidori has this name in another place too" : ", new"
        case .existing: text += ", was there"
        case .leftOut: text += ", LEFT OUT on \(skipped) photos"
        case .removedInChidori: text += ", removed in chidori since the last run, not given to \(skipped) photos"
        }
        if let chidoriPath, !zip(chidoriPath, path).allSatisfy({ $0.unicodeScalars.elementsEqual($1.unicodeScalars) })
            || chidoriPath.count != path.count {
            text += " as \(chidoriPath.joined(separator: " > "))"
        }
        return text
    }
}

private extension TakeoverReport.Collection {
    var shownPath: String { path.joined(separator: " > ") }

    var text: String {
        guard state != .removedInChidori else { return "\(shownPath) — deleted in chidori since the last run" }
        var text = shownPath + (photos.map { " — \($0) photos, new" } ?? " — taken by an earlier run")
        if let chidoriPath, chidoriPath != path { text += ", as \(chidoriPath.joined(separator: " > "))" }
        if state == .removedInLightCraft { return text + ", DELETED in LightCraft since" }
        if changes.contains(.rules) { text += ", with OTHER RULES in LightCraft since" }
        if changes.contains(.place) { text += ", renamed or moved in LightCraft since" }
        if !isCompared { text += ", not compared, because one of the two programs can't tell what it finds" }
        if !uncompared.isEmpty {
            text += ". \(uncompared.reduce(0) { $0 + $1.count }) of its photos in LightCraft couldn't be compared: "
                + uncompared.map { "\($0.count) \($0.reason.uncomparedText)" }.joined(separator: ", ")
        }
        return text
    }


    /// Whether an earlier run took it over and something happened to it since.
    var isChanged: Bool {
        switch state {
        case .new, .refused: false
        case .removedInChidori, .removedInLightCraft: true
        case .takenBefore: !changes.isEmpty || !isCompared
        }
    }
}

private extension TakeoverReport.Collection.Difference {
    var text: String {
        let count = [(more, "more"), (fewer, "fewer")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " and ")
        return "  \(count): \(reason.text). Such as \(paths.joined(separator: ", "))"
    }
}

private extension TakeoverReport.Collection.Difference.Reason {
    var text: String {
        switch self {
        case .hidden: "recently deleted or only browsed in LightCraft, which shows them in no collection"
        case .severalRecords: "LightCraft has them more than once, such as with virtual copies, and doesn't find each"
        case .unsupported: "chidori can't show these files, so they have no keywords and no date there and aren't rejected"
        case .keywordLeftOut: "a keyword of theirs was left out"
        case .mergedKeywords: "keywords that are different in LightCraft, or written in different ways, are one keyword in chidori"
        case .otherKeywords: "they have other keywords in chidori"
        case .fileDate: "chidori knows no capture date. LightCraft may have taken the date of the file"
        case .otherDate: "they have another capture date in chidori"
        case .otherLabel: "they have another label in chidori, or only one of the two programs has one"
        case .otherRejection: "they are rejected in only one of the two programs"
        case .moved: "they are in another folder in chidori"
        case .otherRules: "the rules, or those of a collection that it uses, or the keywords or folders in them, are others by now"
        case .wrongTranslation: "THE RULES IN CHIDORI ARE WRONG for them, whatever was changed since. Earlier runs couldn't compare these photos"
        }
    }
}

private extension PhotoResult {
    /// Why a photo couldn't be compared, in short.
    var uncomparedText: String {
        switch self {
        case .found: "found"
        case .moved: "probably moved, not taken"
        case .takenBefore: "taken by an earlier run, not found anymore"
        case .notIndexed: "not indexed yet"
        case .gone: "gone"
        case .otherSize: "with another file size"
        case .otherPixels: "with another size in pixels"
        case .severalMissing, .ambiguous: "that fit more than one photo"
        case .secondSpelling: "with a second name"
        case .unknownSize: "of unknown file size"
        case .otherVolume: "on another volume"
        case .outsideRoot: "outside the root folder"
        case .noPath: "without a usable path"
        case .otherFileBefore: "that were another file before"
        }
    }
}

private extension TakeoverReport.Conflict.Kind {
    var text: String {
        switch self {
        case .otherLabel(let lightCraft, let chidori): "\(lightCraft.rawValue) in LightCraft, stays \(chidori.rawValue)"
        case .labelsOfSeveralRecords(let labels, let isMissingOnOne):
            "LightCraft has it more than once, as "
                + (labels.map(\.rawValue) + (isMissingOnOne ? ["without a label"] : [])).joined(separator: " and ")
                + ", so it gets none"
        case .stars(let stars): "rejected in LightCraft, keeps its stars (\(stars))"
        case .notRejectedInAllRecords: "LightCraft has it more than once, and not each is rejected, so it isn't"
        }
    }
}

private extension TakeoverReport.RespelledFolder {
    var text: String {
        // Then nobody would see a difference. Swift's `hasSuffix` doesn't either.
        let looksAlike = spelling == .otherOfTwo && chidoriPath.map { path.hasSuffix("/" + $0) } ?? false
        return "\(path) → \(chidoriPath ?? "chidori doesn't know it") — \(photos)" + (looksAlike ? ", with the same letters stored in another way" : "")
    }
}

private extension TakeoverReport.Moved {
    var text: String { "\(from) → \(to)" }
}

private extension TakeoverReport.FolderLabel {
    var text: String { "\(path), \(label.rawValue): \(result.text)" }
}

private extension TakeoverReport.FolderLabel.Result {
    /// The folder has the label now, or he has decided about it since.
    var isGood: Bool { [.given, .alreadyThere, .takenBefore].contains(self) }

    var text: String {
        switch self {
        case .given: "given"
        case .alreadyThere: "was there"
        case .otherLabel(let label): "not given, because it is \(label.rawValue) in chidori"
        case .severalLabels: "not given, because LightCraft has the folder more than once, with several labels"
        case .takenBefore: "decided by an earlier run"
        case .unknownFolder: "not given, because chidori doesn't know the folder yet. A later run can"
        case .secondName: "not given, because the folder has two names on the NAS, and the programs use different ones"
        case .outsideRoot: "not given, because it isn't in chidori's root folder"
        }
    }
}

private extension TakeoverReport.LabelName {
    var text: String { "\(label.rawValue), “\(name)”: \(result.text)" }
}

private extension TakeoverReport.LabelName.Result {
    var isRefused: Bool {
        switch self {
        case .tooLong, .taken, .meansNoLabel: true
        case .given, .alreadyThere, .takenBefore, .noOwnName: false
        }
    }

    var text: String {
        switch self {
        case .given(let name): "given, as “\(name)”"
        case .alreadyThere(let name): "not given, because it is called “\(name)” in chidori"
        case .takenBefore: "taken by an earlier run"
        case .noOwnName: "not given, because it is no name of its own"
        case .tooLong: "REFUSED, because it is longer than \(ChidoriDomain.LabelName.maxLength) characters"
        case .taken(let label): "REFUSED, because the \(label.rawValue) label is called that"
        case .meansNoLabel: "REFUSED, because photos without a label are called that"
        }
    }
}

extension KeywordProblem {
    /// What the maintainer has to know to rename it.
    public var text: String {
        let name = visible(path.joined(separator: "|"))
        return switch reason {
        case .refused(.forbiddenCharacter(let character)): "\(name): a keyword can't have “\(character)” in chidori"
        case .refused: "\(name): has no character that can be seen"
        case .changed(let new) where new.utf8.elementsEqual((path.last ?? "").precomposedStringWithCanonicalMapping.utf8):
            "\(name): its accents are stored as characters of their own. Type the name again"
        case .changed(let new): "\(name): chidori would make “\(visible(new))” of it"
        case .sameAs(let other): "\(name): the same as \(visible(other.joined(separator: "|"))) in chidori"
        }
    }
}
