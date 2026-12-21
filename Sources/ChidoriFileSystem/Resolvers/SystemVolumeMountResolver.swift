import Foundation
import ChidoriDomain
import ChidoriServices

/// Resolves tracked catalog volumes to their current macOS mount paths.
///
/// Only the logical volume identity is persisted in the catalog (decision
/// 0013). At index time this adapter inspects mounted volumes: network shares
/// match by the server and share name from the SMB remount URL, and local
/// volumes match by volume UUID. Mount paths and interface-specific IPv6 zone
/// identifiers are session data and never become part of the identity.
public struct SystemVolumeMountResolver: VolumeMountResolver, Sendable {
    /// The subset of mounted-volume resource values needed for matching.
    struct MountedVolumeInfo: Sendable {
        let path: String
        let remountURL: URL?
        let uuid: String?
    }

    public init() {}

    public func mountPath(for volume: Volume) -> String? {
        Self.mountPath(for: volume, among: Self.systemMountedVolumes())
    }

    /// Reads current mount points and the resource values used for matching.
    static func systemMountedVolumes() -> [MountedVolumeInfo] {
        let keys: [URLResourceKey] = [.volumeURLForRemountingKey, .volumeUUIDStringKey]
        guard let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) else {
            return []
        }
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else {
                return nil
            }
            return MountedVolumeInfo(
                path: url.path,
                remountURL: values.volumeURLForRemounting,
                uuid: values.volumeUUIDString
            )
        }
    }

    /// The stable identity of one mounted volume, or nil when macOS gives no
    /// supported identity (for example an AFP share or a missing UUID).
    static func identity(for mounted: MountedVolumeInfo) -> VolumeIdentity? {
        if let remountURL = mounted.remountURL,
           let identity = networkIdentity(fromRemountURL: remountURL) {
            return identity
        }
        if let uuid = mounted.uuid {
            return VolumeIdentity(localUUID: uuid)
        }
        return nil
    }

    /// Pure matching step, separated so both network and local branches can be
    /// tested against synthetic mounted-volume descriptors.
    static func mountPath(for volume: Volume, among mountedVolumes: [MountedVolumeInfo]) -> String? {
        for mounted in mountedVolumes {
            let mountedIdentity: VolumeIdentity?
            switch volume.identity.kind {
            case .network:
                if let remountURL = mounted.remountURL {
                    mountedIdentity = networkIdentity(fromRemountURL: remountURL)
                } else {
                    mountedIdentity = nil
                }
            case .local:
                if let uuid = mounted.uuid {
                    mountedIdentity = VolumeIdentity(localUUID: uuid)
                } else {
                    mountedIdentity = nil
                }
            }
            if let mountedIdentity,
               mountedIdentity.canonicalKey == volume.identity.canonicalKey {
                return mounted.path
            }
        }
        return nil
    }

    /// Extracts `server/share` from an SMB mounted volume's remount URL.
    ///
    /// Only `smb` URLs are accepted so an AFP/NFS mount cannot satisfy an SMB
    /// volume identity. IPv6 hosts are unbracketed and have any interface zone
    /// suffix removed because the zone is session data, not server identity.
    static func networkIdentity(fromRemountURL url: URL) -> VolumeIdentity? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "smb",
              let host = normalizedHost(components: components, url: url) else {
            return nil
        }
        let share = firstPathComponent(components.path)
        guard !share.isEmpty else {
            return nil
        }
        return VolumeIdentity(networkServer: host, share: share)
    }

    private static func normalizedHost(components: URLComponents, url: URL) -> String? {
        var host = components.host ?? url.host ?? ""
        if host.hasPrefix("["), let closing = host.firstIndex(of: "]") {
            let start = host.index(after: host.startIndex)
            host = String(host[start..<closing])
        }
        if let percent = host.firstIndex(of: "%") {
            host = String(host[..<percent])
        }
        guard !host.isEmpty else {
            return nil
        }
        return host
    }

    private static func firstPathComponent(_ path: String) -> String {
        var component = ""
        for scalar in path.unicodeScalars {
            if scalar == "/" {
                if !component.isEmpty {
                    break
                }
                continue
            }
            component.unicodeScalars.append(scalar)
        }
        return component
    }
}
