import Foundation
import Observation

/// How large the filmstrip's thumbnails are, which makes the strip taller or shorter.
///
/// What the user chose and what fits into the window are kept apart. So a low window or
/// a permanent scroll bar makes the strip shorter only for the time being.
@MainActor
@Observable
final class FilmstripSize {
    /// The size that the user chose, in points.
    private(set) var chosen: Double {
        didSet {
            if chosen != oldValue {
                defaults?.set(chosen, forKey: Self.key)
            }
        }
    }
    /// The largest size that has room now, or nil while no filmstrip is shown.
    var largest: Double?
    /// Whether the user is dragging the edge. Loupe view then waits with loading the
    /// photo for its new size.
    var isDragging: Bool { drag != nil }

    /// What the sizes were when the user pressed the mouse button.
    private struct Drag {
        let drawn: Double
        let chosen: Double
    }

    private var drag: Drag?
    @ObservationIgnored private let defaults: UserDefaults?
    private static let key = "filmstripThumbnailSize"

    /// - Parameter defaults: Where the size is remembered, or nil to keep it in memory.
    init(defaults: UserDefaults?) {
        self.defaults = defaults
        // `as? Double` is nil for anything that isn't a number.
        let saved = defaults?.object(forKey: Self.key) as? Double
        chosen = ThumbnailGridMetrics.clampedFilmstripSide(saved ?? .nan)
    }

    /// The size that is drawn.
    var drawn: Double {
        largest.map(drawn(upTo:)) ?? chosen
    }

    /// The size that is drawn where at most this one has room.
    func drawn(upTo largest: Double) -> Double {
        min(chosen, largest)
    }

    // MARK: - Steps

    /// Whether the strip can get taller (1) or shorter (-1).
    func canStep(_ step: Int) -> Bool {
        guard let largest else {
            return false
        }
        return step > 0 ? drawn < largest : drawn > ThumbnailGridMetrics.minimumFilmstripSide
    }

    /// Makes the strip taller (1) or shorter (-1), starting from what the user sees.
    func step(_ step: Int) {
        if canStep(step) {
            chosen = limited(drawn + Double(step) * ThumbnailGridMetrics.filmstripStep)
        }
    }

    // MARK: - Dragging

    func beginDrag() {
        drag = Drag(drawn: drawn, chosen: chosen)
    }

    /// - Parameter distance: How far above the place where the drag began the pointer is.
    func drag(by distance: Double) {
        guard let drag else {
            return
        }
        let side = limited(drag.drawn + distance)
        // Back where it began, nothing was chosen.
        chosen = side == drag.drawn ? drag.chosen : side
    }

    func endDrag() {
        drag = nil
    }

    /// Only what the user can see can be chosen.
    private func limited(_ side: Double) -> Double {
        min(ThumbnailGridMetrics.clampedFilmstripSide(side), largest ?? .infinity)
    }
}
