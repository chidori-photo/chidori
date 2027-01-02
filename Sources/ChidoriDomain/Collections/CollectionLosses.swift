/// A folder whose path is another in one of two states of the library, with everything inside it: before
/// and after it got a new name.
public struct FolderPathChange: Hashable, Sendable {
    public let folderID: Int64
    public let from: RelativePath
    public let to: RelativePath

    public init(folderID: Int64, from: RelativePath, to: RelativePath) {
        self.folderID = folderID
        self.from = from
        self.to = to
    }
}

extension [FolderPathChange] {
    /// The same changes and `later`, which came after them.
    public func adding(_ later: FolderPathChange) -> [FolderPathChange] {
        let index = firstIndex { $0.folderID == later.folderID }
        var from = later.from
        if let index {
            from = self[index].from
        } else if let above = nearest(above: later.from),
            let path = later.from.withNamesAbove(from: above.to, to: above.from) {
            // The names above it are still the ones from before.
            from = path
        }
        var changes = map { change in
            guard let to = change.to.withNamesAbove(from: later.from, to: later.to) else { return change }
            return FolderPathChange(folderID: change.folderID, from: change.from, to: to)
        }
        let added = FolderPathChange(folderID: later.folderID, from: from, to: later.to)
        if let index { changes[index] = added } else { changes.append(added) }
        return changes
    }

    /// What changed after `shown`, each from the path that it had then. What only has another path because of a
    /// folder above it that is in the result too is left out, and so is what has its old path again.
    ///
    /// - Parameter shown: These changes as they were before the last ones were added, or none.
    public func removing(_ shown: [FolderPathChange]) -> [FolderPathChange] {
        let shownIDs = Set(shown.map(\.folderID))
        let later = map { change in
            let isShown = shownIDs.contains(change.folderID)
            // Of a folder that he hasn't seen, he can have seen the names above it.
            let known = isShown ? change : filter { shownIDs.contains($0.folderID) }.nearest(above: change.to)
            guard let known, let seen = shown.first(where: { $0.folderID == known.folderID })?.to else { return change }
            let from = isShown ? seen : change.from.replacingFirstNames(seen.nameCount, with: seen) ?? change.from
            return FolderPathChange(folderID: change.folderID, from: from, to: change.to)
        }
        return later.filter { change in
            let above = later.filter { $0.folderID != change.folderID }.nearest(above: change.to)?.to
            let moved = above.flatMap { change.from.replacingFirstNames($0.nameCount, with: $0) } ?? change.from
            return moved != change.to
        }
    }

    /// The innermost of these folders that `path` is in, as all are called now. Never by the old names: a new
    /// folder can have taken one that became free, so an old path doesn't tell which folder is meant.
    private func nearest(above path: RelativePath) -> FolderPathChange? {
        filter { path.isInside($0.to) }.max { $0.to.nameCount < $1.to.nameCount }
    }
}

extension RelativePath {
    /// As `moved(from:to:)`, but a name that is spelled in another case or Unicode form is still the same one: the
    /// catalog respells a folder that got only such a name without a `FolderPathChange`. The indexer has to stay
    /// strict, because there another spelling means that it read something else than it thinks.
    fileprivate func withNamesAbove(from old: RelativePath, to new: RelativePath) -> RelativePath? {
        guard canonicalKey == old.canonicalKey || isInside(old) else { return nil }
        return replacingFirstNames(old.nameCount, with: new)
    }

    fileprivate var nameCount: Int { Self.components(of: displayPath).count }

    fileprivate func firstNames(_ count: Int) -> RelativePath? {
        try? RelativePath(Self.components(of: displayPath).prefix(count).joined(separator: "/"))
    }

    /// This path with the names of `folder` in place of its first `count` names.
    fileprivate func replacingFirstNames(_ count: Int, with folder: RelativePath) -> RelativePath? {
        let rest = Self.components(of: displayPath).dropFirst(count)
        return try? RelativePath(([folder.displayPath] + rest).joined(separator: "/"))
    }
}

/// The new folder names since a moment, for the smart collections that were there then. One that was made later
/// hasn't lost a photo to them.
public struct FolderRenames: Hashable, Sendable {
    /// The highest ID that a smart collection had had by that moment, also if that one is deleted: the user can
    /// bring it back. IDs are never used again, so one with a higher ID was made later.
    public let newestCollectionID: Int64
    public let changes: [FolderPathChange]

    public init(newestCollectionID: Int64, changes: [FolderPathChange]) {
        self.newestCollectionID = newestCollectionID
        self.changes = changes
    }
}

