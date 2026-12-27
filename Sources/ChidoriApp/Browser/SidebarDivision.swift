import AppKit

// Only as much as the tests need to compile. All of it gives wrong answers until the next commit.

enum SidebarShare {
    static let smallest = 0.0

    static func shared(in height: Double, folders: Double, collections: Double) -> Double { -1 }
}

@MainActor
final class SidebarDivision {
    var chosen: Double?
    var available: Double?

    init(defaults: UserDefaults?) {}

    func step(_ step: Int) {}
}

final class PaneEdgeView: NSView {
    var cursor: NSCursor { .arrow }
}

final class PointerAreaView: NSView {}
