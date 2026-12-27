import CoreGraphics
import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// How large Loupe view shows a photo: whole, or with so many percent of its pixels.
/// At 100%, one pixel of the photo is one pixel of the display.
enum ZoomLevel: Int, CaseIterable {
    case fit = 0
    case half = 50
    case full = 100
    case double = 200
    case quadruple = 400

    /// How many pixels of the display one pixel of the photo gets, each way. Nil for the
    /// whole photo, for which that depends on the room.
    var factor: CGFloat? { self == .fit ? nil : CGFloat(rawValue) / 100 }
}

/// The levels that one photo has in the room there is, and where the keys go from one.
///
/// These are the whole photo and what shows it larger than that. 100% is also there if it is
/// smaller, because Fit enlarges a small photo.
struct ZoomLevels: Equatable {
    /// From the smallest to the largest.
    let all: [ZoomLevel]

    /// - Parameters:
    ///   - full: The size of the whole photo.
    ///   - area: The room for it in points.
    ///   - scale: How many pixels the display has per point.
    ///   - enlarges: Whether a photo that is smaller than the view is enlarged to fit it.
    init(full: PixelSize, area: CGSize, scale: CGFloat, enlarges: Bool) {
        let fitting = LoupeLayout.fittingFactor(full: full, area: area, scale: scale, enlarges: enlarges)
        let side = CGFloat(max(full.width, full.height))
        // The picture for Fit can be a pixel or so larger or smaller than worked out. A level
        // that differs by no more would look the same.
        let rounding = 1.5
        var smaller: [ZoomLevel] = [], larger: [ZoomLevel] = []
        for level in ZoomLevel.allCases {
            guard let factor = level.factor else { continue }
            let difference = (factor - fitting) * side
            if difference > rounding {
                larger.append(level)
            } else if level == .full, difference < -rounding {
                smaller.append(level)
            }
        }
        all = smaller + [.fit] + larger
    }

    /// Those of a photo whose size isn't known yet. It can be zoomed before it is loaded.
    init() {
        all = ZoomLevel.allCases
    }

    /// What is shown when the user has chosen a level: that one, or the whole photo if it
    /// doesn't have it.
    func shown(for wanted: ZoomLevel) -> ZoomLevel {
        all.contains(wanted) ? wanted : .fit
    }

    /// Where Space, Z and a click go.
    ///
    /// - Parameter last: The level used last, on whichever photo.
    func other(than shown: ZoomLevel, last: ZoomLevel) -> ZoomLevel {
        guard shown == .fit else {
            return .fit
        }
        // Without a larger one, only 100% is left: the photo is enlarged to more than all others.
        return all.first { $0.rawValue >= last.rawValue && $0 != .fit } ?? .full
    }

    /// Whether that level makes the photo smaller than it is as a whole.
    func isSmallerThanWhole(_ level: ZoomLevel) -> Bool {
        all.prefix { $0 != .fit }.contains(level)
    }

    /// One level larger (1) or smaller (-1), or nil at the end.
    func next(after shown: ZoomLevel, step: Int) -> ZoomLevel? {
        guard let index = all.firstIndex(of: shown), all.indices.contains(index + step) else {
            return nil
        }
        return all[index + step]
    }
}

/// The zoom of Loupe view apart from the level chosen now, which `LoupeState` has: what the
/// levels of a photo depend on, and the level to go back to.
@MainActor
@Observable
final class LoupeZoom {
    /// The room for the photo as Loupe view has laid it out.
    struct Room: Equatable {
        let area: CGSize
        let scale: CGFloat
    }

    /// The level that the user chose last with a step, other than the whole photo. Where a
    /// photo lacks it and Space shows a larger one, it stays.
    private(set) var lastLevel: ZoomLevel {
        didSet {
            if lastLevel != oldValue {
                defaults?.set(lastLevel.rawValue, forKey: Self.levelKey)
            }
        }
    }
    /// Whether Fit enlarges a photo that is smaller than the view.
    var enlargesSmallPhotos: Bool {
        didSet { defaults?.set(enlargesSmallPhotos, forKey: Self.enlargesKey) }
    }
    /// Nil until Loupe view was open.
    var room: Room?
    /// The photo loaded last, with its real size. The catalog may not know it, or know another
    /// one.
    private var loaded: (item: MediaItem, size: PixelSize)?

    @ObservationIgnored private let defaults: UserDefaults?
    private static let levelKey = "loupeZoomLevel"
    private static let enlargesKey = "enlargesSmallPhotos"

    /// - Parameter defaults: Where these are remembered, or nil to keep them in memory.
    init(defaults: UserDefaults?) {
        self.defaults = defaults
        let saved = (defaults?.object(forKey: Self.levelKey) as? Int).flatMap(ZoomLevel.init)
        lastLevel = saved.flatMap { $0 == .fit ? nil : $0 } ?? .full
        enlargesSmallPhotos = defaults?.object(forKey: Self.enlargesKey) as? Bool ?? true
    }

    /// The levels that a photo has in the room there is.
    func levels(of item: MediaItem) -> ZoomLevels {
        guard let size = size(of: item), let room else {
            return ZoomLevels()
        }
        return ZoomLevels(full: size, area: room.area, scale: room.scale, enlarges: enlargesSmallPhotos)
    }

    func photoWasLoaded(_ item: MediaItem, size: PixelSize) {
        // Every change updates the views that read it, and there is none to tell if the
        // catalog was right.
        if self.size(of: item) != size {
            loaded = (item, size)
        }
    }

    /// The size of the whole photo when upright.
    func size(of item: MediaItem) -> PixelSize? {
        if let loaded, loaded.item.id == item.id, loaded.item.isSameFile(as: item) {
            return loaded.size
        }
        return LoupeLayout.fullSize(of: item)
    }

    /// Remembers a level that the user chose with a step.
    func use(_ level: ZoomLevel) {
        if level != .fit {
            lastLevel = level
        }
    }
}
