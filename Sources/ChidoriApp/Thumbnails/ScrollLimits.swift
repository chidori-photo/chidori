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
    private var normal: ClosedRange<CGFloat> { start(now)...end(now) }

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

    /// The nearest place to the wanted one that is allowed.
    ///
    /// - Parameter current: Where the content is, if the user scrolls. In a space that a bar
    ///   has left, they can go back but not farther out. The app may return to any place that
    ///   the user had.
    func nearest(to wanted: CGFloat, from current: CGFloat? = nil) -> CGFloat {
        let current = current ?? wanted
        let isHeld = isHeld(at: current)
        let lowest = isHeld ? min(normal.lowerBound, current) : normal.lowerBound
        let highest = isHeld ? max(normal.upperBound, current) : normal.upperBound
        return min(max(wanted, lowest), highest)
    }

    /// What `atPlace` is once the user has scrolled here: the same as now, or with as much as
    /// is still left of the space from before.
    func room(at place: CGFloat) -> Room {
        guard isHeld(at: place) else {
            return now
        }
        // At the start of the content below other bars, or else at its end above the filmstrip.
        return place <= max(start(now), start(atPlace))
            ? Room(covered: -place, length: now.length)
            : Room(covered: now.covered, length: contentLength + coveredAfter - place)
    }
}
