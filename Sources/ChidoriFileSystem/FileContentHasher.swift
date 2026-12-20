import ChidoriDomain
import ChidoriServices

// Stub adapter; implementation follows failing tests.

/// Quick content fingerprint adapter; reads at most three 64 KiB samples.
public struct FileContentHasher: ContentHasher, Sendable {
    public init() {}

    public func quickFingerprint(atPath path: String) async throws -> ContentFingerprint {
        throw ContentHashingError.notFound
    }
}
