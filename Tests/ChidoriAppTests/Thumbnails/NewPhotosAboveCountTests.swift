// Covers "The number of new photos above", "Only new photos that I haven't seen count, and only
// above", "Scrolling up past new photos" and "A photo that comes back into the filter isn't new" in
// features/browsing/folder-refresh.feature, without a view.
import Testing
@testable import ChidoriApp

/// A view that has just opened with the photos 1 to 100, scrolled to the 51st.
private func opened(highestOfAll: Int64 = 0) -> NewPhotosAbove {
    var above = NewPhotosAbove()
    above.show(Array(1...100), highestOfAll: highestOfAll)
    above.see(50...59, isScrolled: true)
    return above
}

@Test func onlyThePhotosOfARefreshAreNew() {
    var above = opened()
    #expect(above.count == 0 && !above.hasNews)
    above.show([101, 102] + (1...100) + [103], highestOfAll: 0)
    above.see(52...61, isScrolled: false)
    #expect(above.count == 2)
    // Others go in the same refresh, and an older one of the catalog comes.
    above.show([101, 102, 104] + (11...100) + [103], highestOfAll: 0)
    above.see(43...52, isScrolled: false)
    #expect(above.count == 3)
    above.show([102, 104] + (1...100) + [103], highestOfAll: 0)
    above.see(52...61, isScrolled: false)
    #expect(above.count == 2)
}

/// The button would disappear for a moment otherwise.
@Test func theNumberStaysUntilThePhotosAreInView() {
    var above = opened()
    above.show([101, 102] + (1...100), highestOfAll: 0)
    above.see(52...61, isScrolled: false)
    above.show([102, 101, 103] + (1...100), highestOfAll: 0)
    #expect(above.count == 2)
    above.show(Array(1...100), highestOfAll: 0)
    #expect(above.count == 2 && above.hasNews)
    above.see(50...59, isScrolled: false)
    #expect(above.count == 0)
}

@Test func whatISawIsNoNews() {
    let photos: [Int64] = [101, 102] + (1...20) + [103] + (21...100) + [104]
    var above = opened()
    above.show(photos, highestOfAll: 0)
    above.see(52...61, isScrolled: false)
    #expect(above.count == 3)
    // Down past one that hasn't been in view.
    above.see(103...103, isScrolled: true)
    #expect(above.count == 3)
    // Into view, and up past one.
    above.see(22...25, isScrolled: true)
    above.see(60...69, isScrolled: true)
    #expect(above.count == 2)
    above.see(1...5, isScrolled: true)
    #expect(above.count == 1)
    above.see(0...4, isScrolled: true)
    above.see(60...69, isScrolled: true)
    #expect(above.count == 0)
    // Nor after the next refresh, although they are in other places.
    above.show([105] + photos.reversed(), highestOfAll: 0)
    above.see(60...69, isScrolled: false)
    #expect(above.count == 1)
}

/// Such as when a message goes: nobody went up, and the one below hasn't been in view.
@Test func onlyWhoeverGoesUpHasSeenWhatIsBelow() {
    for isScrolled in [false, true] {
        var above = opened()
        above.show(Array(1...70) + [101] + (71...100), highestOfAll: 0)
        above.see(50...59, isScrolled: false)
        above.see(47...56, isScrolled: isScrolled)
        above.see(80...89, isScrolled: true)
        #expect(above.count == (isScrolled ? 0 : 1))
    }
}

/// Back from Loupe view: photos above are gone, so the same ones have lower places.
@Test func whoeverIsWhereTheyWereHasNotGoneUp() {
    var above = opened()
    above.show([101] + (1...100), highestOfAll: 0)
    above.see(51...60, isScrolled: false)
    above.show(Array(21...70) + [102] + (71...100), highestOfAll: 0)
    above.see(30...39, isScrolled: true)
    above.see(60...69, isScrolled: true)
    #expect(above.count == 1)
}

/// - Parameter wasThere: Whether the filter hid it when the view opened, or a refresh found it
///   since.
@Test(arguments: [true, false])
func aPhotoThatFitsTheFilterLaterIsNotNew(wasThere: Bool) {
    var above = opened(highestOfAll: wasThere ? 200 : 0)
    if !wasThere {
        above.show([150] + (1...100), highestOfAll: 200)
        above.see(51...60, isScrolled: false)
        #expect(above.count == 1)
    }
    above.show([200] + (1...100), highestOfAll: 200)
    above.see(51...60, isScrolled: false)
    #expect(above.count == 0)
    above.show([201, 200] + (1...100), highestOfAll: 201)
    above.see(52...61, isScrolled: false)
    #expect(above.count == 1)
}

/// chidori recognizes a moved photo, and it gets its old ID back. As 101, it was seen before.
@Test func aPhotoThatChidoriRecognizesIsNotNew() {
    var above = NewPhotosAbove()
    above.show([1, 2, 3, 60], highestOfAll: 0)
    above.show([1, 101, 2, 3, 60], highestOfAll: 0)
    above.see(0...1, isScrolled: false)
    above.show([1, 80, 2, 3, 60], highestOfAll: 0)
    above.see(4...4, isScrolled: true)
    #expect(above.count == 0)
}

@Test func anEmptyFolderHasNoNewsAboveEither() {
    var above = NewPhotosAbove()
    above.show([], highestOfAll: 0)
    above.show([1, 2, 3], highestOfAll: 0)
    above.see(2...2, isScrolled: false)
    #expect(above.count == 2)
    above.show([], highestOfAll: 0)
    above.show([4], highestOfAll: 0)
    above.see(0...0, isScrolled: false)
    #expect(above.count == 0)
}
