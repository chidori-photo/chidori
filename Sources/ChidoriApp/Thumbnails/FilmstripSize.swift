import Foundation
import Observation

/// How large the filmstrip's thumbnails are. Not built yet: the size never changes.
@MainActor
@Observable
final class FilmstripSize {
    private(set) var chosen = ThumbnailGridMetrics.filmstripSide
    var largest: Double?
    let isDragging = false

    init(defaults: UserDefaults?) {}

    func step(_ step: Int) {}
}
