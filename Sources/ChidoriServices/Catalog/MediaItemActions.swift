import ChidoriDomain

/// Use case that resolves a cataloged media item and action, or a folder, to an
/// absolute path.
///
/// Looking for the volume and for the file or folder can block while the NAS is stalled. So
/// neither runs on the caller's thread, and the command fails when a time limit
/// passes (decision 0016).
public struct ResolveMediaItemAction: Sendable {
    private let store: any CatalogStore
    private let mountResolver: any VolumeMountResolver
    private let fileProbe: any MediaItemFileProbing
    private let reader: NASReader
    private let lookup: MountPathLookup

    public init(
        store: any CatalogStore,
        mountResolver: any VolumeMountResolver,
        fileProbe: any MediaItemFileProbing
    ) {
        self.init(
            store: store, mountResolver: mountResolver, fileProbe: fileProbe,
            reader: Self.makeReader(), lookup: Self.makeLookup()
        )
    }

    init(
        store: any CatalogStore,
        mountResolver: any VolumeMountResolver,
        fileProbe: any MediaItemFileProbing,
        reader: NASReader,
        lookup: MountPathLookup
    ) {
        self.store = store
        self.mountResolver = mountResolver
        self.fileProbe = fileProbe
        self.reader = reader
        self.lookup = lookup
    }

    /// The reader for the file and folder lookups. It is separate, so that these commands and
    /// thumbnails, indexing or Loupe view never wait for each other.
    ///
    /// The user runs one command at a time. The spare threads let the next one work
    /// while earlier lookups are still stuck.
    static func makeReader(
        after: @escaping MountPathLookup.Timer = MountPathLookup.dispatchTimer
    ) -> NASReader {
        NASReader(maxReads: 1, maxThreads: 4) { after(.seconds(60), $0) }
    }

    /// While no mount path is known, a command waits as long as for any other read
    /// (decision 0016), because the NAS may only be slow.
    static func makeLookup(
        after: @escaping MountPathLookup.Timer = MountPathLookup.dispatchTimer
    ) -> MountPathLookup {
        MountPathLookup(waitWithoutPath: .seconds(60), after: after)
    }

    /// - Throws: `MediaItemActionError`. It is `timedOut` if the NAS doesn't answer,
    ///   because then nobody knows whether the volume or the file is there.
    public func execute(
        itemID: Int64,
        action: MediaItemBrowserAction
    ) async throws -> ResolvedMediaItemAction {
        guard itemID > 0 else {
            throw MediaItemActionError.itemNotFound(itemID)
        }
        let item: MediaItem
        do {
            guard let fetched = try store.mediaItems(ids: [itemID]).first(where: { $0.id == itemID }) else {
                throw MediaItemActionError.itemNotFound(itemID)
            }
            item = fetched
        } catch let error as MediaItemActionError {
            throw error
        } catch {
            throw MediaItemActionError.actionFailed
        }
        guard !item.isMissing else {
            throw MediaItemActionError.itemMissing
        }
        switch action {
        case .revealInFinder:
            break
        case .openVideoExternally:
            guard item.kind == .video else {
                throw MediaItemActionError.unsupportedAction(item.kind)
            }
        }
        let volumeID: Int64
        do {
            guard let folder = try store.folder(id: item.folderID),
                  folder.id == item.folderID,
                  folder.volumeID == item.volumeID else {
                throw MediaItemActionError.actionFailed
            }
            volumeID = folder.volumeID
        } catch {
            throw MediaItemActionError.actionFailed
        }
        let absolutePath = try await find(item.path, onVolume: volumeID, orThrow: .fileNotFound) {
            [fileProbe] in try fileProbe.isPresent(atPath: $0)
        }
        return ResolvedMediaItemAction(
            item: item,
            action: action,
            absolutePath: absolutePath
        )
    }

    /// Finds a folder on the NAS and returns its absolute path.
    /// - Throws: `MediaItemActionError`, as for a media item.
    public func findFolder(id: Int64) async throws -> String {
        let folder: Folder?
        do {
            folder = try store.folder(id: id)
        } catch {
            throw MediaItemActionError.actionFailed
        }
        guard let folder, !folder.isMissing else {
            throw MediaItemActionError.folderNotFound
        }
        return try await find(folder.path, onVolume: folder.volumeID, orThrow: .folderNotFound) {
            [fileProbe] in try fileProbe.isFolderPresent(atPath: $0)
        }
    }

    /// Returns the absolute path of something on a volume, once `isPresent` has found it.
    private func find(
        _ path: RelativePath,
        onVolume volumeID: Int64,
        orThrow notFound: MediaItemActionError,
        isPresent: @escaping @Sendable (String) throws -> Bool
    ) async throws -> String {
        let volume: Volume
        do {
            guard let found = try store.volume(id: volumeID) else {
                throw MediaItemActionError.actionFailed
            }
            volume = found
        } catch {
            throw MediaItemActionError.actionFailed
        }
        let foundPath: String?
        do {
            foundPath = try await lookup.findMountPath(for: volume, using: mountResolver)
        } catch {
            throw MediaItemActionError.timedOut
        }
        guard let mountPath = foundPath else {
            throw MediaItemActionError.volumeUnavailable
        }
        let absolutePath = VolumeMountPath.absolutePath(mountPath: mountPath, relative: path)
        let present: Bool
        do {
            present = try await reader.read { try isPresent(absolutePath) }
        } catch NASReadError.timedOut, FileSystemError.unavailable {
            // During a stall, macOS often ends the call before the time limit. That
            // is `unavailable`.
            throw MediaItemActionError.timedOut
        } catch {
            throw MediaItemActionError.actionFailed
        }
        guard present else {
            throw notFound
        }
        return absolutePath
    }
}
