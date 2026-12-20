import Testing
@testable import ChidoriDomain

@Test func ratingsAcceptZeroThroughFive() {
    for stars in 0...5 {
        let rating = Rating(stars)
        #expect(rating?.stars == stars)
    }
}

@Test func ratingsRejectOutOfRange() {
    #expect(Rating(-1) == nil)
    #expect(Rating(6) == nil)
}

@Test func zeroMeansUnrated() {
    #expect(Rating.unrated.stars == 0)
    #expect(Rating.unrated == Rating(0))
    #expect(Rating(0)?.isUnrated == true)
    for stars in 1...5 {
        #expect(Rating(stars)?.isUnrated == false)
    }
}

@Test func ratingsOrderByStars() {
    let low = Rating(1)
    let high = Rating(5)
    #expect(low != nil && high != nil)
    if let low, let high {
        #expect(low < high)
    }
}
