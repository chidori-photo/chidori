import Foundation
import Observation

/// What a section may have of the height of its side of the window. Sections that scroll together count
/// as one.
///
/// Each side has a list of these, in which nothing says what is in them.
struct SectionShare: Hashable {
    /// For the line above it, and the menu.
    let name: String
    /// Where the place of that line is remembered. Nil for the topmost section, which has none.
    var key: String?
    /// How high it is while it is closed.
    let closedHeight: Double
    /// For which it always has room while it is open.
    let leastHeight: Double
    /// How much it gets compared with the others if all need more than there is.
    var weight: Double = 1
    /// Whether it leaves to others what its rows don't need. Otherwise nothing that is in it ever moves a
    /// line.
    var followsRows = false
}

/// A section that is there now.
struct ShownSection: Equatable {
    let share: SectionShare
    let isOpen: Bool
}

/// The sections at one side of the window as they were laid out.
struct ShownSections: Equatable {
    let sections: [ShownSection]
    /// Below the window's toolbar.
    let height: Double

    var heights: SectionHeights {
        SectionHeights(sections.map { section in
            let share = section.share
            return section.isOpen
                ? .sharing(heading: share.closedHeight, least: share.leastHeight, weight: share.weight)
                : .fixed(share.closedHeight)
        }, height: height)
    }

    /// The sections with a line above them that can be dragged.
    var lines: [SectionShare] { heights.lines.map { sections[$0].share } }

    /// By section, as `SectionHeights` counts them.
    func indexed(_ places: [SectionShare: Double]) -> [Int: Double] {
        var indexed: [Int: Double] = [:]
        for (index, section) in sections.enumerated() { indexed[index] = places[section.share] }
        return indexed
    }
}

/// Where the lines between the sections at one side of the window are. A place is a height above the lower
/// edge.
///
/// What the user chose and what is drawn are kept apart, as in `FilmstripSize`. So a low window moves no
/// line for good, and neither does closing a section.
@MainActor
@Observable
final class SectionDivision {
    /// Where the user put the line above a section. Without one, the sections share the height by themselves.
    private(set) var chosen: [SectionShare: Double] = [:]
    /// Where the lines stay from when the pointer comes to what is below one until it leaves the side.
    /// Otherwise a folder that indexing found could move a line, and put something else under the pointer.
    /// It holds over the first section too: at the end of a list, all rows would move with the line, just
    /// when the pointer gets there.
    private(set) var held: [SectionShare: Double] = [:]
    /// Nil before the first layout.
    var shown: ShownSections? {
        didSet {
            if shown?.sections != oldValue?.sections { held = [:] }
        }
    }
    /// Where the lines were when they were laid out last.
    private var laidOut: [SectionShare: Double] = [:]

    /// What the places were when the user pressed the mouse button on a line.
    private struct Drag {
        let drawn: Double
        let chosen: Double?
    }

    private var drag: Drag?
    /// Whether the user is dragging a row of a section.
    var isDraggingRow = false
    /// Whether the user is dragging that, or a line. The lines don't move by themselves then.
    var isDragging: Bool { drag != nil || isDraggingRow }
    @ObservationIgnored private let defaults: UserDefaults?

    /// - Parameters:
    ///   - sections: All that can be at this side.
    ///   - defaults: Where the places are remembered, or nil to keep them in memory.
    init(_ sections: [SectionShare], defaults: UserDefaults?) {
        self.defaults = defaults
        for section in sections {
            // `as? Double` is nil for anything that isn't a number.
            let saved = section.key.flatMap { defaults?.object(forKey: $0) } as? Double
            chosen[section] = saved.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        }
    }

    // MARK: - What the window tells

    func lineWasLaidOut(above section: SectionShare, at place: Double) {
        if laidOut[section] != place { laidOut[section] = place }
    }

    /// The pointer is below a line, or on it. This comes again whenever it moves there.
    func hold() {
        if held.isEmpty, let lines = shown?.lines, !lines.isEmpty {
            held = laidOut.filter { lines.contains($0.key) }
        }
    }

    func letGo() {
        if !held.isEmpty { held = [:] }
    }

    // MARK: - The lines

    /// Those that don't move by themselves now.
    var places: [SectionShare: Double] { held.merging(chosen) { _, chosen in chosen } }

    func line(above section: SectionShare) -> SectionLine { SectionLine(division: self, section: section) }

    fileprivate func limits(ofLineAbove section: SectionShare) -> ClosedRange<Double>? {
        guard let shown, let index = shown.sections.firstIndex(where: { $0.share == section }) else {
            return nil
        }
        let heights = shown.heights
        return heights.lines.contains(index)
            ? heights.limits(ofLineAbove: index, places: shown.indexed(places)) : nil
    }

    fileprivate func drawn(above section: SectionShare) -> Double {
        let laidOut = laidOut[section] ?? 0
        guard let place = chosen[section], let limits = limits(ofLineAbove: section) else {
            return laidOut
        }
        return min(max(place, limits.lowerBound), limits.upperBound)
    }

    fileprivate func choose(_ place: Double?, above section: SectionShare) {
        if chosen[section] != place {
            chosen[section] = place
            if let key = section.key { defaults?.set(place, forKey: key) }
        }
    }

    fileprivate func beginDrag(above section: SectionShare) {
        drag = Drag(drawn: drawn(above: section), chosen: chosen[section])
    }

    fileprivate func drag(above section: SectionShare, by distance: Double) {
        guard let drag, let limits = limits(ofLineAbove: section) else {
            return
        }
        let place = min(max(drag.drawn + distance, limits.lowerBound), limits.upperBound)
        // Back where it began, nothing was chosen.
        choose(place == drag.drawn ? drag.chosen : place, above: section)
    }

    fileprivate func endDrag() {
        drag = nil
    }
}

/// The line above a section, for its edge and the menu. It keeps nothing itself.
@MainActor
final class SectionLine: PaneHeight {
    private let division: SectionDivision
    /// The one below the line.
    let section: SectionShare

    fileprivate init(division: SectionDivision, section: SectionShare) {
        self.division = division
        self.section = section
    }

    var limits: ClosedRange<Double>? { division.limits(ofLineAbove: section) }
    var drawn: Double { division.drawn(above: section) }

    /// By one row.
    func step(_ step: Int) {
        if canStep(step), let limits {
            let place = drawn + Double(step) * Double(OutlinePresentationMetrics.rowHeight)
            division.choose(min(max(place, limits.lowerBound), limits.upperBound), above: section)
        }
    }

    func beginDrag() { division.beginDrag(above: section) }
    func drag(by distance: Double) { division.drag(above: section, by: distance) }
    func endDrag() { division.endDrag() }

    var canReset: Bool { division.chosen[section] != nil }

    /// Lets the sections beside it share the height by themselves again.
    func reset() {
        division.choose(nil, above: section)
        division.letGo()
    }
}
