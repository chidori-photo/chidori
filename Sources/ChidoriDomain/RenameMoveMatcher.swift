// Stub entry point for rename/move matching; implementation follows failing tests.

/// A catalog media item whose file is missing from its indexed location.
public struct MissingMediaCandidate: Hashable, Sendable {
    public let itemID: Int64
    public let fileSize: Int64
    public let fingerprint: ContentFingerprint?

    public init(itemID: Int64, fileSize: Int64, fingerprint: ContentFingerprint?) throws {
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
public enum RenameMoveMatcher {
    public static func match(
        missingItems: [MissingMediaCandidate],
        newPaths: [NewPathCandidate]
    ) throws -> [RenameMoveMatch] {
        []
    }
}
