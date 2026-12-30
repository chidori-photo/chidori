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

    /// Returns every path of one folder's listing once, sorted by name.
    ///
    /// Of several names for one path, the catalog's spelling is used if it is
    /// still listed, or else the first in byte order. The result doesn't depend
    /// on the order of the listing, so a name doesn't change between checks.
    /// Swift's `<` for strings can't decide this, because it calls two Unicode
    /// forms of a name equal.
    /// - Parameters:
    ///   - paths: One path for every name in the listing.
    ///   - catalogPath: Finds the path as the catalog spells it, if it is known.
    public static func resolve(
        _ paths: [RelativePath],
        catalogPath: (_ canonicalKey: String) -> RelativePath?
    ) -> [ListedPath] {
        let sorted = paths.indices.sorted {
            paths[$0].displayPath.utf8.lexicographicallyPrecedes(paths[$1].displayPath.utf8)
        }
        var result: [ListedPath] = []
        result.reserveCapacity(paths.count)
        var positions: [String: Int] = [:]
        positions.reserveCapacity(paths.count)
        for index in sorted {
            let path = paths[index]
            guard let position = positions[path.canonicalKey] else {
                positions[path.canonicalKey] = result.count
                result.append(ListedPath(index: index, path: path, otherName: nil))
                continue
            }
            let used = result[position]
            // Listed twice in the same spelling, it is one name and not two.
            guard !used.path.hasSameDisplaySpelling(as: path) else { continue }
            if let known = catalogPath(path.canonicalKey), known.hasSameDisplaySpelling(as: path) {
                // The name used so far comes first in byte order, so it is the
                // one to show next to the catalog's.
                result[position] = ListedPath(
                    index: index, path: path, otherName: used.path.lastComponent
                )
            } else if used.otherName == nil {
                result[position] = ListedPath(
                    index: used.index, path: used.path, otherName: path.lastComponent
                )
            }
        }
        return result
    }
}
