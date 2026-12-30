import Foundation

/// How sections, one below the other, share the height of one side of the window.
///
/// It is about numbers alone, so that a `Layout` can use it wherever SwiftUI calls that. Sections are
/// counted from the top. The place of a line is how far it is above the lower edge, so that a window
/// that gets higher gives its room to what is above the line.
struct SectionHeights: Equatable {
    /// `enum` cases can hold values of their own, so a section has only the numbers that count for it.
    enum Section: Equatable {
        /// Always this high: a closed one, of which only the heading is there, or one whose rows are
        /// always the same.
        case fixed(Double)
        /// Gets a part of what the fixed ones leave.
        ///
        /// - heading: What is left of it if there isn't even room for the least height of all.
        /// - least: For which it always has room otherwise.
        /// - weight: How much it gets compared with the others if all need more than there is.
        case sharing(heading: Double, least: Double, weight: Double)

        var isSharing: Bool { if case .sharing = self { true } else { false } }
    }

    let sections: [Section]
    let height: Double
    /// The least height of each. In a window that is too low for all of them, the rows give way
    /// before the headings do.
    private let least: [Double]

    init(_ sections: [Section], height: Double) {
        self.sections = sections
        self.height = height
        let headings = sections.map { switch $0 { case .fixed(let height), .sharing(let height, _, _): height } }
        let wanted = sections.map { switch $0 { case .fixed(let height), .sharing(_, let height, _): height } }
        let (allHeadings, all) = (headings.reduce(0, +), wanted.reduce(0, +))
        if all <= height {
            least = wanted
        } else if allHeadings < height {
            let part = (height - allHeadings) / (all - allHeadings)
            least = zip(headings, wanted).map { $0 + ($1 - $0) * part }
        } else {
            least = headings.map { $0 * max(0, height) / allHeadings }
        }
    }

    // MARK: - Lines

    /// The sections with a line above them that can be dragged: both what is above it and what is below
    /// can get higher and lower.
    var lines: [Int] { Array(sections.indices.filter { sections[$0].isSharing }.dropFirst()) }

    /// Where lines are in this height: where they should be, as far as each section keeps its least
    /// height. If there is no room for all of them, the upper lines give way first.
    ///
    /// - Parameter places: Where they should be, by the section below. Those of sections that have no line
    ///   now don't count.
    func fitting(_ places: [Int: Double]) -> [Int: Double] {
        let lines = lines.filter { places[$0] != nil }
        var fitting = places.filter { lines.contains($0.key) }
        var (end, floor) = (sections.count, 0.0)
        for line in lines.reversed() {
            floor = max(fitting[line] ?? 0, floor + leastHeight(of: line..<end))
            (fitting[line], end) = (floor, line)
        }
        var (start, ceiling) = (0, height)
        for line in lines {
            ceiling = min(fitting[line] ?? 0, ceiling - leastHeight(of: start..<line))
            (fitting[line], start) = (ceiling, line)
        }
        return fitting
    }

    /// How far a line can be moved while the others stay in their places.
    func limits(ofLineAbove section: Int, places: [Int: Double]) -> ClosedRange<Double> {
        var others = places
        others[section] = nil
        others = fitting(others)
        let below = others.filter { $0.key > section }.min { $0.key < $1.key } ?? (sections.count, 0)
        let above = others.filter { $0.key < section }.max { $0.key < $1.key } ?? (0, height)
        let lowest = below.value + leastHeight(of: section..<below.key)
        return lowest...max(lowest, above.value - leastHeight(of: above.key..<section))
    }

    private func leastHeight(of range: Range<Int>) -> Double { least[range].reduce(0, +) }

    // MARK: - Heights

    /// How high each section is. Together they always fill the height.
    ///
    /// - Parameters:
    ///   - places: Where lines should be, by the section below. Between two of them, and beside the only
    ///     one, the sections share the height by themselves.
    ///   - need: What all rows of a section take. It never gets more than that while another one
    ///     can use it. It is only asked where that makes a difference.
    func heights(places: [Int: Double] = [:], need: (Int) -> Double = { _ in .infinity }) -> [Double] {
        var heights = least
        guard least.reduce(0, +) < height else {
            return heights
        }
        var (start, top) = (0, height)
        for (line, place) in fitting(places).sorted(by: { $0.key < $1.key }) + [(sections.count, 0)] {
            share(top - place, among: start..<line, need: need, heights: &heights)
            (start, top) = (line, place)
        }
        return heights
    }

    /// Gives each section its part by weight, but at least its least height and at most what it needs. What
    /// one of them can't use, or needs more, changes the parts of the others, so this takes several turns.
    private func share(_ room: Double, among range: Range<Int>, need: (Int) -> Double, heights: inout [Double]) {
        let sharing = range.filter { sections[$0].isSharing }
        // Something has to fill the room if all are closed.
        guard let first = sharing.first ?? range.first else {
            return
        }
        if sharing.count > 1 {
            let most = Dictionary(uniqueKeysWithValues: sharing.map { ($0, max(least[$0], need($0))) })
            var free = room - range.filter { !sections[$0].isSharing }.reduce(0) { $0 + least[$1] }
            var left = sharing
            while !left.isEmpty {
                let weights = left.reduce(0) { $0 + weight(of: $1) }
                let parts = left.map { free * weight(of: $0) / weights }
                let possible = zip(left, parts).map { min(max($1, least[$0]), most[$0] ?? $1) }
                let tooMuch = possible.reduce(0, +) - parts.reduce(0, +)
                // Those that hit the limit that matters keep it, and the others share again.
                let settled = left.indices.filter {
                    tooMuch == 0 || (tooMuch > 0 ? possible[$0] > parts[$0] : possible[$0] < parts[$0])
                }
                for index in settled {
                    // Whole points, so that no text is blurred. 344 can come out as 343.9999.
                    heights[left[index]] = (possible[index] + 0.001).rounded(.down)
                    free -= possible[index]
                }
                left = left.indices.filter { !settled.contains($0) }.map { left[$0] }
            }
        }
        // The topmost one has what nobody needs, so that the others stay where they are.
        heights[first] = room - range.filter { $0 != first }.reduce(0) { $0 + heights[$1] }
    }

    private func weight(of section: Int) -> Double {
        if case .sharing(_, _, let weight) = sections[section] { weight } else { 0 }
    }
}
