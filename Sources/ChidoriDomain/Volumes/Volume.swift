/// A storage volume tracked by the catalog (decision 0013 / domain invariant D1).
///
/// `id` is the stable catalog-assigned identifier; `identity` is the
/// normalized logical key (SMB server/share or local UUID), never the mount path.
public struct Volume: Hashable, Sendable {
    public let id: Int64
    public let identity: VolumeIdentity

    public init(id: Int64, identity: VolumeIdentity) {
        self.id = id
        self.identity = identity
    }
}
