import Foundation
import ChidoriDomain
import ChidoriServices

/// Resolves a selected folder path against macOS mounted volumes.
///
/// Paths are parsed from their Unicode scalars instead of `URL.pathComponents`
/// so the display spelling is preserved exactly (Foundation URL paths can
/// convert NFC to NFD and rewrite `/private/...` aliases).
public struct SystemFolderLocationResolver: FolderLocationResolver, Sendable {
    private static let caseFoldLocale = Locale(identifier: "en_US_POSIX")
    private static let slash: Unicode.Scalar = "/"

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
        guard raw.unicodeScalars.first == slash,
              !raw.utf8.contains(UInt8(0)) else {
            throw FolderLocationError.invalidFolderPath
        }
        var components: [String] = []
        var current: [Unicode.Scalar] = []
        for scalar in raw.unicodeScalars {
            if scalar == slash {
                if !current.isEmpty {
                    components.append(String(String.UnicodeScalarView(current)))
                    current.removeAll(keepingCapacity: true)
                }
            } else {
                current.append(scalar)
            }
        }
        if !current.isEmpty {
            components.append(String(String.UnicodeScalarView(current)))
        }
        for component in components where component == "." || component == ".." {
            throw FolderLocationError.invalidFolderPath
        }
        return components
    }

    private static func isPrefix(_ prefix: [String], of components: [String]) -> Bool {
        guard prefix.count <= components.count else {
            return false
        }
        for (prefixComponent, component) in zip(prefix, components) {
            if comparisonKey(prefixComponent) != comparisonKey(component) {
                return false
            }
        }
        return true
    }

    private static func comparisonKey(_ component: String) -> String {
        let nfc = component.precomposedStringWithCanonicalMapping
        return nfc
            .folding(options: [.caseInsensitive], locale: caseFoldLocale)
            .precomposedStringWithCanonicalMapping
    }
}
