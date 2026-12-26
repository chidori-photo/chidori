/// What the folder tree shows about a folder and everything known inside it.
public enum FolderMark: Hashable, Sendable {
    /// Why the folder itself needs the user's attention.
    public enum Reason: Hashable, Sendable, CaseIterable {
        case missing
        /// The last attempt to read it failed.
        case unreadable
        /// It was completely indexed once, but is `stale` now.
        case mayHaveChanged
    }

    /// How much of a folder is indexed that waits for an index job.
    public enum Coverage: Hashable, Sendable, CaseIterable {
        case nothing
        case some
        /// All of it was indexed before, and is indexed again.
        case everything
    }

    /// Nothing known inside is indexed.
    case notIndexed
    /// Some of it is indexed.
    case partlyIndexed
    /// The folder, or one inside it, is being read right now.
    case indexing
    /// An index job still has to read everything that isn't indexed yet.
    case waiting(Coverage)
    /// Everything known inside is indexed.
    case indexed
    case needsALook(Reason)
}

/// The marks of a whole folder tree.
///
/// A mark covers the folder and everything known inside it. Missing folders
/// don't count (decision 0017), and a folder that needs a look counts as what it
/// was before: a problem in one folder never changes the marks above it.
public struct FolderTreeMarks: Sendable {
    /// Which kinds of folders there are. An `OptionSet` is a set stored as the
    /// bits of one number, so adding up a large tree is fast.
    private struct Contents: OptionSet {
        let rawValue: UInt8

        static let notIndexed = Contents(rawValue: 1 << 0)
        static let indexed = Contents(rawValue: 1 << 1)
        /// Waits for an index job and was never completely indexed.
        static let waiting = Contents(rawValue: 1 << 2)
        /// Doesn't change any mark; see `hasUnfinished`.
        static let unfinished = Contents(rawValue: 1 << 3)
        /// Waits for an index job, but was completely indexed before.
        static let waitingAgain = Contents(rawValue: 1 << 4)

        init(rawValue: UInt8) {
            self.rawValue = rawValue
        }

        /// What one folder counts as, without anything inside it.
        init(_ folder: Folder) {
            switch folder.indexState {
            case _ where folder.isMissing:
                self = []
            case .notIndexed:
                self = [.notIndexed, .unfinished]
            case .indexing:
                // All folders of a job have this state from the start, long before
                // the job reads them.
                self = [folder.lastCheckedAt == nil ? .waiting : .waitingAgain, .unfinished]
            case .indexed:
                self = .indexed
            case .stale:
                // It has photos to show, but if it was never finished, not all.
                self = folder.lastCheckedAt == nil
                    ? [.indexed, .notIndexed, .unfinished]
                    : [.indexed, .unfinished]
            }
        }
    }

    /// What is inside each folder that has subfolders, at any depth.
    private var inside: [Int64: Contents] = [:]
    /// Folders that are `notIndexed` in the catalog, but that the running or queued job
    /// will find; see `foldersToBeFound`.
    private var toBeFound: Set<Int64> = []

    /// - Parameter folders: The tree, with every folder after the one it is in.
    public init(parentFirst folders: some BidirectionalCollection<Folder>) {
        toBeFound = Self.foldersToBeFound(in: folders)
        // Backward, everything inside a folder comes before the folder itself,
        // so one pass is enough.
        for folder in folders.reversed() {
            guard let parentID = folder.parentID else {
                continue
            }
            inside[parentID, default: []].formUnion(contents(of: folder))
        }
    }

    private func contents(of folder: Folder) -> Contents {
        own(folder).union(inside[folder.id] ?? [])
    }

    private func own(_ folder: Folder) -> Contents {
        isToBeFound(folder) ? [.waiting, .unfinished] : Contents(folder)
    }

