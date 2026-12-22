import Foundation

/// The stable identity of a volume tracked by the catalog
/// (decision 0013 / domain invariant D1).
///
/// - An SMB volume is identified by normalized SMB server + share names,
///   joined as `server/share`. The username is deliberately not a parameter:
///   authentication identity is not volume identity.
/// - A local (non-network) volume is identified by its real volume UUID.
///
/// Mount path, `f_fsid` and `volumeIdentifier` are session data and never
/// appear here. Comparing two identities works because `canonicalKey` is
/// normalized in `CanonicalText`.
public struct VolumeIdentity: Hashable, Sendable {
    public enum Kind: String, CaseIterable, Hashable, Sendable {
        case network
        case local
    }

    public let kind: Kind
    public let canonicalKey: String

    /// The identity as people see it.
    public var displayName: String { canonicalKey }

    /// Creates an SMB identity from server and share names.
    /// Returns nil unless both components are non-empty and contain no `/` or NUL.
    public init?(networkServer server: String, share: String) {
        guard let serverComponent = Self.canonicalComponent(server),
              let shareComponent = Self.canonicalComponent(share) else {
            return nil
        }
        self.kind = .network
        self.canonicalKey = "\(serverComponent)/\(shareComponent)"
    }

    /// Creates a local volume identity from its real volume UUID.
    /// Returns nil unless the string is a valid RFC 4122 UUID; the canonical
    /// key is its lowercase hyphenated form.
    public init?(localUUID: String) {
        guard let uuid = UUID(uuidString: localUUID) else {
            return nil
        }
        self.kind = .local
        self.canonicalKey = uuid.uuidString.lowercased()
    }

    private static let slash: Unicode.Scalar = "/"

    private static func canonicalComponent(_ value: String) -> String? {
        guard !value.isEmpty,
              !value.unicodeScalars.contains(Self.slash),
              !value.utf8.contains(UInt8(0)) else {
            return nil
        }
        return CanonicalText.folded(value)
    }
}
