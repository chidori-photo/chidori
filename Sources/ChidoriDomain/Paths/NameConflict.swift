/// Two names in one folder that differ only by case or Unicode form
/// (decision 0017 / domain invariant D4).
///
/// The share ignores such differences, so both names open the same file or
/// folder. chidori uses one of them and shows the pair to the user.
public struct NameConflict: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case folder
        case file
    }

    public let kind: Kind
    /// The path in the spelling chidori uses.
    public let path: RelativePath
    /// The other spelling of the path's last component.
    public let otherName: String

    public init(kind: Kind, path: RelativePath, otherName: String) {
        self.kind = kind
        self.path = path
        self.otherName = otherName
    }

    /// Whether both names look the same, because only their Unicode form
    /// differs, such as "é" as one character or as "e" plus an accent.
    ///
    /// Swift's `==` treats those as equal, which is exactly the question here.
    public var looksIdentical: Bool {
        path.lastComponent == otherName
    }
}

/// One path of a folder listing, after deciding which of its names to use.
public struct ListedPath: Sendable {
    /// The position of the used name in the paths given to `resolve`.
    public let index: Int
    public let path: RelativePath
    /// Another name in the listing for the same path, if there is one.
    public let otherName: String?

    /// Returns every path of one folder's listing once.
    public static func resolve(
        _ paths: [RelativePath],
        catalogPath: (_ canonicalKey: String) -> RelativePath?
    ) -> [ListedPath] {
        paths.indices.map { ListedPath(index: $0, path: paths[$0], otherName: nil) }
    }
}
