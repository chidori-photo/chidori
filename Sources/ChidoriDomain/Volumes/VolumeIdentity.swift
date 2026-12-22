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
/// appear here. Two identities are equal if they have the same `kind` and
/// `canonicalKey`, which is normalized in `CanonicalText`.
public struct VolumeIdentity: Hashable, Sendable {
    public enum Kind: String, CaseIterable, Hashable, Sendable {
        case network
        case local
    }

    public let kind: Kind
    public let canonicalKey: String

    /// The identity for showing it to the user: `server/share` in the spelling it
    /// was created with. The catalog stores only `canonicalKey`, so an identity
    /// from there has no other spelling.
    public let displayName: String

    // Written out, because Swift's own versions would compare the spelling too.
    public static func == (lhs: VolumeIdentity, rhs: VolumeIdentity) -> Bool {
        lhs.kind == rhs.kind && lhs.canonicalKey == rhs.canonicalKey
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(kind)
        hasher.combine(canonicalKey)
    }

    /// Creates an SMB identity from server and share names.
    /// Returns nil unless both components are non-empty and contain no `/` or NUL.
    public init?(networkServer server: String, share: String) {
        guard let serverComponent = Self.canonicalComponent(server),
              let shareComponent = Self.canonicalComponent(share) else {
            return nil
        }
        self.kind = .network
        self.canonicalKey = "\(serverComponent)/\(shareComponent)"
        self.displayName = "\(server)/\(share)"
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
        self.displayName = canonicalKey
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
