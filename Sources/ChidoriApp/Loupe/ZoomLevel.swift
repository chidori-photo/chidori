import CoreGraphics
import ChidoriServices

/// How large Loupe view shows a photo.
enum ZoomLevel: Int, CaseIterable {
    case fit = 0
    case half = 50
    case full = 100
    case double = 200
    case quadruple = 400
}

/// The levels that one photo has. So far only the two that every photo has.
struct ZoomLevels: Equatable {
    let all: [ZoomLevel] = [.fit, .full]

    init(full: PixelSize, area: CGSize, scale: CGFloat, enlarges: Bool) {}

    /// Those of a photo whose size isn't known yet.
    init() {}

    func shown(for wanted: ZoomLevel) -> ZoomLevel { wanted }

    func other(than shown: ZoomLevel, last: ZoomLevel) -> ZoomLevel { shown == .fit ? .full : .fit }

    func next(after shown: ZoomLevel, step: Int) -> ZoomLevel? { nil }
}
