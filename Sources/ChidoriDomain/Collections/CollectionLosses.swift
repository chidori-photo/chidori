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
        } else if let above = filter({ later.from.isInside($0.to) })
            .max(by: { $0.to.displayPath.utf8.count < $1.to.displayPath.utf8.count }),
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
        let later = map { change in
            let seen = shown.first { $0.folderID == change.folderID }?.to ?? shown.newPath(of: change.from)
            return FolderPathChange(folderID: change.folderID, from: seen, to: change.to)
        }
        return later.filter { change in
            later.filter { $0.folderID != change.folderID }.newPath(of: change.from) != change.to
        }
    }

    /// Where a folder that isn't in these changes is after them: inside the nearest one that is.
    private func newPath(of path: RelativePath) -> RelativePath {
        filter { path.isInside($0.from) }
            .max { $0.from.displayPath.utf8.count < $1.from.displayPath.utf8.count }
            .flatMap { path.withNamesAbove(from: $0.from, to: $0.to) } ?? path
    }
}

extension RelativePath {
    /// As `moved(from:to:)`, but a name that is spelled in another case or Unicode form is still the same one: the
    /// catalog respells a folder that got only such a name without a `FolderPathChange`. The indexer has to stay
    /// strict, because there another spelling means that it read something else than it thinks.
    fileprivate func withNamesAbove(from old: RelativePath, to new: RelativePath) -> RelativePath? {
        guard canonicalKey == old.canonicalKey || isInside(old) else { return nil }
        return replacingFirstNames(Self.components(of: old.displayPath).count, with: new)
    }

    /// This path with the names of `folder` in place of its first `count` names.
    fileprivate func replacingFirstNames(_ count: Int, with folder: RelativePath) -> RelativePath? {
        let rest = Self.components(of: displayPath).dropFirst(count)
        return try? RelativePath(([folder.displayPath] + rest).joined(separator: "/"))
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

/// The rule for which smart collections are named, from how many photos each finds in each renamed folder
/// with the old path and with the new one.
public struct CollectionLossCount: Sendable {
    private var collections: [CollectionReference] = []
    /// For each collection, how many fewer it finds in each folder. Less than 0 if it finds more.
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
