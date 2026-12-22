import ChidoriDomain
import ChidoriServices

/// A decoder and hasher whose reads block until the test releases them, like a
/// read of a stalled NAS. Canceling the calling task doesn't end a blocked read.
///
/// Calls are numbered from 1 in the order they arrive. As an `actor`, it
/// protects its counters without locks, and its methods satisfy the ports'
/// `async` requirements directly.
actor BlockingReads: ImageDecoder, ContentHasher {
    private var callCount = 0
    private var isOpen = false
    // A continuation is a suspended caller, kept here to be resumed later. The
    // value it is resumed with is the error its read throws, or nil to succeed.
    private var blocked: [Int: CheckedContinuation<(any Error)?, Never>] = [:]
    private var arrivals: [Int: CheckedContinuation<Void, Never>] = [:]

    /// Returns once read number `number` has started and is blocked.
    func waitForRead(_ number: Int) async {
        guard callCount < number else {
            return
        }
        await withCheckedContinuation { arrivals[number] = $0 }
    }

    /// Ends one blocked read, which then succeeds or throws `error`.
    func release(_ number: Int, throwing error: (any Error)? = nil) {
        blocked.removeValue(forKey: number)?.resume(returning: error)
    }

    /// Ends every blocked read and stops blocking new ones.
    func open() {
        isOpen = true
        for read in blocked.values {
            read.resume(returning: nil)
        }
        blocked.removeAll()
    }

    private func block() async throws {
        callCount += 1
        guard !isOpen else {
            return
        }
        let number = callCount
        let error = await withCheckedContinuation { continuation in
            blocked[number] = continuation
            arrivals.removeValue(forKey: number)?.resume()
        }
        if let error {
            throw error
        }
    }

    func photoMetadata(atPath path: String) async throws -> PhotoMetadata {
        try await block()
        return try PhotoMetadata(captureDate: 100, width: 100, height: 50, orientation: .up)
    }

    func videoMetadata(atPath path: String) async throws -> VideoMetadata {
        throw ImageDecodingError.unreadable
    }

    func quickFingerprint(atPath path: String) async throws -> ContentFingerprint {
        try await block()
        return try fingerprint("a")
    }
}
