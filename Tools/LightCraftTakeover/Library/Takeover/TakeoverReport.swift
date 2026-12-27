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

    // What was found
    public var results: [String: PhotoCount] = [:]
    public var movedWereTaken = false
    public var moved: [Moved] = []

    // What was given
    public var keywords: [Keyword] = []
    public var labels = Given()
    public var rejections = Given()
    public var labelNames: [LabelName] = []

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
    public var text: String { "" }
}
