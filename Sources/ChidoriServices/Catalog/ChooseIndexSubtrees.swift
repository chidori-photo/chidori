import ChidoriDomain

/// Typed reasons a selected subtree cannot become an explicit index scope.
public enum IndexSubtreeError: Error, Equatable, Sendable {
    /// No folders were selected.
    case noFoldersSelected
    /// A selected folder belongs to a different volume than the root folder.
    case volumeMismatch
    /// A selected folder is not inside the catalog's root folder.
    case notUnderRoot
    /// A selected folder is the root folder itself.
    case rootFolderSelected
    /// A selected folder, or one above it, is marked missing. It must be found
    /// again before it can be indexed.
    case folderMissing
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
    ///
    /// All selections are validated and resolved against the existing folder
    /// tree before any write. Where a selected path's ancestor already exists
    /// with different case or normalization spelling, the stored spelling is
    /// reused so repeated selections with case-variant input succeed in any
    /// order.
    /// - Throws: `IndexSubtreeError` for empty, root-only, cross-volume, missing
    ///   or outside-root selections, `CatalogError.rootFolderNotFound` without a
    ///   root, `CatalogError.indexJobAlreadyActive` when a job is already
    ///   active that isn't a queued or paused automatic one, the writer's typed errors, or `CatalogError.invalidStoredData`
    ///   when the root volume row is missing.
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
        // Check this before registering anything: a queued, running or
        // interrupted job of the user's would reject the scope afterwards and leave newly
        // registered folders behind.
        if let active = try store.activeIndexJob(), !active.canBeReplaced {
            throw CatalogError.indexJobAlreadyActive
        }

        let rootComponents = Self.scalarComponents(root.path.displayPath)
        var byCanonical: [String: Folder] = [:]
        for folder in try store.folders() {
            guard byCanonical[folder.path.canonicalKey] == nil else {
                throw CatalogError.invalidStoredData
            }
            byCanonical[folder.path.canonicalKey] = folder
        }

        var plannedPaths: [NewFolderPath] = []
        var plannedByCanonical: [String: RelativePath] = [:]
        var selectedPaths: [RelativePath] = []
        selectedPaths.reserveCapacity(locations.count)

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
            let suffix = Array(locationComponents.dropFirst(rootComponents.count))
            guard !suffix.isEmpty else {
                throw IndexSubtreeError.rootFolderSelected
            }

            var components = rootComponents
            for component in suffix {
                components.append(component)
                let candidate = try RelativePath(components.joined(separator: "/"))
                if let existing = byCanonical[candidate.canonicalKey] {
                    guard !existing.isMissing else {
                        throw IndexSubtreeError.folderMissing
                    }
                    // Reuse the stored spelling for existing ancestors so a
                    // case-variant selection resolves to the same folder row.
                    let storedComponents = Self.scalarComponents(existing.path.displayPath)
                    let parentKey = Self.canonicalKey(of: Array(storedComponents.dropLast()))
                    guard let parent = byCanonical[parentKey], parent.id == existing.parentID else {
                        throw CatalogError.invalidStoredData
                    }
                    components = storedComponents
                } else if let planned = plannedByCanonical[candidate.canonicalKey] {
                    components = Self.scalarComponents(planned.displayPath)
                } else {
                    let parentPath = try RelativePath(components.dropLast().joined(separator: "/"))
                    plannedPaths.append(NewFolderPath(path: candidate, parentPath: parentPath))
                    plannedByCanonical[candidate.canonicalKey] = candidate
                    components = Self.scalarComponents(candidate.displayPath)
                }
            }
            guard let target = try? RelativePath(components.joined(separator: "/")) else {
                throw CatalogError.invalidStoredData
            }
            selectedPaths.append(target)
        }

        // Only now, because an invalid selection should change nothing. See
        // `ChooseIndexScope`.
        _ = try writer.discardAutomaticIndexJob()
        let result = try writer.registerSubtreeFoldersAndQueueScope(
            volumeID: root.volumeID,
            rootID: root.id,
            newFolders: plannedPaths,
            selectedPaths: selectedPaths
        )
        return result.plan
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

    private static func canonicalKey(of components: [String]) -> String {
        guard let path = try? RelativePath(components.joined(separator: "/")) else {
            return ""
        }
        return path.canonicalKey
    }
}
