import ChidoriDomain

/// Where a keyword can be put: into another one, or at the top level.
struct KeywordTarget: Equatable {
    /// Nil for the top level.
    let parentID: Int64?
    let path: String
}

/// What the sheet of Move Keyword… is about: the keyword, and the places to choose from.
struct KeywordMoving {
    let keywordID: Int64
    let targets: [KeywordTarget] = []
    let hiddenCount = 0
    var highlighted: KeywordTarget?
    let problem: String? = nil
    let spoken: String? = nil
}

/// Not built yet.
extension AppModel {
    func startMovingKeyword(_ keywordID: Int64) {}
    func typeKeywordTarget(_ text: String) {}
    func moveInKeywordTargets(forward: Bool) {}
    func takeKeywordTarget() {}
    func moveKeyword(_ keywordID: Int64, into parentID: Int64?) {}
}
