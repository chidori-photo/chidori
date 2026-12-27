#if DEBUG
import AppKit
import ObjectiveC

/// Shows scroll bars as if System Settings said so, in this test process alone. macOS and
/// the app both ask `NSScroller.preferredScrollerStyle`, so this answers in its place.
///
/// `HostedApp` sets it for as long as its window is open. It counts for scroll views made
/// from then on.
@MainActor
enum PreferredScrollBars {
    nonisolated static let all: [NSScroller.Style] = [.overlay, .legacy]

    /// Nil for what this Mac's System Settings say.
    static var style: NSScroller.Style? {
        didSet {
            // Objective-C lets a program replace a method while it runs. The original comes
            // first, because it is only read from the class when it is used for the first time.
            let original = original
            guard let method, let original else { return }
            method_setImplementation(method, style.flatMap { answers[$0.rawValue] } ?? original)
        }
    }

    private static let method = class_getClassMethod(
        NSScroller.self, #selector(getter: NSScroller.preferredScrollerStyle))
    private static let original = method.map(method_getImplementation)
    private static let answers = Dictionary(uniqueKeysWithValues: all.map { style in
        let answer: @convention(block) (AnyObject) -> Int = { _ in style.rawValue }
        return (style.rawValue, imp_implementationWithBlock(answer))
    })
}
#endif
