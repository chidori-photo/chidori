/// Lets long loops stop when nobody needs their result anymore.
///
/// The domain has no concurrency, so it doesn't know what cancels it. The
/// caller passes a function that throws to stop the work; `Task.checkCancellation`
/// is one that fits as it is.
struct CancellationCheck {
    /// How many steps pass between two calls. A step takes well under a
    /// microsecond, so a loop stops within a millisecond or so. Copying and
    /// allocating arrays isn't interrupted, which can take several milliseconds
    /// for millions of items.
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

    /// Sorts IDs from low to high, and can be stopped while doing so.
    mutating func sorted(_ ids: [Int64]) throws -> [Int64] {
        // `sorted` passes on the errors of its closure.
        try ids.sorted { first, second in
            try step()
            return first < second
        }
    }
}
