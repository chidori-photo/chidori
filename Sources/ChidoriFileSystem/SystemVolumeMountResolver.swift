import Foundation
import ChidoriDomain
import ChidoriServices

/// Resolves tracked catalog volumes to their current macOS mount paths.
///
/// Only the logical volume identity is persisted in the catalog (decision
/// 0013). At index time this adapter inspects mounted volumes: network shares
/// match by the server and share name from the remount URL, and local volumes
/// match by volume UUID.
public struct SystemVolumeMountResolver: VolumeMountResolver, Sendable {
    public init() {}

    public func mountPath(for volume: Volume) -> String? {
        let keys: [URLResourceKey] = [.volumeURLForRemountingKey, .volumeUUIDStringKey]
        guard let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) else {
            return nil
        }
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else {
                continue
            }
            let mountedIdentity: VolumeIdentity?
            switch volume.identity.kind {
            case .network:
                if let remountURL = values.volumeURLForRemounting {
                    mountedIdentity = Self.networkIdentity(fromRemountURL: remountURL)
                } else {
                    mountedIdentity = nil
                }
            case .local:
                if let uuid = values.volumeUUIDString {
                    mountedIdentity = VolumeIdentity(localUUID: uuid)
                } else {
                    mountedIdentity = nil
                }
            }
            if let mountedIdentity,
               mountedIdentity.canonicalKey == volume.identity.canonicalKey {
                return url.path
            }
        }
        return nil
    }

    /// Extracts `server/share` from a mounted volume's remount URL.
    static func networkIdentity(fromRemountURL url: URL) -> VolumeIdentity? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host,
              !host.isEmpty else {
            return nil
        }
        var share = ""
        for scalar in components.path.unicodeScalars {
            if scalar == "/" {
                if !share.isEmpty {
                    break
                }
                continue
            }
            share.unicodeScalars.append(scalar)
        }
        guard !share.isEmpty else {
            return nil
        }
        return VolumeIdentity(networkServer: host, share: share)
    }
}
