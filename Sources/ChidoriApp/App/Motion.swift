import AppKit
import SwiftUI

/// How things move in chidori. Nothing does yet.
@MainActor
enum Motion {
    /// Between the whole photo and 100% in Loupe view, in seconds.
    static let zoom: TimeInterval = 0
    static let easing = UnitCurve.linear
    /// Whether the user turned on Reduce Motion. A function, so that a test can turn it on
    /// or off.
    static var isReduced: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
}
