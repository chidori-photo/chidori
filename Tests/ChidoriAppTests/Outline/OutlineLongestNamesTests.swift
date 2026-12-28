// How wide a tree with long names is, without a window. OutlineDeepRowsTests has the same in a list.
import AppKit
import Testing
@testable import ChidoriApp

@MainActor
private struct Names {
    var longest = OutlineLongestNames()

    /// A folder with one in it.
    static func folder(_ title: String, with inner: String) -> OutlineNodeBox<Int> {
        let inner = OutlineNodeSnapshot(id: 2, title: inner, detail: nil, children: [])
        return OutlineNodeBox(node: OutlineNodeSnapshot(id: 1, title: title, detail: nil, children: [inner]))
    }

    mutating func update(_ box: OutlineNodeBox<Int>, isOpen: Bool = true, roomAtEnd: CGFloat = 0) -> [CGFloat] {
        longest.update(from: [box], isOpen: { _ in isOpen }, roomAtEnd: { _ in roomAtEnd })
        return longest.widths
    }
}

@MainActor
@Test func eachLevelHasItsLongestNameWithWhatStandsAfterIt() {
    var names = Names()
    let box = Names.folder("Trips", with: "Summer holidays")
    names.longest.rowsChanged()
    #expect(names.update(box, roomAtEnd: 20) == [NameWidth.of("Trips") + 20, NameWidth.of("Summer holidays") + 20])
    names.longest.rowsChanged()
    names.longest.rowsAreGone()
    #expect(names.update(box, isOpen: false) == [NameWidth.of("Trips")], "what is in a closed one has no row")
}

/// A list that is scrolled to its end would move.
@MainActor
@Test func theListOnlyGetsNarrowerOnceRowsAreGone() {
    var names = Names()
    names.longest.rowsChanged()
    let before = names.update(Names.folder("Trips", with: "Summer holidays"), roomAtEnd: 20)
    let shorter = Names.folder("Trips", with: "Rome")
    #expect(names.update(shorter) == before, "nobody said that something changed")
    names.longest.rowsChanged()
    #expect(names.update(shorter) == before)
    names.longest.rowsChanged()
    names.longest.rowsAreGone()
    #expect(names.update(shorter) == [NameWidth.of("Trips"), NameWidth.of("Rome")])
}

@MainActor
@Test func aSingleNameCannotMakeTheListEndless() {
    var names = Names()
    names.longest.rowsChanged()
    let widths = names.update(Names.folder(String(repeating: "Summer ", count: 500), with: "Rome"))
    #expect(widths == [600, NameWidth.of("Rome")])
}
