// Scenarios: features/browsing/shared-sidebar.feature, features/labeling/keyword-list.feature
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriApp

private let rowsOf: [Int: Double] = [5: 5 * 24 + 36, 13: 13 * 24 + 36, 5_000: 5_000 * 24 + 36, 1: 24 + 36, 170: 170 * 24 + 37]

/// The folders and the collections in the smallest window.
@Test(arguments: [
    (5, 170, 344.0), (13, 170, 200), (5_000, 1, 109), (5_000, 170, 200), (13, 1, 109), (1, 170, 391),
])
func twoSectionsShareWhatTheOtherLeavesFree(folders: Int, collections: Int, height: Double) throws {
    let needs = [try #require(rowsOf[folders]), try #require(rowsOf[collections])]
    let shown = ShownSections(sections: [SectionShare.folders, .collections].map { ShownSection(share: $0, isOpen: true) }, height: 500)
    #expect(shown.heights.heights { needs[$0] } == [500 - height, height])
}

/// A section that needs little leaves its rest to all the others, by their weights.
@Test func whatOneOfSeveralLeavesGoesToAllOthers() {
    let rule = SectionHeights([1, 1, 2, 1].map { .sharing(heading: 27, least: 100, weight: $0) }, height: 1_000)
    #expect(rule.heights { [.infinity, 120, .infinity, .infinity][$0] } == [220, 120, 440, 220])
    // Nobody needs the rest.
    #expect(rule.heights { _ in 150 } == [550, 150, 150, 150])
}

/// Its heading stands at the lower edge, and one that is always as high as its rows keeps its height.
@Test func aClosedSectionHasOnlyItsHeading() {
    let open = SectionHeights.Section.sharing(heading: 27, least: 100, weight: 1)
    #expect(SectionHeights([open, .fixed(27)], height: 500).heights() == [473, 27])
    #expect(SectionHeights([.fixed(27), open], height: 500).heights() == [27, 473])
    #expect(SectionHeights([.fixed(27), .fixed(27)], height: 500).heights() == [473, 27])
    #expect(SectionHeights([.fixed(150), open, .fixed(27), open], height: 500).heights() == [150, 162, 27, 161])
    #expect(SectionHeights([.fixed(150), open, .fixed(27), open], height: 500).lines == [3])
}

/// The layout asks for these numbers while a window opens, when it can have any height.
@Test func aWindowThatIsTooLowTakesTheRowsBeforeTheHeadings() {
    let sections = [SectionHeights.Section](repeating: .sharing(heading: 27, least: 109, weight: 1), count: 5)
    for height in [0.0, 1, 50, 134, 135, 136, 300, 500, 544, 545] {
        let rule = SectionHeights(sections, height: height)
        let heights = rule.heights(places: [2: 400, 4: 10])
        #expect(abs(heights.reduce(0, +) - height) < 0.001, "\(height)")
        #expect(heights.allSatisfy { $0 >= (height < 135 ? 0 : 26.999) }, "\(height)")
        for line in rule.lines {
            let limits = rule.limits(ofLineAbove: line, places: [2: 400, 4: 10])
            #expect(limits.upperBound - limits.lowerBound < 0.001, "\(height)")
        }
    }
}

@Test func linesThatHaveNoRoomMoveTogetherAndTheUpperOneFirst() {
    let sections = [SectionHeights.Section](repeating: .sharing(heading: 27, least: 100, weight: 1), count: 3)
    let places = [1: 700.0, 2: 400.0]
    #expect(SectionHeights(sections, height: 900).fitting(places) == places)
    #expect(SectionHeights(sections, height: 700).fitting(places) == [1: 600, 2: 400])
    #expect(SectionHeights(sections, height: 450).fitting(places) == [1: 350, 2: 250])
}

private func share(_ number: Int) -> SectionShare {
    SectionShare(
        name: "Section \(number)", key: "section\(number)", closedHeight: number == 0 ? 26 : 27,
        // Five of these just fit into the smallest window.
        leastHeight: 80 + Double(5 * number), weight: Double(1 + number % 3))
}

/// Opens, closes and drags in any order, also in windows of other heights, and after a restart.
@MainActor
@Test(arguments: 2...5, 1...40)
func sectionsKeepTheirPlacesWhateverTheUserDoes(count: Int, seed: UInt64) throws {
    var random = SplitMix64(seed: seed)
    let name = "chidori-test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let shares = (0..<count).map { share($0) }
    var division = SectionDivision(shares, defaults: defaults)
    var isOpen = [Bool](repeating: true, count: count)
    var height = 500.0
    /// What the user chose last for each line.
    var chosen: [SectionShare: Double] = [:]

    /// What the window does after each change.
    func layOut() -> [Double] {
        let shown = ShownSections(
            sections: zip(shares, isOpen).map { ShownSection(share: $0, isOpen: $1) }, height: height)
        division.shown = shown
        let heights = shown.heights.heights(places: shown.indexed(division.places))
        for line in shown.heights.lines {
            division.lineWasLaidOut(above: shares[line], at: heights[line...].reduce(0, +))
        }
        return heights
    }

    var heights = layOut()
    for turn in 0..<60 {
        let before = (isOpen, height, heights)
        switch Int.random(in: 0..<6, using: &random) {
        case 0, 1:
            isOpen[Int.random(in: 0..<count, using: &random)].toggle()
            heights = layOut()
        case 2:
            height = Double(Int.random(in: 500...1_400, using: &random))
            heights = layOut()
        case 3:
            division = SectionDivision(shares, defaults: defaults)
            #expect(layOut() == heights, "\(turn): after a restart")
        case let action:
            guard let share = division.shown?.lines.randomElement(using: &random) else { continue }
            let line = division.line(above: share)
            let limits = try #require(line.limits)
            if action == 4 {
                let start = line.drawn
                let distance = Double(Int.random(in: -500...500, using: &random))
                line.beginDrag()
                line.drag(by: distance / 2)
                _ = layOut()
                line.drag(by: distance)
                line.endDrag()
                heights = layOut()
                let place = min(max(start + distance, limits.lowerBound), limits.upperBound)
                #expect(line.drawn == place, "\(turn): it follows the pointer")
                if place != start { chosen[share] = place }
            } else {
                line.reset()
                heights = layOut()
                chosen[share] = nil
                #expect(!line.canReset)
            }
        }
        #expect(heights.reduce(0, +) == height, "\(turn)")
        for (index, share) in shares.enumerated() {
            if isOpen[index] {
                #expect(heights[index] >= share.leastHeight, "\(turn): section \(index)")
            } else if index > 0 {
                #expect(heights[index] == share.closedHeight || !isOpen[..<index].contains(true), "\(turn): section \(index)")
            }
        }
        #expect(division.chosen == chosen, "\(turn): only the user moves a line for good")
        // Back to what was there, as if nothing had happened.
        if division.chosen == chosen, (isOpen, height) != (before.0, before.1) {
            let now = (isOpen, height)
            (isOpen, height) = (before.0, before.1)
            #expect(layOut() == before.2, "\(turn)")
            (isOpen, height) = now
            #expect(layOut() == heights, "\(turn)")
        }
    }
}

@MainActor
@Test(arguments: ["abc" as any Sendable, Double.nan, Double.infinity, [1, 2], -5.0, 0] as [any Sendable])
func aSavedPlaceThatMakesNoSenseIsNone(saved: any Sendable) throws {
    let name = "chidori-test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let sections = [SectionShare.folders, .collections]
    let division = SectionDivision(sections, defaults: defaults)
    division.shown = ShownSections(sections: sections.map { ShownSection(share: $0, isOpen: true) }, height: 500)
    division.line(above: .collections).step(1)
    try #require(SectionDivision(sections, defaults: defaults).chosen == division.chosen)
    // Older versions of chidori saved the height of the collections under this name.
    try #require(defaults.object(forKey: "collectionsHeight") != nil)
    defaults.set(saved, forKey: "collectionsHeight")
    #expect(SectionDivision(sections, defaults: defaults).chosen.isEmpty)
}
