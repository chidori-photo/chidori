// Covers features/labeling/keywords.feature.
import Testing
import ChidoriDomain

private func keyword(_ id: Int64, _ name: String, in parent: Int64? = nil) throws -> Keyword {
    Keyword(id: id, parentID: parent, name: try KeywordName(name))
}

/// Italy > Rome > Forum, Italy > Food, France > Food, Café, Decaf
private func makeTree() throws -> KeywordTree {
    // A keyword that was moved later can have a lower ID than its parent.
    try KeywordTree([
        keyword(1, "Rome", in: 2), keyword(2, "Italy"), keyword(3, "Forum", in: 1),
        keyword(4, "Food", in: 2), keyword(5, "France"), keyword(6, "Food", in: 5),
        keyword(7, "Café"), keyword(8, "Decaf"),
    ])
}

private func path(_ typed: String) throws -> KeywordPath {
    try #require(try KeywordPath.list(in: typed).first)
}

@Test func theTreeKnowsWhereAKeywordBelongs() throws {
    let tree = try makeTree()
    #expect(tree.path(of: 3).map(\.name.text) == ["Italy", "Rome", "Forum"])
    #expect(tree.path(of: 99).isEmpty)
    #expect(tree.keyword(id: 6)?.parentID == 5)
    #expect(tree.keywords.count == 8)
}

@Test(arguments: [
    ("rome", 1), ("FORUM", 3), ("Italy > Rome", 1), ("italy > rome > forum", 3), ("Rome > Forum", 3),
    ("France > Food", 6),
] as [(String, Int64)])
func aNameThatExistsInOnePlaceMeansThatKeyword(typed: String, id: Int64) throws {
    #expect(try makeTree().match(path(typed)) == .one(.existing(id)))
}

@Test func aNameInSeveralPlacesHasToBePicked() throws {
    guard case .several(let found) = try makeTree().match(path("food > Pizza")) else {
        Issue.record("nothing to pick from")
        return
    }
    #expect(Set(found.map(\.id)) == [4, 6])
}

@Test func onlyTheMissingPartOfAPathIsNew() throws {
    let tree = try makeTree()
    #expect(try tree.match(path("Spain > Madrid")) == .one(.new(path("Spain > Madrid"), inside: nil)))
    #expect(try tree.match(path("Rome > Market > Fish")) == .one(.new(path("Market > Fish"), inside: 1)))
    // Forum exists, but not directly inside Italy.
    #expect(try tree.match(path("Italy > Forum")) == .one(.new(path("Forum"), inside: 2)))
    // An accent makes another name.
    #expect(try tree.match(path("Cafe")) == .one(.new(path("Cafe"), inside: nil)))
}

@Test(arguments: [
    ("cafe", ["Café"]), ("CAF", ["Café", "Decaf"]), ("fo", ["Food", "Food", "Forum"]), (" ", []), ("x", []),
])
func suggestionsIgnoreCaseAndAccents(typed: String, expected: [String]) throws {
    #expect(try makeTree().suggestions(for: typed).map(\.name.text) == expected)
}

@Test func invisibleCharactersDontHideAKeyword() throws {
    let tree = try KeywordTree([keyword(1, "Rome"), keyword(2, "❤\u{FE0F}"), keyword(3, "می\u{200C}خواهم")])
    #expect(try tree.match(path("Ro\u{200B}me")) == .one(.existing(1)))
    #expect(try tree.match(path("❤")) == .one(.existing(2)))
    #expect(tree.suggestions(for: "o\u{200B}m\0").map(\.id) == [1])
    #expect(tree.suggestions(for: "❤").map(\.id) == [2])
    #expect(tree.suggestions(for: "میخ").map(\.id) == [3])
    #expect(tree.suggestions(for: "\u{200D}").isEmpty)
    #expect(throws: CatalogError.invalidKeywordTree) {
        try KeywordTree([keyword(1, "❤"), keyword(2, "❤\u{FE0F}")])
    }
}

@Test func namesAreUniqueOnlyUnderTheSameParent() throws {
    #expect(throws: CatalogError.invalidKeywordTree) {
        try KeywordTree([keyword(1, "Rome"), keyword(2, "ROME")])
    }
    #expect(throws: CatalogError.invalidKeywordTree) {
        try KeywordTree([keyword(1, "Italy"), keyword(2, "Rome", in: 1), keyword(3, "rome", in: 1)])
    }
    #expect(try KeywordTree([keyword(1, "Rome"), keyword(2, "Rome", in: 1)]).keywords.count == 2)
}

@Test func aTreeHasNoCyclesAndNoUnknownParents() throws {
    for keywords in try [
        [keyword(1, "A", in: 1)],
        [keyword(1, "A", in: 2), keyword(2, "B", in: 1), keyword(3, "C")],
        [keyword(1, "A", in: 9)],
        [keyword(1, "A"), keyword(1, "B")],
        [keyword(1, "A"), keyword(1, "B", in: 1)],
    ] {
        #expect(throws: CatalogError.invalidKeywordTree) { try KeywordTree(keywords) }
    }
}
