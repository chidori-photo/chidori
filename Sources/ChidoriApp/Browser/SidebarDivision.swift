import Foundation
import Observation

/// How high the collections are below the folders, in points. The folders have the rest.
///
/// It is about numbers alone, so that a `Layout` can use it wherever SwiftUI calls that.
enum SidebarShare {
    /// A heading and three rows, for which each list always has room, with the line between the two.
    static let smallest = 1 + SectionHeadingMetrics.height
        + 3 * Double(OutlinePresentationMetrics.rowHeight) + Double(OutlinePresentationMetrics.spaceBelowRows)

    /// How high the collections can be in a sidebar of this height.
    static func limits(in height: Double) -> ClosedRange<Double> {
        // While a window opens, it can be lower than both lists.
        smallest...max(smallest, height - smallest)
    }

    /// How high they are while the lists share the sidebar by themselves: as high as they need. If both
    /// need more than there is, the folders get 60 percent.
    ///
    /// - Parameters:
    ///   - folders: What the heading and all rows of the folders take.
    ///   - collections: The same for the collections.
    static func shared(in height: Double, folders: Double, collections: Double) -> Double {
        limited(min(collections, max(height * 0.4, height - folders)), in: height)
    }

    static func limited(_ collections: Double, in height: Double) -> Double {
        let limits = limits(in: height)
        return min(max(collections, limits.lowerBound), limits.upperBound)
    }
}

/// Where the line between the folders and the collections is in the sidebar, and whether the
/// collections are shown at all.
///
/// What the user chose and what is drawn are kept apart, as in `FilmstripSize`. So a low window
/// takes nothing from the collections for good.
@MainActor
@Observable
final class SidebarDivision: PaneHeight {
    /// Whether the sidebar shows more of the collections than their heading.
    var showsCollections: Bool {
        didSet {
            defaults?.set(showsCollections, forKey: Self.showsCollectionsKey)
            held = nil
        }
    }
    /// The height that the user gave the collections, with their heading. Nil while the lists share
    /// the sidebar by themselves.
    private(set) var chosen: Double? {
        didSet {
            if chosen != oldValue {
                defaults?.set(chosen, forKey: Self.chosenKey)
            }
        }
    }
    /// The height that the collections keep from when the pointer comes to them or the line until it
    /// leaves the sidebar. Otherwise a folder that indexing found could move the line, and put something
    /// else under the pointer. It holds over the folders too: at the end of their list, all rows would
    /// move with the line, just when the pointer gets there.
    private(set) var held: Double?
    /// The height of the sidebar below the window's toolbar, or nil while the line isn't shown.
    var available: Double?
    /// The height that the collections had when they were laid out last.
    private var laidOut: Double = 0

    /// What the heights were when the user pressed the mouse button.
    private struct Drag {
        let drawn: Double
        let chosen: Double?
    }

    private var drag: Drag?
    /// Whether the user is dragging a row of the collections.
    var isDraggingCollection = false
    /// Whether the user is dragging that, or the line. The line doesn't move by itself then.
    var isDragging: Bool { drag != nil || isDraggingCollection }
    @ObservationIgnored private let defaults: UserDefaults?
    private static let chosenKey = "collectionsHeight"
    /// Older than this type.
    private static let showsCollectionsKey = "expandsCollections"

    /// - Parameter defaults: Where it is remembered, or nil to keep it in memory.
    init(defaults: UserDefaults?) {
        self.defaults = defaults
        // `as? Double` is nil for anything that isn't a number.
        let saved = defaults?.object(forKey: Self.chosenKey) as? Double
        chosen = saved.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        // Not `bool(forKey:)`, which is false for a setting that was never saved.
        showsCollections = defaults?.object(forKey: Self.showsCollectionsKey) as? Bool ?? true
    }

    // MARK: - What the window tells

    func collectionsWereLaidOut(height: Double) {
        if showsCollections, laidOut != height { laidOut = height }
    }

    /// The pointer is over the collections or the line. This comes again whenever it moves there.
    func pointerCameToCollections() {
        if held == nil, available != nil {
            held = laidOut
        }
    }

    func pointerLeftSidebar() {
        held = nil
    }

    // MARK: - The line

    var limits: ClosedRange<Double>? { available.map(SidebarShare.limits) }

    var drawn: Double {
        guard let chosen, let available else {
            return laidOut
        }
        return SidebarShare.limited(chosen, in: available)
    }

    /// By one row.
    func step(_ step: Int) {
        if canStep(step), let available {
            chosen = SidebarShare.limited(
                drawn + Double(step) * Double(OutlinePresentationMetrics.rowHeight), in: available)
        }
    }

    func beginDrag() {
        drag = Drag(drawn: drawn, chosen: chosen)
    }

    func drag(by distance: Double) {
        guard let drag, let available else {
            return
        }
        let height = SidebarShare.limited(drag.drawn + distance, in: available)
        // Back where it began, nothing was chosen.
        chosen = height == drag.drawn ? drag.chosen : height
    }

    func endDrag() {
        drag = nil
    }

    var canReset: Bool { chosen != nil }

    /// Lets the lists share the sidebar by themselves again.
    func reset() {
        chosen = nil
        held = nil
    }
}