    /// Whether an index job will find the folder when it reads the one it is in.
    /// Expanding that one has found it first.
    public func isToBeFound(_ folder: Folder) -> Bool {
        Self.canBeFound(folder) && toBeFound.contains(folder.id)
    }

    /// A job leaves out folders that the user didn't choose, and what is missing or
    /// couldn't be read.
    private static func canBeFound(_ folder: Folder) -> Bool {
        folder.indexState == .notIndexed && folder.isChosen && !folder.isMissing && folder.failure == nil
    }

    /// The folders inside waiting ones, at any depth, that don't wait themselves yet.
    private static func foldersToBeFound(in folders: some BidirectionalCollection<Folder>) -> Set<Int64> {
        // Usually there are none, and then this one pass is all.
        let parentIDs = Set(folders.lazy.filter(canBeFound).compactMap(\.parentID))
        guard !parentIDs.isEmpty else {
            return []
        }
        var waiting: Set<Int64> = []
        var found: Set<Int64> = []
        // Every folder comes after the one it is in.
        for folder in folders {
            if folder.indexState == .indexing {
                if parentIDs.contains(folder.id) {
                    waiting.insert(folder.id)
                }
            } else if canBeFound(folder), let parentID = folder.parentID, waiting.contains(parentID) {
                waiting.insert(folder.id)
                found.insert(folder.id)
            }
        }
        return found
    }

    /// The mark of everything known inside the folder, without the folder itself. Nil if
    /// nothing is known to be inside.
    public func markOfSubfolders(of folder: Folder) -> FolderMark? {
        inside[folder.id].map(Self.mark(of:))
    }

    /// Whether anything in the folder is indexed.
    public func hasIndexed(in folder: Folder) -> Bool {
        contents(of: folder).contains(.indexed)
    }

    /// Whether Index Folder has anything left to do in the folder: something was
    /// never completely indexed, may have changed since, or is being indexed.
    public func hasUnfinished(in folder: Folder) -> Bool {
        contents(of: folder).contains(.unfinished)
    }

    /// Whether a filter or count over a population may lack items, because one of its
    /// folders isn't completely indexed. It means the same as `IndexCoverage.isPartial`,
    /// but for the open view instead of the whole library.
    ///
    /// - Parameter folder: The folder of the population. As in `mark(for:)`, it may have
    ///   been read later than the tree.
    public func isPartial(_ population: Population, openFolder folder: Folder) -> Bool {
        population.includesSubfolders
            ? hasUnfinished(in: folder)
            : Contents(folder).contains(.unfinished)
    }

    /// The mark of one folder. It may have been read later than the tree: then its
    /// own newer state is combined with what the tree knows to be inside it.
    ///
    /// - Parameter isBeingRead: Whether an index job is reading the folder or one inside
    ///   it right now. Only the indexer knows that; the catalog doesn't.
    public func mark(for folder: Folder, isBeingRead: Bool = false) -> FolderMark {
        if folder.isMissing {
            return .needsALook(.missing)
        }
        if folder.failure != nil {
            return .needsALook(.unreadable)
        }
        // Without a complete check, it was only never finished.
        if folder.indexState == .stale, folder.lastCheckedAt != nil {
            return .needsALook(.mayHaveChanged)
        }
        if isBeingRead {
            return .indexing
        }
        return Self.mark(of: contents(of: folder))
    }

    private static func mark(of contents: Contents) -> FolderMark {
        let hasIndexed = !contents.isDisjoint(with: [.indexed, .waitingAgain])
        // If the job leaves something out, the folder won't be done after it.
        if !contents.contains(.notIndexed), !contents.isDisjoint(with: [.waiting, .waitingAgain]) {
            guard contents.contains(.waiting) else {
                return .waiting(.everything)
            }
            return .waiting(hasIndexed ? .some : .nothing)
        }
        if contents.isDisjoint(with: [.notIndexed, .waiting]) {
            return .indexed
        }
        return hasIndexed ? .partlyIndexed : .notIndexed
    }
}
