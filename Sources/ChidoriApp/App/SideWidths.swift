import Foundation
import Observation

/// The two sides of the window, which the user makes wider or narrower by dragging their edge.
enum WindowSide: String {
    case sidebar
    case rightPanel

    var other: Self { self == .sidebar ? .rightPanel : .sidebar }
    var smallest: Double { self == .sidebar ? 210 : RightPanel.width }
    /// What a double-click on the edge goes back to.
    var normal: Double { self == .sidebar ? 260 : RightPanel.width }
    static let largest: Double = 500
    /// The line that macOS draws at the edge of the right panel, which is part of it.
    var line: Double { self == .sidebar ? 0 : 1 }

    fileprivate var key: String { "\(rawValue)Width" }
}

/// How wide the sidebar and the right panel are.
///
/// What the user chose and what is drawn are kept apart, as in `FilmstripSize`. So a small window makes the
/// sides narrower only for the time being.
@MainActor
@Observable
final class SideWidths {
    /// What the photos and their toolbar need at the least. With the widest sidebar beside the panel at its
    /// normal width, that is what the smallest window leaves them.
    static let smallestPhotos: Double = 419
    private static let step: Double = 20

    /// In points, without the line.
    private(set) var chosen: [WindowSide: Double]
    /// The side that the user changed last. It keeps its width as long as it can, and the other one gives way
    /// first. So the edge under the pointer always follows it.
    private(set) var changedLast: WindowSide
    /// How wide the window is.
    var window: Double = .infinity

    @ObservationIgnored private let defaults: UserDefaults?
    private static let lastKey = "sideChangedLast"

    /// - Parameter defaults: Where the widths are remembered, or nil to keep them in memory.
    init(defaults: UserDefaults?) {
        self.defaults = defaults
        func saved(_ side: WindowSide) -> Double {
            // `as? Double` is nil for anything that isn't a number.
            let width = defaults?.object(forKey: side.key) as? Double
            return width.flatMap { $0.isFinite ? Self.limited($0, for: side) : nil } ?? side.normal
        }
        chosen = [.sidebar: saved(.sidebar), .rightPanel: saved(.rightPanel)]
        changedLast = defaults?.string(forKey: Self.lastKey).flatMap(WindowSide.init) ?? .sidebar
    }

    /// What both sides can have together.
    private var room: Double { window - Self.smallestPhotos - WindowSide.rightPanel.line }

    /// The most that a side can have in this window. The other one keeps its smallest width, also while it is
    /// hidden: the window's toolbar needs that room then.
    func largest(_ side: WindowSide) -> Double {
        max(side.smallest, min(WindowSide.largest, room - side.other.smallest))
    }

    /// - Parameter isAlone: Whether the other side is hidden.
    func drawn(_ side: WindowSide, isAlone: Bool) -> Double {
        let width = min(chosen[side] ?? side.normal, largest(side))
        guard !isAlone, side != changedLast else { return width }
        return max(side.smallest, min(width, room - drawn(side.other, isAlone: true)))
    }

    /// The user made it this wide.
    func choose(_ width: Double, for side: WindowSide) {
        let width = Self.limited(width, for: side)
        chosen[side] = width
        changedLast = side
        defaults?.set(width, forKey: side.key)
        defaults?.set(side.rawValue, forKey: Self.lastKey)
    }

    /// What a double-click on the edge does.
    func reset(_ side: WindowSide) {
        choose(side.normal, for: side)
    }

    // MARK: - Steps

    /// Whether a side can get wider (1) or narrower (-1).
    func canStep(_ step: Int, _ side: WindowSide, isAlone: Bool) -> Bool {
        let drawn = drawn(side, isAlone: isAlone)
        return step > 0 ? drawn < largest(side) : drawn > side.smallest
    }

    /// Goes on from what the user sees, which can be less than what was chosen.
    func step(_ step: Int, _ side: WindowSide, isAlone: Bool) {
        if canStep(step, side, isAlone: isAlone) {
            choose(min(drawn(side, isAlone: isAlone) + Double(step) * Self.step, largest(side)), for: side)
        }
    }

    private static func limited(_ width: Double, for side: WindowSide) -> Double {
        min(max(width.rounded(), side.smallest), WindowSide.largest)
    }
}