extension [FolderRenames] {
    /// With these renames too, which came after the others. If collections were made since the last element
    /// began, one more begins for them, with only what comes now.
    ///
    /// - Parameter newestCollectionID: As in `FolderRenames`, at the moment of the renames.
    public func adding(_ later: [FolderPathChange], newestCollectionID: Int64) -> [FolderRenames] {
        var all = self
        if newestCollectionID > all.last?.newestCollectionID ?? .min {
            all.append(FolderRenames(newestCollectionID: newestCollectionID, changes: []))
        }
        return all.map { since in
            FolderRenames(
                newestCollectionID: since.newestCollectionID, changes: later.reduce(since.changes) { $0.adding($1) })
        }
    }

    /// `[FolderPathChange].removing` for each element.
    public func removing(_ shown: [FolderRenames]) -> [FolderRenames] {
        enumerated().map { index, since in
            // One that began after `shown` has nothing that was seen.
            let seen = index < shown.count ? shown[index].changes : []
            return FolderRenames(newestCollectionID: since.newestCollectionID, changes: since.changes.removing(seen))
        }
    }

    /// The new names that a smart collection can have lost photos to. Nil if it was made after all of them.
    public func changes(for collectionID: Int64) -> [FolderPathChange]? {
        first { collectionID <= $0.newestCollectionID }?.changes
    }

    /// Each renamed folder once, with the names since the earliest moment that has it.
    public var folderChanges: [FolderPathChange] {
        var folderIDs: Set<Int64> = []
        return flatMap(\.changes).filter { folderIDs.insert($0.folderID).inserted }
    }
}

/// One new name among those that change the path of a renamed folder.
public struct FolderRenameStep: Equatable, Sendable {
    /// The folder that gets its new name in this step, with its own path before and after it.
    public let name: FolderPathChange
    /// The path of the renamed folder whose photos the step is about, before and after it. The same as the ones
    /// of `name` if that is the folder itself.
    public let from: RelativePath
    public let to: RelativePath

    public init(name: FolderPathChange, from: RelativePath, to: RelativePath) {
        self.name = name
        self.from = from
        self.to = to
    }
}

extension [FolderPathChange] {
    /// The way from the old path of `change` to its new one, one new name at a time, the outermost first. So
    /// what a folder's new name changes is never counted as the doing of one inside it. Each step starts
    /// where the one before it ended.
    ///
    /// - Parameter change: One of these.
    public func steps(to change: FolderPathChange) -> [FolderRenameStep] {
        // By the names of now, as in `nearest(above:)`.
        let above = filter { change.to.isInside($0.to) }.sorted { $0.to.nameCount < $1.to.nameCount }
        var steps: [FolderRenameStep] = []
        var path = change.from
        for renamed in above + [change] {
            let depth = renamed.from.nameCount
            // The names above it are the new ones already, and `renamed.to` has them.
            guard let old = path.firstNames(depth), let next = path.replacingFirstNames(depth, with: renamed.to) else {
                continue
            }
            // A name that only differs in case or Unicode form changes no rule.
            if old.canonicalKey != renamed.to.canonicalKey {
                steps.append(FolderRenameStep(
                    name: FolderPathChange(folderID: renamed.folderID, from: old, to: renamed.to),
                    from: path, to: next))
            }
            path = next
        }
        return steps
    }
}

/// The smart collections that find fewer photos after folders got new names.
public struct CollectionLosses: Equatable, Sendable {
    public struct Collection: Equatable, Sendable {
        public let reference: CollectionReference
        /// How many photos fewer it finds.
        public let count: Int

        public init(reference: CollectionReference, count: Int) {
            self.reference = reference
            self.count = count
        }
    }

    public let collections: [Collection]
    /// The folders whose new names are the reason.
    public let folderIDs: Set<Int64>

    public init(collections: [Collection] = [], folderIDs: Set<Int64> = []) {
        self.collections = collections
        self.folderIDs = folderIDs
    }

    public var isEmpty: Bool { collections.isEmpty }
}

/// The rule for which smart collections are named, from how many photos fewer each finds because of each new
/// folder name.
public struct CollectionLossCount: Sendable {
    private var collections: [CollectionReference] = []
    /// For each collection, how many fewer it finds because of each folder's new name. Less than 0 if it finds more.
    private var fewer: [CollectionReference: [Int64: Int]] = [:]

    public init() {}

    public mutating func add(_ collection: CollectionReference, in folderID: Int64, before: Int, after: Int) {
        if fewer[collection] == nil { collections.append(collection) }
        fewer[collection, default: [:]][folderID, default: 0] += before - after
    }

    /// A collection is named if it finds fewer photos, counting all renamed folders together. The
    /// collections are in the order in which they were first added.
    public var losses: CollectionLosses {
        var named: [CollectionLosses.Collection] = []
        var folderIDs: Set<Int64> = []
        for collection in collections {
            let folders = fewer[collection, default: [:]]
            let count = folders.values.reduce(0, +)
            guard count > 0 else { continue }
            named.append(CollectionLosses.Collection(reference: collection, count: count))
            folderIDs.formUnion(folders.filter { $0.value > 0 }.keys)
        }
        return CollectionLosses(collections: named, folderIDs: folderIDs)
    }
}
