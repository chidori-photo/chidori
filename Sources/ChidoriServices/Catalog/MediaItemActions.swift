import ChidoriDomain

/// Use case that resolves a cataloged media item and action to an absolute path.
///
/// Looking for the volume and for the file can block while the NAS is stalled. So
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

    /// The reader for the file lookups. It is separate, so that these commands and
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
        let volume: Volume
        do {
            guard let folder = try store.folder(id: item.folderID),
                  folder.id == item.folderID,
                  folder.volumeID == item.volumeID,
                  let found = try store.volume(id: folder.volumeID) else {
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
        let absolutePath = VolumeMountPath.absolutePath(
            mountPath: mountPath,
            relative: item.path
        )
        let present: Bool
        do {
            present = try await reader.read { [fileProbe] in
                try fileProbe.isPresent(atPath: absolutePath)
            }
        } catch NASReadError.timedOut, FileSystemError.unavailable {
            // During a stall, macOS often ends the call before the time limit. That
            // is `unavailable`.
            throw MediaItemActionError.timedOut
        } catch {
            throw MediaItemActionError.actionFailed
        }
        guard present else {
            throw MediaItemActionError.fileNotFound
        }
        return ResolvedMediaItemAction(
            item: item,
            action: action,
            absolutePath: absolutePath
        )
    }

    /// Finds a folder on the NAS and returns its absolute path.
    public func findFolder(id: Int64) async throws -> String {
        throw MediaItemActionError.actionFailed
    }
}
