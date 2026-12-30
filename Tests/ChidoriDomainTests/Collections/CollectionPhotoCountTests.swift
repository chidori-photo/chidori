// Covers "Only what a change can matter to is counted again" in
// features/collections/collection-counts.feature.
import Testing
import ChidoriDomain

private func basis(_ rule: CollectionRule, keywords: Set<Int64> = []) throws -> CollectionCountBasis {
    CollectionCountBasis(rules: [1: try RuleTree(rule)], keywordIDs: keywords)
}

private func label(_ before: Label?, _ after: Label?) -> ChangedAnnotations {
    ChangedAnnotations(.colorLabels(ColorLabelChange(photos: [
        .init(itemID: 1, fileSize: 1, modifiedAt: 1, before: before, after: after),
    ], matchCount: 0)))
}

private func rating(_ before: Rating, _ after: Rating) -> ChangedAnnotations {
    ChangedAnnotations(.ratings(RatingChange(photos: [
        .init(itemID: 1, fileSize: 1, modifiedAt: 1, before: before, after: after),
    ], matchCount: 0)))
}

private func keywords(_ ids: [Int64], moves: [KeywordChange.Move] = []) -> ChangedAnnotations {
    ChangedAnnotations(.keywords(KeywordChange(
        .added, photos: ids.isEmpty ? [] : [.init(itemID: 1, fileSize: 1, modifiedAt: 1, keywordIDs: ids)],
        moves: moves, matchCount: 0)))
}

@Test func aLabelMattersToRulesAboutThatLabel() throws {
    let red = label(nil, .red)
    #expect(try basis(.label(.red)).mayChange(after: red))
    #expect(try basis(.label(nil)).mayChange(after: red), "it had none before")
    #expect(try !basis(.label(.blue)).mayChange(after: red))
    #expect(try basis(.all([.kind(.photo), .not(.any([.label(.blue), .label(.red)]))])).mayChange(after: red))
    for other in [CollectionRule.rejected, .stars(atLeast: .one), .noKeyword, .kind(.photo),
                  .folder(1, includesSubfolders: true), .keyword(1, includesNested: true)] {
        #expect(try !basis(other, keywords: [1]).mayChange(after: red), "\(other)")
    }
}

@Test func aRatingMattersIfItCrossesWhatARuleAsksFor() throws {
    let better = rating(.stars(.two), .stars(.four))
    let expected: [(Rating.Stars, Bool)] = [(.one, false), (.two, false), (.three, true), (.four, true), (.five, false)]
    for (stars, matters) in expected {
        #expect(try basis(.stars(atLeast: stars)).mayChange(after: better) == matters, "\(stars)")
    }
    #expect(try !basis(.rejected).mayChange(after: better))
    // Neither has any stars.
    let rejected = rating(.unrated, .rejected)
    #expect(try basis(.rejected).mayChange(after: rejected))
    #expect(try !basis(.stars(atLeast: .one)).mayChange(after: rejected))
    #expect(try basis(.stars(atLeast: .one)).mayChange(after: rating(.rejected, .stars(.one))))
    #expect(try !basis(.label(nil)).mayChange(after: rejected))
}

@Test func aKeywordMattersToRulesThatNameItOrOneAroundIt() throws {
    let rome = keywords([2])
    // Rome is inside Italy.
    #expect(try basis(.keyword(1, includesNested: true), keywords: [1, 2]).mayChange(after: rome))
    #expect(try !basis(.keyword(3, includesNested: true), keywords: [3]).mayChange(after: rome))
    let three = try #require(NumberOfKeywords(3))
    #expect(try basis(.noKeyword).mayChange(after: rome))
    #expect(try basis(.numberOfKeywords(.atLeast(three))).mayChange(after: rome))
    #expect(try !basis(.label(nil)).mayChange(after: rome))
}

/// Others can be inside a keyword then than when the photos were counted.
@Test func anotherKeywordTreeMattersToAllRulesAboutAKeyword() throws {
    let moved = keywords([], moves: [.init(keywordID: 2, before: 1, after: nil)])
    let new = ChangedAnnotations(.keywords(KeywordChange(
        .added, newKeywords: [try Keyword(id: 9, parentID: 1, name: KeywordName("Pisa"))], matchCount: 0)))
    let deleted = ChangedAnnotations(.keywords(KeywordChange(
        .removed, deletedKeywords: [try Keyword(id: 9, parentID: 1, name: KeywordName("Pisa"))], matchCount: 0)))
    for change in [moved, new, deleted] {
        #expect(try basis(.not(.keyword(3, includesNested: true)), keywords: [3]).mayChange(after: change))
        #expect(try !basis(.noKeyword).mayChange(after: change), "no photo got or lost one")
        #expect(try !basis(.label(.red)).mayChange(after: change))
    }
}

@Test func whatAUsedCollectionAsksForMattersToo() throws {
    let basis = CollectionCountBasis(
        rules: [1: try RuleTree(.not(.collection(2))), 2: try RuleTree(.label(.red))], keywordIDs: [])
    #expect(basis.mayChange(after: label(.red, nil)))
    #expect(!basis.mayChange(after: label(.blue, nil)))
}

@Test func severalChangesAddUp() throws {
    var changes = label(nil, .red)
    changes.add(.ratings(RatingChange(photos: [
        .init(itemID: 1, fileSize: 1, modifiedAt: 1, before: .unrated, after: .rejected),
    ], matchCount: 0)))
    #expect(try basis(.label(.red)).mayChange(after: changes) && basis(.rejected).mayChange(after: changes))
    let name = KeywordRename(keywordID: 1, before: try KeywordName("Rom"), after: try KeywordName("Rome"))
    #expect(ChangedAnnotations(.rename(name)).isEmpty && !changes.isEmpty)
}
