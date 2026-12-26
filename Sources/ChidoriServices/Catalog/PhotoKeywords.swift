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

    /// How many of the selected photos have each keyword, and how many can get any.
    public func counts(ofSelection itemIDs: Set<Int64>) throws -> KeywordCounts {
        try catalog.keywordCounts(ofItems: itemIDs)
    }

    /// Gives the photos keywords: all of them to all photos, or nothing at all. Unsupported
    /// files among them are left out, and refused if there is nothing else. Before that,
    /// it moves keywords that exist to where the user wants them. They keep their photos.
    ///
    /// The window calls `UndoableChanges.addKeywords` instead, which also has the photos read,
    /// so that they keep their keywords if they are moved soon.
    public func add(
        _ choices: [KeywordChoice], moving moves: [KeywordMove] = [], to shown: [MediaItem]
    ) throws -> KeywordChange {
        try writer.addKeywords(choices, moving: moves, to: shown)
    }

    public func remove(_ keywordID: Int64, from shown: [MediaItem]) throws -> KeywordChange {
        try writer.removeKeyword(keywordID, from: shown)
    }

    /// Gives a keyword another name, which keeps its photos and what is nested in it.
    ///
    /// Throws a `KeywordTextError` if the name isn't valid, and
    /// `CatalogError.keywordNameTaken` if another keyword in the same place has it.
    public func rename(_ keywordID: Int64, to typed: String) throws -> KeywordRename {
        try writer.renameKeyword(keywordID, to: KeywordName(typed))
    }

    /// Puts a keyword with everything nested in it into another one, or at the top for nil. The
    /// same photos have it afterwards.
    ///
    /// Throws `CatalogError.keywordNameTaken` if another keyword there has its name, and
    /// `invalidKeywordTree` if that place is the keyword itself or inside it.
    public func move(_ keywordID: Int64, into parentID: Int64?) throws -> KeywordChange {
        try writer.moveKeyword(keywordID, into: parentID)
    }

    /// What `delete` would delete, and what a move takes along, for asking the user first.
    public func deletionSize(of keywordID: Int64) throws -> KeywordDeletionSize {
        try catalog.keywordDeletionSize(of: keywordID)
    }

    /// Deletes a keyword with all that are nested in it, and takes them away from all photos.
    public func delete(_ keywordID: Int64) throws -> KeywordChange {
        try writer.deleteKeyword(keywordID)
    }
}
