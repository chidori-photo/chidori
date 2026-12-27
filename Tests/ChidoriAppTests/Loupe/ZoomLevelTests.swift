// Scenarios: features/browsing/loupe-view.feature, "I look as closely as I want"
import CoreGraphics
import Testing
import ChidoriServices
@testable import ChidoriApp

private let area = CGSize(width: 1_000, height: 700)

private func levels(
    _ width: Int, _ height: Int, scale: CGFloat = 2, enlarges: Bool = true, in area: CGSize = area
) throws -> ZoomLevels {
    ZoomLevels(
        full: try #require(PixelSize(width: width, height: height)), area: area, scale: scale, enlarges: enlarges)
}

@Test func aPhotoHasTheLevelsThatShowMoreThanTheWholePhoto() throws {
    let everything: [ZoomLevel] = [.fit, .half, .full, .double, .quadruple]
    // 45 megapixels.
    #expect(try levels(8_256, 5_504).all == everything)
    #expect(try levels(8_256, 5_504, scale: 1).all == everything)
    #expect(try levels(5_504, 8_256).all == everything)
    // The whole photo is at 67% on a Retina display, and at 33% on another one.
    #expect(try levels(3_000, 2_000).all == [.fit, .full, .double, .quadruple])
    #expect(try levels(3_000, 2_000, scale: 1).all == everything)
    // In a smaller window.
    #expect(try levels(3_000, 2_000, in: CGSize(width: 600, height: 600)).all == everything)
}

/// 100% is there although it is smaller, and comes before the whole photo.
@Test func aSmallPhotoHas100PercentAndWhatIsLargerThanTheWindow() throws {
    // Enlarged to 233%, 117% and 1400%.
    #expect(try levels(800, 600).all == [.full, .fit, .quadruple])
    #expect(try levels(800, 600, scale: 1).all == [.full, .fit, .double, .quadruple])
    #expect(try levels(100, 100).all == [.full, .fit])
    // Without enlarging, the whole photo is at 100% already.
    #expect(try levels(800, 600, enlarges: false).all == [.fit, .double, .quadruple])
    #expect(try levels(100, 100, enlarges: false).all == [.fit, .double, .quadruple])
}

@Test(arguments: [0, 1, 2, 3])
func aLevelThatLooksLikeTheWholePhotoIsLeftOut(more: Int) throws {
    // The whole photo is at 50%, or less than two pixels smaller.
    #expect(try levels(4_000 + more, 2_800).all == [.fit, .full, .double, .quadruple])
    #expect(try levels(2_000 + min(more, 1), 1_400).all == [.fit, .double, .quadruple])
    #expect(try levels(4_010, 2_800).all.contains(.half))
}

@Test func theKeysGoOneLevelUpOrDownAndStopAtTheEnds() throws {
    func way(_ levels: ZoomLevels, from start: ZoomLevel, _ step: Int) -> [ZoomLevel] {
        var way = [start]
        // Limited, so that a mistake doesn't go around forever.
        while way.count < 10, let last = way.last, let next = levels.next(after: last, step: step) { way.append(next) }
        return way
    }
    let large = try levels(8_256, 5_504), small = try levels(800, 600)
    #expect(way(large, from: .fit, 1) == [.fit, .half, .full, .double, .quadruple])
    #expect(way(large, from: .quadruple, -1) == [.quadruple, .double, .full, .half, .fit])
    #expect(way(small, from: .full, 1) == [.full, .fit, .quadruple])
    #expect(way(small, from: .quadruple, -1) == [.quadruple, .fit, .full])
}

@Test func aPhotoWithoutTheLevelIsShownWhole() throws {
    let normal = try levels(3_000, 2_000), small = try levels(800, 600)
    #expect(normal.shown(for: .half) == .fit)
    #expect(small.shown(for: .double) == .fit)
    for level in normal.all { #expect(normal.shown(for: level) == level) }
}

@Test func spaceGoesToTheLevelUsedLastOrTheNextLargerOne() throws {
    let large = try levels(8_256, 5_504), normal = try levels(3_000, 2_000)
    let small = try levels(800, 600), tiny = try levels(100, 100)
    for level in ZoomLevel.allCases where level != .fit {
        #expect(large.other(than: .fit, last: level) == level)
        #expect(large.other(than: level, last: level) == .fit)
    }
    #expect(normal.other(than: .fit, last: .half) == .full)
    #expect(small.other(than: .fit, last: .double) == .quadruple)
    #expect(try levels(800, 600, enlarges: false).other(than: .fit, last: .full) == .double)
    #expect(tiny.other(than: .fit, last: .quadruple) == .full, "there is no larger one")
}

/// Its thumbnail is there before, and it can already be zoomed.
@Test func aPhotoWithoutAKnownSizeHasEveryLevel() {
    #expect(ZoomLevels().all == ZoomLevel.allCases)
    #expect(ZoomLevels().shown(for: .half) == .half)
}
