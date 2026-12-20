// Stub entry point for the Volume aggregate.

public struct Volume: Hashable, Sendable {
    public let id: Int64
    public let identity: VolumeIdentity

    public init(id: Int64, identity: VolumeIdentity) {
        self.id = id
        self.identity = identity
    }
}
