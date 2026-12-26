// Covers the number in "The number of new photos above" and "The new photos above are no longer
// news" in features/browsing/folder-refresh.feature, without a view.
import Testing
@testable import ChidoriApp

@Test func aRefreshCountsHowFarThePhotoThatStaysHasMoved() {
    var above = NewPhotosAbove()
    above.follow(from: 99, to: 111, because: .refresh)
    above.follow(from: 111, to: 1_111, because: .refresh)
    #expect(above.count == 1_012)
    above.follow(from: 1_111, to: 1_100, because: .refresh)
    #expect(above.count == 1_001)
    // More are gone than were new.
    above.follow(from: 1_100, to: 20, because: .refresh)
    #expect(above.count == 0)
    above.follow(from: 20, to: 22, because: .refresh)
    #expect(above.count == 2)
}

@Test func whatTheFilterFindsAgainIsNotNew() {
    var above = NewPhotosAbove()
    above.follow(from: 99, to: 111, because: .refresh)
    above.follow(from: 111, to: 115, because: .filter)
    #expect(above.count == 12)
    above.follow(from: 115, to: 110, because: .filter)
    #expect(above.count == 7)
}

@Test(arguments: [PhotosCause.subfolders, .order, .newView])
func otherPhotosAreNoNews(cause: PhotosCause) {
    var above = NewPhotosAbove()
    above.follow(from: 99, to: 111, because: .refresh)
    above.follow(from: 111, to: 200, because: cause)
    #expect(above.count == 0)
}

@Test func whatISeeIsNotAbove() {
    var above = NewPhotosAbove()
    above.follow(from: 0, to: 12, because: .refresh)
    above.see(topmost: 40)
    #expect(above.count == 12)
    above.see(topmost: 8)
    above.see(topmost: 40)
    #expect(above.count == 8)
}

@Test func aFilterIsAWeakerCauseThanASwitch() {
    var changes = PlaceChanges()
    changes.expectPhotos(because: .filter)
    changes.notePhotos()
    #expect(changes.photosCause(since: 0) == .filter)
    #expect(changes.nextCause == .refresh)
    let seen = changes.count
    changes.notePhotos()
    #expect(changes.photosCause(since: 0) == .filter && changes.photosCause(since: seen) == .refresh)
    changes.expectPhotos(because: .subfolders)
    changes.expectPhotos(because: .filter)
    #expect(changes.nextCause == .subfolders)
}
