import Foundation
import ChidoriDomain
import ChidoriServices

/// Resolves a selected folder path against macOS mounted volumes.
public struct SystemFolderLocationResolver: FolderLocationResolver, Sendable {
    private let mountedVolumesProvider: @Sendable () -> [SystemVolumeMountResolver.MountedVolumeInfo]

    public init() {
        self.mountedVolumesProvider = { SystemVolumeMountResolver.systemMountedVolumes() }
    }

    init(
        mountedVolumes: @escaping @Sendable () -> [SystemVolumeMountResolver.MountedVolumeInfo]
    ) {
        self.mountedVolumesProvider = mountedVolumes
    }

    public func location(forFolderAtPath path: String) throws -> FolderLocation {
        try Self.locate(
            folderPath: path,
            among: mountedVolumesProvider()
        )
    }

    /// Pure path matching against mounted-volume descriptors.
    ///
    /// The longest matching mount path wins, so nested mounts resolve to the
    /// inner volume. Path components are compared as whole components, not
    /// string prefixes, and the selected folder's display spelling is kept in
    /// `RelativePath.displayPath`.
    static func locate(
        folderPath: String,
        among mountedVolumes: [SystemVolumeMountResolver.MountedVolumeInfo]
    ) throws -> FolderLocation {
        guard folderPath.unicodeScalars.first == "/" else {
            throw FolderLocationError.invalidFolderPath
        }
        let folderComponents = URL(fileURLWithPath: folderPath, isDirectory: true)
            .standardizedFileURL
            .pathComponents

        struct Candidate {
            let mounted: SystemVolumeMountResolver.MountedVolumeInfo
            let components: [String]
        }

        var candidates: [Candidate] = []
        for mounted in mountedVolumes {
            guard mounted.path.unicodeScalars.first == "/" else {
                continue
            }
            let mountComponents = URL(fileURLWithPath: mounted.path, isDirectory: true)
                .standardizedFileURL
                .pathComponents
            guard mountComponents.count <= folderComponents.count,
                  Array(folderComponents.prefix(mountComponents.count)) == mountComponents else {
                continue
            }
            candidates.append(Candidate(mounted: mounted, components: mountComponents))
        }

        guard let deepest = candidates.max(by: { lhs, rhs in
            if lhs.components.count != rhs.components.count {
                return lhs.components.count < rhs.components.count
            }
            return lhs.mounted.path < rhs.mounted.path
        }) else {
            throw FolderLocationError.volumeNotMounted
        }
        guard let identity = SystemVolumeMountResolver.identity(for: deepest.mounted) else {
            throw FolderLocationError.unsupportedVolume
        }
        guard folderComponents.count > deepest.components.count else {
            throw FolderLocationError.volumeRootSelected
        }
        let relativeComponents = Array(folderComponents.dropFirst(deepest.components.count))
        let displayPath = relativeComponents.joined(separator: "/")
        let relativePath: RelativePath
        do {
            relativePath = try RelativePath(displayPath)
        } catch {
            throw FolderLocationError.invalidFolderPath
        }
        return FolderLocation(volumeIdentity: identity, relativePath: relativePath)
    }
}
