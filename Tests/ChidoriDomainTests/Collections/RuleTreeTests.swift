// Covers features/collections/smart-collections.feature.
import Testing
import ChidoriDomain

private let red = CollectionRule.label(.red)

/// `depth` rules inside each other.
private func nested(_ depth: Int) -> CollectionRule {
    (1..<depth).reduce(red) { rule, _ in .not(rule) }
}

@Test func anEmptyGroupIsRefusedWhereverItIs() {
    for rule in [
        CollectionRule.all([]), .any([]), .not(.all([])), .all([red, .any([])]), .any([.not(.any([red, .all([])]))]),
    ] {
        #expect(throws: CatalogError.invalidRuleTree, "\(rule)") { try RuleTree(rule) }
    }
}

@Test func rulesCannotBeTooManyOrTooDeep() throws {
    #expect(try RuleTree(nested(RuleTree.maxDepth)).ruleCount == RuleTree.maxDepth)
    #expect(throws: CatalogError.invalidRuleTree) { try RuleTree(nested(RuleTree.maxDepth + 1)) }

    // The group is a rule too.
    let most = Array(repeating: red, count: RuleTree.maxRuleCount - 1)
    #expect(try RuleTree(.any(most)).ruleCount == RuleTree.maxRuleCount)
    #expect(throws: CatalogError.invalidRuleTree) { try RuleTree(.any(most + [red])) }
    #expect(throws: CatalogError.invalidRuleTree) { try RuleTree(.all([red, .any(most)])) }
}

@Test func rulesKnowWhatTheyName() throws {
    let tree = try RuleTree(.all([
        .not(.collection(7)), .keyword(3, includesNested: true), .folder(3, includesSubfolders: false),
        .any([.collection(2), .keyword(3, includesNested: false), .not(.not(.collection(7)))]),
        red, .noKeyword, .numberOfKeywords(.exactly(try #require(NumberOfKeywords(3)))), .kind(.photo), .pathContains(try #require(PathText("Winter"))),
    ]))
    #expect(tree.targets == [.collection(7), .keyword(3), .folder(3), .collection(2)])
    #expect(tree.usedCollectionIDs == [2, 7])
}

@Test func aCaptureDateRangeHoldsAtLeastOneMoment() {
    #expect(CaptureDateRange(from: nil, before: nil) == nil)
    #expect(CaptureDateRange(from: 5, before: 5) == nil)
    #expect(CaptureDateRange(from: 6, before: 5) == nil)
    #expect(CaptureDateRange(from: 5, before: 6) != nil)
    #expect(CaptureDateRange(from: 5, before: nil) != nil)
    #expect(CaptureDateRange(from: nil, before: -5) != nil)
}

@Test func aNumberOfKeywordsIsOneThatAPhotoCanHave() throws {
    #expect([-1, 10_000, .min, .max].allSatisfy { NumberOfKeywords($0) == nil })
    #expect(NumberOfKeywords(0)?.value == 0)
    #expect(NumberOfKeywords(9_999)?.value == 9_999)
}

@Test func theNumbersOfKeywordsAreInOrder() throws {
    let (two, five) = (try #require(NumberOfKeywords(2)), try #require(NumberOfKeywords(5)))
    for condition in [NumberOfKeywords.Condition.between(two, and: five), .between(five, and: two)] {
        #expect(condition == .between(two...five))
    }
    #expect(NumberOfKeywords.Condition.between(two, and: two) == .between(two...two))
}

@Test func aCollectionNameIsCleanedAndHasSomethingVisible() throws {
    #expect(Array(try CollectionName("  Cafe\u{301},\n 2024 > \u{200B}best ").text.utf8) == Array("Café, 2024 > best".utf8))
    for typed in ["", " \n", "\u{200B}", "\u{200D} "] {
        #expect(throws: CatalogError.invalidCollectionName) { try CollectionName(typed) }
    }
}

/// features/collections/collections-in-the-sidebar.feature
@Test func aFilterWithMoreKeywordsThanRulesFitIsRefused() throws {
    // The group around them and the folder are rules too.
    let most = Int64(RuleTree.maxRuleCount - 2)
    let population = Population(folderID: 1)
    #expect(try RuleTree(MediaFilter(keywordIDs: Set(1...most)), in: population).ruleCount == RuleTree.maxRuleCount)
    #expect(throws: CatalogError.invalidRuleTree) {
        try RuleTree(MediaFilter(keywordIDs: Set(1...(most + 1))), in: population)
    }
}

/// "Another order finds the same" in features/collections/move-rules.feature.
@Test func theOrderOfRulesDoesntMatterForWhatTheyFind() throws {
    let (red, blue) = (CollectionRule.label(.red), CollectionRule.label(.blue))
    let tree = try RuleTree(.all([red, .any([blue, .not(.all([red, .noKeyword]))])]))
    for same in [
        CollectionRule.all([.any([.not(.all([.noKeyword, red])), blue]), red]),
        .all([.any([blue, .not(.all([red, .noKeyword]))]), red]),
    ] {
        #expect(try tree.hasSameRules(as: RuleTree(same)))
    }
    for other in [
        CollectionRule.any([red, .any([blue, .not(.all([red, .noKeyword]))])]),
        .all([red, .any([blue, .all([red, .noKeyword])])]), .all([blue, .any([red, .not(.all([red, .noKeyword]))])]),
        .all([red, red, .any([blue, .not(.all([red, .noKeyword]))])]),
    ] {
        #expect(try !tree.hasSameRules(as: RuleTree(other)), "\(other)")
    }
}
