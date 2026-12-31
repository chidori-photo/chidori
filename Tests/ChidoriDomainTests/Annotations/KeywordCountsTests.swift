// Covers "The number of a keyword" in features/labeling/keyword-counts.feature.
import Testing
import ChidoriDomain

@Test func noneCanGetKeywordsOnlyWhenThereAreItemsAndNoneCanGetAny() {
    #expect(!KeywordCounts().noneCanGetKeywords)
    #expect(KeywordCounts(photoCount: 0, otherCount: 1).noneCanGetKeywords)
    #expect(!KeywordCounts(photoCount: 1, otherCount: 0).noneCanGetKeywords)
    #expect(!KeywordCounts(photoCount: 1, otherCount: 1).noneCanGetKeywords)
}
