import ChidoriDomain

/// Use cases for the keywords of photos and videos (decision 0021).
///
/// Every change names the photos as the window showed them. The details of selected
/// photos that the window hasn't loaded have to be read when they are selected, and
/// kept until the change. Read right before it, they would always fit, and the
/// comparison would prove nothing.
public struct PhotoKeywords: Sendable {
    private let catalog: any KeywordCatalog
    private let writer: any CatalogWriter

    public init(catalog: any KeywordCatalog, writer: any CatalogWriter) {
        self.catalog = catalog
        self.writer = writer
    }

    /// All keywords, for the tree and for autocomplete.
    public func all() throws -> KeywordTree {
        try catalog.keywordTree()
    }

    /// How many of the selected photos have each keyword, by keyword ID.
    public func counts(ofSelection itemIDs: Set<Int64>) throws -> [Int64: Int] {
        try catalog.keywordCounts(ofItems: itemIDs)
    }

    /// Gives the photos what the user typed, such as `Italy > Rome, Family`: all of it
    /// to all of them, or nothing at all.
    ///
    /// Throws a `KeywordTextError` if the text isn't valid, or if a name exists in
    /// several places. The user then picks one, for `add(_:to:)`.
    ///
    /// Afterwards, pass the IDs of `KeywordChange.photos` to
    /// `CatalogIndexer.readFingerprints(ofItems:)`, so that a photo keeps its keywords
    /// if it is moved soon.
    public func add(typed: String, to shown: [MediaItem]) throws -> KeywordChange {
        let paths = try KeywordPath.list(in: typed)
        let tree = try catalog.keywordTree()
        return try add(paths.map { path in
            switch tree.match(path) {
            case .one(let choice): return choice
            case .several(let keywords): throw KeywordTextError.severalMatches(keywords)
            }
        }, to: shown)
    }

    /// Gives the photos keywords that the user picked from a list.
    public func add(_ choices: [KeywordChoice], to shown: [MediaItem]) throws -> KeywordChange {
        try writer.addKeywords(choices, to: shown)
    }

    public func remove(_ keywordID: Int64, from shown: [MediaItem]) throws -> KeywordChange {
        try writer.removeKeyword(keywordID, from: shown)
    }
}
