/// Lets long loops stop when nobody needs their result anymore.
///
/// The domain has no concurrency, so it doesn't know what cancels it. The
/// caller passes a function that throws to stop the work; `Task.checkCancellation`
/// is one that fits as it is.
struct CancellationCheck {
    /// How many steps pass between two calls. A step takes well under a
    /// microsecond, so work stops within milliseconds, but doesn't slow down.
    static let interval = 4_096

    private let check: () throws -> Void
    private var stepsLeft = 0

    /// `@escaping` because the closure is stored and called after `init` returns.
    init(_ check: @escaping () throws -> Void) {
        self.check = check
    }

    /// Call this once per step of a loop.
    mutating func step() throws {
        if stepsLeft == 0 {
            try check()
            stepsLeft = Self.interval
        }
        stepsLeft -= 1
    }
}
