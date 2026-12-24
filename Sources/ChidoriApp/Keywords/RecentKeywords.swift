import ChidoriDomain

/// The keywords used last aren't remembered yet.
extension AppModel {
    var recentKeywords: [KeywordOption] { [] }
    var recentKeywordIDs: [Int64] { [] }

    func addRecentKeyword(_ option: KeywordOption) {}

    func readKeywordTree() async {
        keywordTree = try? environment?.photoKeywords.all()
    }
}
