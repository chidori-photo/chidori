import ChidoriDomain
import ChidoriServices

/// Resolves a selected folder path against macOS mounted volumes.
///
/// Paths are parsed from their Unicode scalars instead of `URL.pathComponents`
/// so the display spelling is preserved exactly (Foundation URL paths can
/// convert NFC to NFD and rewrite `/private/...` aliases).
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
    /// inner volume. Components are compared as whole components under the D4
    /// NFC plus locale-independent case-fold rule, while the relative display
    /// path keeps the selected folder's original scalar spelling.
    static func locate(
        folderPath: String,
        among mountedVolumes: [SystemVolumeMountResolver.MountedVolumeInfo]
    ) throws -> FolderLocation {
        let folderComponents = try scalarComponents(folderPath)

        struct Candidate {
            let mounted: SystemVolumeMountResolver.MountedVolumeInfo
            let components: [String]
        }

        var candidates: [Candidate] = []
        for mounted in mountedVolumes {
            guard let mountComponents = try? scalarComponents(mounted.path) else {
                continue
            }
            guard isPrefix(mountComponents, of: folderComponents) else {
                continue
            }
            candidates.append(Candidate(mounted: mounted, components: mountComponents))
        }

        guard let deepestDepth = candidates.map({ $0.components.count }).max() else {
            throw FolderLocationError.volumeNotMounted
        }
        let deepestGroup = candidates.filter { $0.components.count == deepestDepth }
        guard let deepest = deepestGroup.first(where: {
            SystemVolumeMountResolver.identity(for: $0.mounted) != nil
        }) ?? deepestGroup.first else {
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

    /// Splits an absolute path into raw display components.
    ///
    /// Only `/` separators are recognized; repeated and trailing separators are
    /// collapsed. A path containing NUL or `.`/`..` components is rejected so
    /// resolution never depends on lexical tricks or symlink traversal.
    private static func scalarComponents(_ raw: String) throws -> [String] {
        guard raw.unicodeScalars.first == "/",
              !raw.utf8.contains(UInt8(0)) else {
            throw FolderLocationError.invalidFolderPath
        }
        let components = RelativePath.components(of: raw)
        guard !components.contains("."), !components.contains("..") else {
            throw FolderLocationError.invalidFolderPath
        }
        return components
    }

    private static func isPrefix(_ prefix: [String], of components: [String]) -> Bool {
        prefix.count <= components.count
            && zip(prefix, components).allSatisfy { CanonicalText.folded($0) == CanonicalText.folded($1) }
    }
}
