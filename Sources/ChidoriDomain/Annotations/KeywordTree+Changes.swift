/// The rules of D10 for one change: whether a keyword can go into another one, or get another
/// name.
///
/// They are asked about all keywords as the catalog has them, and not about a finished
/// `KeywordTree`. That one can't be built if something else damaged a single keyword, which
/// would then keep all others from being renamed or moved, and undo from putting them back.
extension KeywordTree {
    /// Where a keyword is and what its name is compared as. These rules need nothing else.
    public struct Place: Hashable, Sendable {
        public let id: Int64
        /// The keyword it is nested in, or nil at the top.
        public let parentID: Int64?
        /// `KeywordName.canonicalText`, as the catalog stored it. A keyword whose name can't be
        /// read still takes this one.
        public let comparedName: String

        public init(id: Int64, parentID: Int64?, comparedName: String) {
            self.id = id
            self.parentID = parentID
            self.comparedName = comparedName
        }

        public init(_ keyword: Keyword) {
            self.init(id: keyword.id, parentID: keyword.parentID, comparedName: keyword.name.canonicalText)
        }
    }

    /// Checks that a keyword can go into another one, or to the top for nil.
    ///
    /// - Parameter places: Those of all keywords.
    /// - Throws: `invalidKeywordTree` if the new place is the keyword itself or inside it, and
    ///   otherwise `keywordNameTaken` if another one there has its name.
    public static func checkMove(
        of keyword: Keyword, into parentID: Int64?, among places: [Place]
    ) throws(CatalogError) {
        var parents: [Int64: Int64] = [:]
        for place in places { parents[place.id] = place.parentID }
        // Goes up from the new place.
        var next = parentID
        while let id = next {
            guard id != keyword.id else { throw .invalidKeywordTree }
            // Taken out, so that this also ends if the catalog has a loop.
            next = parents.removeValue(forKey: id)
        }
        try checkFree(keyword.name, inside: parentID, for: keyword, among: places)
    }

    /// Checks that a keyword can have another name where it is. Another spelling of its own is
    /// fine.
    ///
    /// - Parameter places: Those of all keywords.
    /// - Throws: `keywordNameTaken` if another one in the same place has the name.
    public static func checkRename(
        of keyword: Keyword, to name: KeywordName, among places: [Place]
    ) throws(CatalogError) {
        try checkFree(name, inside: keyword.parentID, for: keyword, among: places)
    }

    private static func checkFree(
        _ name: KeywordName, inside parentID: Int64?, for keyword: Keyword, among places: [Place]
    ) throws(CatalogError) {
        let comparedName = name.canonicalText
        let other = places.first {
            // Byte by byte, as SQLite does it. `==` would also find a damaged name that isn't in NFC.
            $0.parentID == parentID && $0.id != keyword.id
                && $0.comparedName.utf8.elementsEqual(comparedName.utf8)
        }
        if let other { throw .keywordNameTaken(by: other.id) }
    }
}
