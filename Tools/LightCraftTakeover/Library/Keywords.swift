/// The levels of a keyword such as `Italy|Rome`.
func keywordLevels(_ keyword: String) -> [String] { [] }

/// Puts the keywords of the list and of the photos together as LightCraft shows them.
struct KeywordTreeBuilder {
    mutating func add(listed levels: [String], synonymCount: Int, hasExportOptions: Bool) {}
    mutating func add(_ photo: LightCraftPhoto) {}

    var keywords: [LightCraftKeyword] { [] }
}
