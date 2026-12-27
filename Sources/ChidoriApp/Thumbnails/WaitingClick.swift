import AppKit

/// A click that waits until no second one can follow. No click waits yet.
@MainActor
final class WaitingClick: NSObject {
    private(set) var waiting: Task<Void, Never>?
    /// Returns when no second click can follow. A variable, so that a test can decide when that is.
    var secondClickTime: @MainActor () async -> Void = {}
}
