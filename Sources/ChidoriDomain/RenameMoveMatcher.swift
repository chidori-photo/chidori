/// A catalog media item whose file is missing from its indexed location.
public struct MissingMediaCandidate: Hashable, Sendable {
    public let itemID: Int64
    public let fileSize: Int64
    public let fingerprint: ContentFingerprint?

    public init(itemID: Int64, fileSize: Int64, fingerprint: ContentFingerprint?) throws {
        guard itemID > 0, fileSize >= 0 else {
            throw CatalogError.invalidMediaItem
        }
        if let fingerprint, fingerprint.fileSize != fileSize {
            throw CatalogError.invalidContentFingerprint
        }
        self.itemID = itemID
        self.fileSize = fileSize
        self.fingerprint = fingerprint
    }
}

/// A new file path found during a rescan that may be a renamed or moved item.
public struct NewPathCandidate: Hashable, Sendable {
    public let path: RelativePath
    public let fileSize: Int64
    public let fingerprint: ContentFingerprint?

    public init(path: RelativePath, fileSize: Int64, fingerprint: ContentFingerprint?) throws {
        guard fileSize >= 0 else {
            throw CatalogError.invalidContentFingerprint
        }
        if let fingerprint, fingerprint.fileSize != fileSize {
            throw CatalogError.invalidContentFingerprint
        }
        self.path = path
        self.fileSize = fileSize
        self.fingerprint = fingerprint
    }
}

/// One automatic rename/move identity adoption.
public struct RenameMoveMatch: Hashable, Sendable {
    public let itemID: Int64
    public let newPath: RelativePath

    public init(itemID: Int64, newPath: RelativePath) {
        self.itemID = itemID
        self.newPath = newPath
    }
}

/// Pure matcher for unambiguous one-to-one quick-fingerprint matches.
///
/// Duplicate content is never merged or guessed: a fingerprint only matches
/// when exactly one missing item and exactly one new path carry it. Matches
/// are returned ordered by item ID for deterministic catalog updates.
public enum RenameMoveMatcher {
    /// Matches missing items to new paths.
    /// - Throws: `CatalogError.invalidFingerprintMatch` when input contains a
    ///   duplicate item ID or duplicate canonical new path.
    public static func match(
        missingItems: [MissingMediaCandidate],
        newPaths: [NewPathCandidate]
    ) throws -> [RenameMoveMatch] {
        var seenItemIDs = Set<Int64>()
        for item in missingItems {
            guard seenItemIDs.insert(item.itemID).inserted else {
                throw CatalogError.invalidFingerprintMatch
            }
        }
        var seenPathKeys = Set<String>()
        for candidate in newPaths {
            guard seenPathKeys.insert(candidate.path.canonicalKey).inserted else {
                throw CatalogError.invalidFingerprintMatch
            }
        }

        var missingByFingerprint: [ContentFingerprint: [MissingMediaCandidate]] = [:]
        for item in missingItems {
            if let fingerprint = item.fingerprint {
                missingByFingerprint[fingerprint, default: []].append(item)
            }
        }
        var newByFingerprint: [ContentFingerprint: [NewPathCandidate]] = [:]
        for candidate in newPaths {
            if let fingerprint = candidate.fingerprint {
                newByFingerprint[fingerprint, default: []].append(candidate)
            }
        }

        var matches: [RenameMoveMatch] = []
        for (fingerprint, missingGroup) in missingByFingerprint {
            guard missingGroup.count == 1,
                  let missing = missingGroup.first,
                  let newGroup = newByFingerprint[fingerprint],
                  newGroup.count == 1,
                  let newPath = newGroup.first else {
                continue
            }
            matches.append(RenameMoveMatch(itemID: missing.itemID, newPath: newPath.path))
        }
        return matches.sorted { $0.itemID < $1.itemID }
    }
}
