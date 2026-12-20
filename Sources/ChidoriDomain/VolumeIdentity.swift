// Stub entry point for volume identity; implementation follows the failing tests.

public struct VolumeIdentity: Hashable, Sendable {
    public enum Kind: String, CaseIterable, Hashable, Sendable {
        case network
        case local
    }

    public let kind: Kind
    public let canonicalKey: String

    /// Returns nil until the implementation lands.
    public init?(networkServer server: String, share: String) {
        return nil
    }

    /// Returns nil until the implementation lands.
    public init?(localUUID: String) {
        return nil
    }
}
