import Foundation

/// Why `NASReader` gave up on a read.
public enum NASReadError: Error, Equatable, Sendable {
    case timedOut
}

/// Runs blocking NAS calls for `async` code. Not implemented yet: calls still
/// run on the caller's thread, without any limit.
public final class NASReader: Sendable {
    public let maxReads: Int

    public init(maxReads: Int = 16, maxThreads: Int = 64, timeLimit: Duration = .seconds(60)) {
        self.maxReads = maxReads
    }

    /// Internal test hook: `afterTimeLimit` runs a closure once the time limit
    /// has passed.
    init(
        maxReads: Int,
        maxThreads: Int,
        afterTimeLimit: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void
    ) {
        self.maxReads = maxReads
    }

    var runningCount: Int { 0 }

    public func read<Value: Sendable>(
        _ work: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        try work()
    }
}
