import Foundation

/// What the messages and the filter row do to the grid.
struct BarsOverGrid: Equatable {
    /// How much they cover at its upper edge.
    var covered = 0.0
    /// How much taller the grid is at its lower edge, because the filmstrip gave way to them in
    /// a low window.
    var gained = 0.0
}

/// How far a view may be scrolled along one axis. The only place that decides it, for the
/// user's scrolling (`ThumbnailClipView`) and for the app's own.
///
/// It is worked out anew each time, because photos and bars come and go. All places are
/// where the clip view begins (`bounds.origin`), and the content begins at 0.
struct ScrollLimits {
    /// What the bars leave of the view.
    struct Room {
        /// How much is covered before the content's start.
        var covered: CGFloat
        /// How long the view is, with what is covered.
        var length: CGFloat
    }

    let contentLength: CGFloat
    /// How much a toolbar covers after the content's end.
    let coveredAfter: CGFloat
    let now: Room
    /// The same when the user scrolled last. Until they scroll again, the photos may stay
    /// where they are, also if bars that came or went would push them away.
    let atPlace: Room

    private func start(_ room: Room) -> CGFloat { -room.covered }

    private func end(_ room: Room) -> CGFloat {
        max(start(room), contentLength - room.length + coveredAfter)
    }

    /// From the start to the end of the content, both next to the bars.
    var normal: ClosedRange<CGFloat> { start(now)...end(now) }

    /// Whether the content may be here, although the user couldn't scroll there now.
    func isHeld(at place: CGFloat) -> Bool {
        // macOS rounds places to whole pixels.
        !normal.contains(place)
            && (start(atPlace) < start(now) && place >= start(atPlace) - 0.5 && place < start(now)
                || end(atPlace) > end(now) && place <= end(atPlace) + 0.5 && place > end(now))
    }

    /// Whether the user could have scrolled here at that time. If not, the photos had to move
    /// since, because too few or too small ones were left to fill the view.
    func wasAllowed(at place: CGFloat) -> Bool {
        place >= start(atPlace) - 0.5 && place <= end(atPlace) + 0.5
    }

    /// Whether the user is at the start of the content: they see the space before it, or saw
    /// it when they scrolled last. Bars that came since cover it, but nobody scrolled away.
    func isAtStart(_ place: CGFloat) -> Bool {
        // Scrolling can end a fraction of a point beside it.
        place <= max(start(now), start(atPlace)) + 0.5
    }

    /// The nearest place to the wanted one to which the app may return: any that the user had,
    /// or else one next to the bars.
    func nearest(to wanted: CGFloat) -> CGFloat {
        isHeld(at: wanted) ? wanted : min(max(wanted, normal.lowerBound), normal.upperBound)
    }

    /// The same if the user scrolls, and the content is at `current`.
    func nearest(to wanted: CGFloat, from current: CGFloat) -> CGFloat {
        let range = range(from: current)
        return min(max(wanted, range.lowerBound), range.upperBound)
    }

    /// How far the user can scroll from here. In a space that a bar has left, they can go back
    /// but not farther out. Beyond that space, they return to its edge: macOS lets the photos
    /// bounce there, and in a taller window its end is farther up.
    func range(from current: CGFloat) -> ClosedRange<CGFloat> {
        let isHeld = isHeld(at: current)
        let lowest = isHeld ? current : max(current, start(atPlace))
        let highest = isHeld ? current : min(current, end(atPlace))
        return min(normal.lowerBound, lowest)...max(normal.upperBound, highest)
    }

    /// What `atPlace` is once the user has scrolled here: the same as now, or with as much as
    /// is still left of the space from before.
    func room(at place: CGFloat) -> Room {
        // While the photos bounce, the space stays as it was.
        let range = range(from: place)
        let place = min(max(place, range.lowerBound), range.upperBound)
        if abs(place - start(now)) > 0.5, isAtStart(place) {
            // Below other bars, or on the way back to the start and not away from it.
            return Room(covered: -place, length: now.length)
        }
        // Above the filmstrip that gave way, or anywhere else.
        return place > end(now) ? Room(covered: now.covered, length: contentLength + coveredAfter - place) : now
    }
}
