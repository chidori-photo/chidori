import ChidoriDomain

/// Typed reasons a selected subtree cannot become an explicit index scope.
public enum IndexSubtreeError: Error, Equatable, Sendable {
    /// No folders were selected.
    case noFoldersSelected
    /// A selected folder belongs to a different volume than the root folder.
    case volumeMismatch
    /// A selected folder is not inside the catalog's root folder.
    case notUnderRoot
}

/// Use case: register one or more chosen subfolders under the single root and
/// queue them as the explicit index scope.
///
/// Each selected path creates any missing ancestor folders inside the root as
/// `notIndexed`; unselected folders stay untouched. The selected folders and
/// their known descendants are then queued through `ChooseIndexScope`.
public struct ChooseIndexSubtrees: Sendable {
    private let store: any CatalogStore
    private let writer: any CatalogWriter

    public init(store: any CatalogStore, writer: any CatalogWriter) {
        self.store = store
        self.writer = writer
    }

    /// Registers the selected folders and applies their explicit scope.
    /// - Throws: `IndexSubtreeError` for empty, cross-volume or outside-root
    ///   selections, `CatalogError.rootFolderNotFound` without a root, the
    ///   writer's typed errors, or `CatalogError.invalidStoredData` when the
    ///   root volume row is missing.
    public func execute(_ locations: [FolderLocation]) throws -> IndexScopePlan {
        guard !locations.isEmpty else {
            throw IndexSubtreeError.noFoldersSelected
        }
        guard let root = try store.rootFolder() else {
            throw CatalogError.rootFolderNotFound
        }
        guard let volume = try store.volume(id: root.volumeID) else {
            throw CatalogError.invalidStoredData
        }

        let rootComponents = Self.scalarComponents(root.path.displayPath)
        // Validate every selection before writing anything so a bad second
        // path cannot leave newly registered folders behind.
        var suffixes: [[String]] = []
        suffixes.reserveCapacity(locations.count)
        for location in locations {
            guard location.volumeIdentity == volume.identity else {
                throw IndexSubtreeError.volumeMismatch
            }
            let locationComponents = Self.scalarComponents(location.relativePath.displayPath)
            guard locationComponents.count >= rootComponents.count else {
                throw IndexSubtreeError.notUnderRoot
            }
            let prefixDisplay = locationComponents.prefix(rootComponents.count)
                .joined(separator: "/")
            guard let prefix = try? RelativePath(prefixDisplay),
                  prefix.canonicalKey == root.path.canonicalKey else {
                throw IndexSubtreeError.notUnderRoot
            }
            suffixes.append(Array(locationComponents.dropFirst(rootComponents.count)))
        }

        // Build the missing ancestor chain using the root's display spelling
        // for the prefix and the selected path's spelling for new descendants.
        var targetIDs = Set<Int64>()
        for suffix in suffixes {
            var components = rootComponents
            var parentID = root.id
            for component in suffix {
                components.append(component)
                let path = try RelativePath(components.joined(separator: "/"))
                let folder = try writer.upsertFolder(
                    volumeID: root.volumeID,
                    parentID: parentID,
                    path: path,
                    indexState: .notIndexed
                )
                parentID = folder.id
            }
            targetIDs.insert(parentID)
        }

        let scope = try IndexScope.folders(Array(targetIDs))
        return try ChooseIndexScope(store: store, writer: writer).execute(scope)
    }

    /// Splits a normalized relative display path on the `/` scalar itself so a
    /// slash followed by a combining mark cannot be merged into one character.
    private static func scalarComponents(_ raw: String) -> [String] {
        var components: [String] = []
        var current = ""
        for scalar in raw.unicodeScalars {
            if scalar == "/" {
                if !current.isEmpty {
                    components.append(current)
                    current = ""
                }
            } else {
                current.unicodeScalars.append(scalar)
            }
        }
        if !current.isEmpty {
            components.append(current)
        }
        return components
    }
}
