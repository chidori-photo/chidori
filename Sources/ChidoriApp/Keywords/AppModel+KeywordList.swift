import ChidoriDomain

/// What the user does in the Keyword List.
extension AppModel {
    func toggleKeyword(_ keywordID: Int64) {}

    func filterByKeyword(_ keywordID: Int64) {}

    func moveInKeywordList(forward: Bool) -> Bool { false }

    func stepInKeywordList(into: Bool) -> Bool { false }

    func goToKeywordList() {}
}
