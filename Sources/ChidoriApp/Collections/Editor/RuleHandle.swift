import AppKit

/// Where the user takes hold of a rule or a group to drag it. No row has one yet.
struct RuleHandle {
    let place: RulePlace
}

/// Something that can be done with a row.
struct RuleAction {
    let title: String
    let isPossible: Bool
    /// The arrow key that does the same with Option, or nil.
    var key: NSEvent.SpecialKey?
    let run: @MainActor () -> Void
}

final class RuleHandleView: NSButton {
    var handle: RuleHandle?
    /// Scrolls on during a drag.
    let scrolling: Timer? = nil

    func makeMenu() -> NSMenu { NSMenu() }
}
