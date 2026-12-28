import QuartzCore
import SwiftUI

/// How things move in chidori: how long, how they slow down, and whether they move at all.
/// The rules are in DESIGN.md, under "Motion grammar".
///
/// AppKit takes `timingFunction`, SwiftUI `.timingCurve(Motion.easing, duration:)`. Whoever
/// animates something asks `isReduced` first. A SwiftUI view that only shows something else
/// with Reduce Motion can read `accessibilityReduceMotion` from its environment.
@MainActor
enum Motion {
    /// From one zoom level to another in Loupe view, in seconds.
    static let zoom: TimeInterval = 0.18
    /// What appears by itself, such as the progress of a folder that takes a while to open.
    static let appearance: TimeInterval = 0.15
    /// A photo in the grid or the filmstrip that the user waited for.
    static let photo: TimeInterval = 0.1
    /// What comes out from under a toolbar, such as a message, and what goes back there.
    static let arrival: TimeInterval = 0.18
    static let departure: TimeInterval = 0.12
    /// How many times longer than that they take. A test that isn't about them sets 0, and
    /// one that looks at them on their way a large number.
    static var timeScale = (arrival: 1.0, departure: 1.0)

    /// Fast at first and slower toward the end. Both points of the curve are at most 1 high,
    /// so nothing goes too far and bounces back.
    static let easing = UnitCurve.bezier(startControlPoint: start, endControlPoint: end)
    /// The same curve for Core Animation.
    static let timingFunction = CAMediaTimingFunction(
        controlPoints: Float(start.x), Float(start.y), Float(end.x), Float(end.y)
    )
    private static let start = UnitPoint(x: 0.33, y: 1)
    private static let end = UnitPoint(x: 0.68, y: 1)

    /// The animation of what appears by itself, or nil with Reduce Motion: SwiftUI then
    /// shows it at once.
    static var fadeIn: Animation? {
        let duration = appearance * timeScale.arrival
        return isReduced() || duration == 0 ? nil : .timingCurve(easing, duration: duration)
    }

    /// The animation of what comes or goes over the photos. With Reduce Motion, it is for a
    /// fade.
    static func overPhotos(isLeaving: Bool) -> Animation? {
        let duration = isLeaving ? departure * timeScale.departure : arrival * timeScale.arrival
        return duration == 0 ? nil : .timingCurve(easing, duration: duration)
    }

    /// Whether the user turned on Reduce Motion. A function, so that a test can turn it on
    /// or off.
    static var isReduced: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
}
