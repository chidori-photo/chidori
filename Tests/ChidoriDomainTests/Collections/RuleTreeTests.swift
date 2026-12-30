// Covers features/collections/smart-collections.feature, and what rules
// count as the same while editing in features/collections/count-while-editing.feature.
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

/// "Rules that differ only in letter case are the same rules" in
/// features/collections/count-while-editing.feature.
@Test func rulesWithPathTextsThatDifferOnlyInLetterCaseAreTheSame() throws {
    let winter = try RuleTree(.all([.pathContains(try #require(PathText("/Winter/"))), .label(.red)]))
    let smaller = try RuleTree(.all([.label(.red), .pathContains(try #require(PathText("/winter/")))]))
    #expect(winter.hasSameRules(as: smaller))
    #expect(smaller.hasSameRules(as: winter))

    let plain = try RuleTree(.pathContains(try #require(PathText("Winter"))))
    let plainLower = try RuleTree(.pathContains(try #require(PathText("winter"))))
    #expect(plain.hasSameRules(as: plainLower))
}

/// Accents keep their meaning, but their Unicode form doesn't matter.
@Test func rulesWithPathTextsInAnotherUnicodeFormAreTheSame() throws {
    let composed = try RuleTree(.pathContains(try #require(PathText("/Caf\u{00E9}/"))))
    let decomposed = try RuleTree(.pathContains(try #require(PathText("/Cafe\u{0301}/"))))
    #expect(composed.hasSameRules(as: decomposed))
    #expect(decomposed.hasSameRules(as: composed))

    let unaccented = try RuleTree(.pathContains(try #require(PathText("/Cafe/"))))
    #expect(!composed.hasSameRules(as: unaccented))
}

/// Two rules are the same only if their kind and every value are the same.
@Test func everyPartOfARuleIsPartOfWhatMakesItTheSame() throws {
    let one = try #require(NumberOfKeywords(1))
    let two = try #require(NumberOfKeywords(2))
    let rules: [CollectionRule] = [
        .label(nil), .label(.red), .label(.blue),
        .rejected, .noKeyword,
        .stars(atLeast: .one), .stars(atLeast: .two), .stars(atLeast: .five),
        .keyword(1, includesNested: true), .keyword(1, includesNested: false),
        .keyword(2, includesNested: true), .keyword(2, includesNested: false),
        .numberOfKeywords(.exactly(one)), .numberOfKeywords(.lessThan(one)),
        .numberOfKeywords(.atMost(one)), .numberOfKeywords(.atLeast(one)),
        .numberOfKeywords(.moreThan(one)), .numberOfKeywords(.between(one, and: two)),
        .numberOfKeywords(.exactly(two)),
        .captured(try #require(CaptureDateRange(from: 1, before: 2))),
        .captured(try #require(CaptureDateRange(from: 1, before: 3))),
        .captured(try #require(CaptureDateRange(from: 2, before: 3))),
        .captured(try #require(CaptureDateRange(from: 1, before: nil))),
        .captured(try #require(CaptureDateRange(from: nil, before: 2))),
        .kind(.photo), .kind(.video), .kind(.unsupported),
        .folder(1, includesSubfolders: true), .folder(1, includesSubfolders: false),
        .folder(2, includesSubfolders: true),
        .pathContains(try #require(PathText("/Winter/"))), .pathContains(try #require(PathText("/Summer/"))),
        .collection(1), .collection(2),
        .all([.label(.red)]), .any([.label(.red)]), .not(.label(.red)),
        .all([.label(.red), .label(.blue)]), .all([.label(.red), .label(.red)]),
    ]
    let trees = try rules.map(RuleTree.init)
    for first in trees.indices {
        for second in trees.indices where second > first {
            let same = trees[first].hasSameRules(as: trees[second])
            #expect(!same, "\(rules[first]) and \(rules[second])")
        }
    }
}

/// The order of the rules in front of it is not part of what they are. Trying every
/// order shows that the answer doesn't come from the order of their hash values.
@Test func theSameRulesAreTheSameInEveryOrderOfInput() throws {
    let rules: [CollectionRule] = [
        .label(.red), .label(.green), .keyword(3, includesNested: true), .noKeyword, .kind(.video),
        .pathContains(try #require(PathText("/Winter/"))),
    ]
    let tree = try RuleTree(.any(rules))
    let permutations = [
        rules, rules.reversed(),
        [rules[3], rules[5], rules[1], rules[4], rules[0], rules[2]],
        [rules[2], rules[0], rules[5], rules[4], rules[1], rules[3]],
    ]
    for permutation in permutations {
        let other = try RuleTree(.any(permutation))
        #expect(tree.hasSameRules(as: other))
    }
    let nested = try RuleTree(.all([
        .any([.label(.red), .not(.keyword(3, includesNested: false))]),
        .all([.noKeyword, .kind(.photo)]),
    ]))
    let nestedReordered = try RuleTree(.all([
        .all([.kind(.photo), .noKeyword]),
        .any([.not(.keyword(3, includesNested: false)), .label(.red)]),
    ]))
    #expect(nested.hasSameRules(as: nestedReordered))
    let otherGroup = try RuleTree(.any([
        .any([.not(.keyword(3, includesNested: false)), .label(.red)]),
        .all([.noKeyword, .kind(.photo)]),
    ]))
    #expect(!nested.hasSameRules(as: otherGroup))
}
