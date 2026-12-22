#if DEBUG
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import ChidoriDomain
import ChidoriServices
import ChidoriPersistence
import ChidoriFileSystem
import ChidoriImaging

/// Failures while constructing synthetic preview fixtures.
enum PreviewFixtureError: Error, CustomStringConvertible {
    case invalidConstant(String)
    case missingFolder(String)

    var description: String {
        switch self {
        case .invalidConstant(let name):
            return "Invalid preview fixture constant: \(name)"
        case .missingFolder(let choice):
            return "Missing preview fixture folder: \(choice)"
        }
    }
}

/// Diagnostic shown instead of a view when a preview fixture cannot be built.
struct PreviewFixtureErrorView: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.callout)
            .foregroundStyle(.red)
            .multilineTextAlignment(.leading)
            .padding(16)
    }
}

/// Debug-only synthetic fixtures for SwiftUI previews.
///
/// Everything here is in-memory and synthetic: an ephemeral SQLite catalog,
/// fake ports, in-memory cache storage and generated JPEG thumbnails. Previews
/// never read the real catalog, a mounted volume, the NAS or the user's
/// thumbnail cache/settings.
enum PreviewFixtures {
    enum FolderChoice: String {
        case photos
        case videos
        case archive
        case emptyFolder
        case missingFolder
    }

    static let backupFolder: FolderLocation? = {
        guard let identity = VolumeIdentity(networkServer: "server", share: "share"),
              let path = try? RelativePath("backups/chidori") else {
            return nil
        }
        return FolderLocation(volumeIdentity: identity, relativePath: path)
    }()

    static let overdueCatalogBackupStatus = CatalogBackupStatus(
        folder: backupFolder,
        lastBackup: Date(timeIntervalSince1970: 1_700_000_000),
        isOverdue: true,
        failure: .notConnected
    )

    // MARK: - Models

    /// Creates an in-memory preview model with synthetic folders, items and
    /// preloaded thumbnail states. `hasStarted` is true and scheduled rescans
    /// are disabled so the app shell's `.task` blocks are no-ops.
    @MainActor
    static func makeModel(
        selection: FolderChoice = .photos,
        includePartialFolders: Bool = true
    ) -> AppModel {
        do {
            return try makeModelThrowing(
                selection: selection,
                includePartialFolders: includePartialFolders
            )
        } catch {
            return makeFailureModel()
        }
    }

    @MainActor
    static func makeModelThrowing(
        selection: FolderChoice = .photos,
        includePartialFolders: Bool = true
    ) throws -> AppModel {
        let environment = try makeEnvironment(includePartialFolders: includePartialFolders)
        return try makeModel(using: environment, selection: selection)
    }

    @MainActor
    static func makeModel(
        using environment: AppEnvironment,
        selection: FolderChoice = .photos
    ) throws -> AppModel {
        let snapshot = try snapshot(of: environment)
        let rows = try environment.getLibraryFolders.execute()
        guard let selectedID = folderID(for: selection, in: rows) else {
            throw PreviewFixtureError.missingFolder(selection.rawValue)
        }
        let contents = try environment.getFolderContentsPage.execute(folderID: selectedID)
        let model = AppModel(
            openEnvironment: { environment },
            scheduledRescansEnabled: false,
            thumbnailCacheSettingsStore: .ephemeral(),
            sortPreferenceStore: .ephemeral()
        )
        model.hasStarted = true
        model.environment = environment
        model.phase = .ready(environment)
        model.libraryState = .ready(snapshot)
        model.currentSnapshot = snapshot
        model.folderList = FolderList(rows: rows)
        model.selectedFolderID = selectedID
        model.folderContents = OpenFolderContents(
            folder: contents.folder,
            snapshot: contents.snapshot,
            loadedItems: LoadedMediaItems(contents.items)
        )
        model.folderSnapshotRevision = 1
        model.thumbnailStates = thumbnailStates(for: contents.items)
        model.selectedItemID = contents.items.first(where: { $0.kind == .photo && !$0.isMissing })?.id
        return model
    }

    @MainActor
    static func makeFailureModel() -> AppModel {
        let model = AppModel(
            openEnvironment: { throw AppStartupError.catalogReadFailed },
            scheduledRescansEnabled: false,
            thumbnailCacheSettingsStore: .ephemeral(),
            sortPreferenceStore: .ephemeral()
        )
        model.hasStarted = true
        model.phase = .failed(.catalogReadFailed)
        model.libraryState = .failed(.catalogReadFailed)
        model.browserError = .loadFailed
        return model
    }

    @MainActor
    static func makeNoRootModel() -> AppModel {
        do {
            let environment = try makeEnvironment(includePartialFolders: false)
            let model = AppModel(
                openEnvironment: { environment },
                scheduledRescansEnabled: false,
                thumbnailCacheSettingsStore: .ephemeral(),
                sortPreferenceStore: .ephemeral()
            )
            model.hasStarted = true
            model.environment = environment
            model.phase = .ready(environment)
            model.libraryState = .noRootFolder
            return model
        } catch {
            return makeFailureModel()
        }
    }

    @MainActor
    static func makeStartupFailureModel() -> AppModel {
        let model = AppModel(
            openEnvironment: { throw AppStartupError.catalogOpenFailed },
            scheduledRescansEnabled: false,
            thumbnailCacheSettingsStore: .ephemeral(),
            sortPreferenceStore: .ephemeral()
        )
        model.hasStarted = true
        model.phase = .failed(.catalogOpenFailed)
        return model
    }

    @MainActor
    static func makeLibraryFailureModel() -> AppModel {
        do {
            let environment = try makeEnvironment(includePartialFolders: false)
            let model = AppModel(
                openEnvironment: { environment },
                scheduledRescansEnabled: false,
                thumbnailCacheSettingsStore: .ephemeral(),
                sortPreferenceStore: .ephemeral()
            )
            model.hasStarted = true
            model.environment = environment
            model.phase = .ready(environment)
            model.libraryState = .failed(.catalogReadFailed)
            return model
        } catch {
            return makeFailureModel()
        }
    }

    @MainActor
    static func makeErrorModel() -> AppModel {
        let model = makeModel()
        model.browserError = .loadFailed
        model.labelError = .failed
        return model
    }

    @MainActor
    static func makeIndexingModel() -> AppModel {
        do {
            let environment = try makeEnvironment(includePartialFolders: true)
            let model = try makeModel(using: environment, selection: .photos)
            guard let contents = model.folderContents,
                  let snapshot = model.currentSnapshot,
                  let root = snapshot.rootFolder,
                  let volumeStatus = snapshot.volumeStatus else {
                throw PreviewFixtureError.missingFolder("Photos")
            }
            let indexingFolder = Folder(
                id: contents.folder.id,
                volumeID: contents.folder.volumeID,
                parentID: contents.folder.parentID,
                path: contents.folder.path,
                indexState: .indexing,
                colorLabel: contents.folder.colorLabel
            )
            model.folderContents = OpenFolderContents(
                folder: indexingFolder,
                snapshot: contents.snapshot,
                loadedItems: contents.loadedItems
            )
            model.folderList = FolderList(rows: model.folderRows.map { row in
                row.folder.id == indexingFolder.id
                    ? LibraryFolderRow(folder: indexingFolder, depth: row.depth)
                    : row
            })
            let coverage = try IndexCoverage(
                rootID: root.id,
                indexedFolderCount: 2,
                indexingFolderCount: 1,
                staleFolderCount: 1,
                notIndexedFolderCount: 1,
                activeJob: IndexJob(
                    id: 1,
                    rootID: root.id,
                    scope: .everything,
                    status: .running
                ),
                chosenFolderCounts: [.indexed: 2, .indexing: 1, .stale: 1, .notIndexed: 1]
            )
            let snapshotWithJob = LibrarySnapshot(
                rootFolder: root,
                coverage: coverage,
                volumeStatus: volumeStatus
            )
            model.currentSnapshot = snapshotWithJob
            model.libraryState = .ready(snapshotWithJob)
            model.isIndexing = true
            model.indexProgress = IndexProgress(
                finishedFolderCount: 2,
                foundFolderCount: 5,
                mediaCount: 8_200
            )
            return model
        } catch {
            return makeFailureModel()
        }
    }

    /// A disconnect interrupted indexing and the volume is already back.
    @MainActor
    static func makeDisconnectedModel() -> AppModel {
        do {
            let environment = try makeEnvironment(includePartialFolders: true)
            let model = try makeModel(using: environment, selection: .photos)
            guard let snapshot = model.currentSnapshot, let root = snapshot.rootFolder else {
                throw PreviewFixtureError.missingFolder("Photos")
            }
            let interrupted = LibrarySnapshot(
                rootFolder: root,
                coverage: try IndexCoverage(
                    rootID: root.id,
                    indexedFolderCount: 2,
                    indexingFolderCount: 0,
                    staleFolderCount: 2,
                    notIndexedFolderCount: 1,
                    activeJob: IndexJob(
                        id: 1,
                        rootID: root.id,
                        scope: .everything,
                        status: .interrupted
                    ),
                    chosenFolderCounts: [.indexed: 2, .stale: 2, .notIndexed: 1]
                ),
                volumeStatus: snapshot.volumeStatus
            )
            model.currentSnapshot = interrupted
            model.libraryState = .ready(interrupted)
            model.indexingError = .volumeDisconnected
            return model
        } catch {
            return makeFailureModel()
        }
    }

    /// The root folder was just added and nothing is indexed.
    @MainActor
    static func makeNotIndexedModel(
        volume: VolumeAvailability = .available,
        job: IndexJobStatus? = nil,
        isAutomatic: Bool = false
    ) -> AppModel {
        do {
            let environment = try makeEnvironment(includePartialFolders: false)
            let model = try makeModel(using: environment, selection: .emptyFolder)
            guard let snapshot = model.currentSnapshot,
                  let root = snapshot.rootFolder,
                  let status = snapshot.volumeStatus,
                  let contents = model.folderContents else {
                throw PreviewFixtureError.missingFolder("Library")
            }
            let folder = Folder(
                id: root.id,
                volumeID: root.volumeID,
                parentID: nil,
                path: root.path,
                indexState: .notIndexed
            )
            let notIndexed = LibrarySnapshot(
                rootFolder: root,
                coverage: try IndexCoverage(
                    rootID: root.id,
                    indexedFolderCount: 0,
                    indexingFolderCount: 0,
                    staleFolderCount: 0,
                    notIndexedFolderCount: 1,
                    activeJob: job.map {
                        IndexJob(
                            id: 1, rootID: root.id, scope: .everything, status: $0,
                            isAutomatic: isAutomatic
                        )
                    },
                    chosenFolderCounts: job == nil ? [:] : [.notIndexed: 1]
                ),
                volumeStatus: VolumeStatus(
                    volumeID: status.volumeID,
                    identity: status.identity,
                    availability: volume
                )
            )
            model.currentSnapshot = notIndexed
            model.libraryState = .ready(notIndexed)
            model.folderList = FolderList(rows: [LibraryFolderRow(folder: folder, depth: 0)])
            model.selectedFolderID = root.id
            model.folderContents = OpenFolderContents(
                folder: folder,
                snapshot: contents.snapshot,
                loadedItems: LoadedMediaItems()
            )
            return model
        } catch {
            return makeFailureModel()
        }
    }

    /// A folder tree with every mark, a color label and a folder that nobody has
    /// looked into.
    @MainActor
    static func makeFolderMarksModel() -> AppModel {
        let model = makeNotIndexedModel()
        do {
            func row(
                _ id: Int64,
                _ path: String,
                in parentID: Int64? = 1,
                _ state: IndexState,
                label: ChidoriDomain.Label? = nil,
                failure: FolderFailure? = nil,
                isMissing: Bool = false
            ) throws -> LibraryFolderRow {
                LibraryFolderRow(
                    folder: Folder(
                        id: id,
                        volumeID: 1,
                        parentID: parentID,
                        path: try RelativePath(path),
                        indexState: state,
                        colorLabel: label,
                        lastCheckedAt: state == .indexed || state == .stale ? 1_700_000_000_000 : nil,
                        failure: failure,
                        isMissing: isMissing,
                        subfoldersKnown: state != .notIndexed
                    ),
                    depth: path.split(separator: "/").count - 1
                )
            }
            model.folderList = FolderList(rows: [
                try row(1, "Library", in: nil, .indexed),
                try row(2, "Library/Archive", .notIndexed),
                try row(3, "Library/Changed", .stale),
                try row(4, "Library/Deleted", .stale, label: .red, isMissing: true),
                try row(5, "Library/Family holidays at the lake 2024", .indexed, label: .green),
                try row(6, "Library/Locked", .notIndexed, failure: .permissionDenied),
                try row(7, "Library/Trips", .indexing),
                try row(8, "Library/Work", .indexed),
                try row(9, "Library/Work/New", in: 8, .notIndexed),
            ])
        } catch {
            return makeFailureModel()
        }
        return model
    }

    /// Indexing finished, but some folders couldn't be read. Some names may also
    /// exist in two spellings.
    @MainActor
    /// With a `failure`, the selected folder is one that couldn't be read.
    static func makeFailedFoldersModel(
        nameConflicts: [NameConflict] = [],
        selection: FolderChoice = .photos,
        failure: FolderFailure? = nil
    ) -> AppModel {
        do {
            let environment = try makeEnvironment(includePartialFolders: true)
            let model = try makeModel(using: environment, selection: selection)
            if let failure, let contents = model.folderContents {
                let folder = contents.folder
                model.folderContents = OpenFolderContents(
                    folder: Folder(
                        id: folder.id,
                        volumeID: folder.volumeID,
                        parentID: folder.parentID,
                        path: folder.path,
                        indexState: folder.indexState,
                        failure: failure
                    ),
                    snapshot: contents.snapshot,
                    loadedItems: contents.loadedItems
                )
            }
            guard let snapshot = model.currentSnapshot, let root = snapshot.rootFolder else {
                throw PreviewFixtureError.missingFolder("Photos")
            }
            let failed = LibrarySnapshot(
                rootFolder: root,
                coverage: try IndexCoverage(
                    rootID: root.id,
                    indexedFolderCount: 3,
                    indexingFolderCount: 0,
                    staleFolderCount: 1,
                    notIndexedFolderCount: 1,
                    activeJob: nil,
                    failedFolders: failedFolders(),
                    nameConflicts: nameConflicts,
                    chosenFolderCounts: [.indexed: 3, .stale: 1]
                ),
                volumeStatus: snapshot.volumeStatus
            )
            model.currentSnapshot = failed
            model.libraryState = .ready(failed)
            return model
        } catch {
            return makeFailureModel()
        }
    }

    static func failedFolders() -> [Folder] {
        let failures: [(String, IndexState, FolderFailure)] = [
            ("Library/Archive", .notIndexed, .permissionDenied),
            ("Library/Videos", .stale, .unreadable),
        ]
        // `try?` turns an error into nil, and `compactMap` leaves nil out.
        return failures.enumerated().compactMap { index, entry in
            guard let path = try? RelativePath(entry.0) else {
                return nil
            }
            return Folder(
                id: Int64(index) + 100,
                volumeID: 1,
                parentID: 1,
                path: path,
                indexState: entry.1,
                failure: entry.2
            )
        }
    }

    /// Previews are built without `await`, so they can't use
    /// `GetLibrarySnapshot`, which looks up the volume in the background.
    private static func snapshot(of environment: AppEnvironment) throws -> LibrarySnapshot {
        let root = try environment.catalogStore.rootFolder()
        return LibrarySnapshot(
            rootFolder: root,
            coverage: try environment.getIndexCoverage.execute(),
            volumeStatus: VolumeStatus(
                volumeID: root?.volumeID ?? 1,
                identity: try makeVolumeIdentity(),
                availability: .available
            )
        )
    }

    static func nameConflicts() -> [NameConflict] {
        let pairs: [(NameConflict.Kind, String, String)] = [
            (.folder, "Library/Photos/Trip", "trip"),
            (.file, "Library/Photos/IMG_0001.JPG", "img_0001.jpg"),
            // The same name with "é" as one character and as "e" plus an accent.
            (.file, "Library/Photos/Caf\u{00E9}.jpg", "Cafe\u{0301}.jpg"),
        ]
        return pairs.compactMap { kind, path, otherName in
            guard let path = try? RelativePath(path) else {
                return nil
            }
            return NameConflict(kind: kind, path: path, otherName: otherName)
        }
    }

    static func snapshot(includePartialFolders: Bool = true) -> LibrarySnapshot {
        do {
            let environment = try makeEnvironment(includePartialFolders: includePartialFolders)
            return try snapshot(of: environment)
        } catch {
            return LibrarySnapshot(rootFolder: nil, coverage: nil, volumeStatus: nil)
        }
    }

    static func folderRows(includePartialFolders: Bool = true) -> [LibraryFolderRow] {
        do {
            let environment = try makeEnvironment(includePartialFolders: includePartialFolders)
            return try environment.getLibraryFolders.execute()
        } catch {
            return []
        }
    }

    static func folderID(for choice: FolderChoice, in rows: [LibraryFolderRow]) -> Int64? {
        let path: String
        switch choice {
        case .photos: path = "Library/Photos"
        case .videos: path = "Library/Videos"
        case .archive: path = "Library/Archive"
        case .emptyFolder: path = "Library/Photos/2024"
        case .missingFolder: path = "Library/Old Trips"
        }
        return rows.first(where: { $0.folder.path.displayPath == path })?.folder.id
    }

    // MARK: - Environment and seeding

    static func makeEnvironment(includePartialFolders: Bool = true) throws -> AppEnvironment {
        let database = try CatalogDatabase(path: ":memory:")
        try seed(database, includePartialFolders: includePartialFolders)
        let mountResolver = PreviewMountResolver()
        let decoder = PreviewImageDecoder()
        let hasher = PreviewContentHasher()
        let clock = SystemCatalogClock()
        let budget = try ThumbnailCacheBudget(
            highWaterBytes: 2 * 1_048_576,
            lowWaterBytes: 1_572_864
        )
        let thumbnailService = ThumbnailService(
            generator: decoder,
            fileStore: PreviewThumbnailFileStore(),
            cacheIndex: PreviewThumbnailCacheIndex(),
            clock: clock,
            budget: budget,
            maxConcurrentGenerations: 2
        )
        let indexer = CatalogIndexer(
            store: database,
            writer: database,
            fileSystem: PreviewFileSystem(),
            decoder: decoder,
            connection: PreviewVolumeConnection(),
            contentHasher: hasher,
            clock: clock,
            randomSeed: 1
        )
        return AppEnvironment(
            catalogStore: database,
            folderLocationResolver: PreviewFolderLocationResolver(),
            addRootFolder: AddRootFolder(store: database, writer: database),
            chooseIndexScope: ChooseIndexScope(store: database, writer: database),
            chooseIndexSubtrees: ChooseIndexSubtrees(store: database, writer: database),
            getIndexCoverage: GetIndexCoverage(store: database),
            getVolumeStatus: GetVolumeStatus(store: database, mountResolver: mountResolver),
            getLibrarySnapshot: GetLibrarySnapshot(store: database, mountResolver: mountResolver),
            getLibraryFolders: GetLibraryFolders(store: database),
            listSubfolders: ListSubfolders(
                store: database,
                writer: database,
                fileSystem: PreviewFileSystem(),
                connection: PreviewVolumeConnection(),
                reader: NASReader(maxReads: 1)
            ),
            getFolderContents: GetFolderContents(store: database),
            getFolderContentsPage: GetFolderContentsPage(store: database, pageSize: 512),
            getMediaItems: GetMediaItems(store: database),
            setFolderColorLabel: SetFolderColorLabel(writer: database),
            setMediaItemColorLabels: SetMediaItemColorLabels(writer: database),
            shuffle: ShuffleServices(catalog: database, writer: database),
            resolveMediaItemAction: ResolveMediaItemAction(
                store: database,
                mountResolver: mountResolver,
                fileProbe: PreviewMediaFileProbe()
            ),
            mediaItemActionPerformer: PreviewMediaItemActionPerformer(),
            indexer: indexer,
            thumbnailService: thumbnailService,
            thumbnailRequestBuilder: ThumbnailRequestBuilder(
                store: database,
                mountResolver: mountResolver
            )
        )
    }

    private static func makeVolumeIdentity() throws -> VolumeIdentity {
        guard let identity = VolumeIdentity(networkServer: "preview.local", share: "photos") else {
            throw PreviewFixtureError.invalidConstant("volume identity")
        }
        return identity
    }

    private static func makeRandomKey(_ value: Int64) throws -> RandomKey {
        guard let key = RandomKey(value) else {
            throw PreviewFixtureError.invalidConstant("random key \(value)")
        }
        return key
    }

    private static func seed(_ database: CatalogDatabase, includePartialFolders: Bool) throws {
        let identity = try makeVolumeIdentity()
        let root = try database.addRootFolder(
            AddRootFolderCommand(
                volumeIdentity: identity,
                rootPath: try RelativePath("Library")
            )
        )
        let scope = ChooseIndexScope(store: database, writer: database)
        _ = try scope.execute(.everything)
        _ = try database.startNextIndexJob()
        _ = try database.markFolderIndexed(folderID: root.id, checkedAt: 1_700_000_000_000)
        _ = try database.completeActiveIndexJob()

        let photos = try database.upsertFolder(
            volumeID: root.volumeID,
            parentID: root.id,
            path: try RelativePath("Library/Photos"),
            indexState: .indexed
        )
        _ = try database.upsertFolder(
            volumeID: root.volumeID,
            parentID: photos.id,
            path: try RelativePath("Library/Photos/2024"),
            indexState: .indexed
        )
        _ = try database.setFolderColorLabel(folderID: photos.id, label: .red)
        if includePartialFolders {
            let videos = try database.upsertFolder(
                volumeID: root.volumeID,
                parentID: root.id,
                path: try RelativePath("Library/Videos"),
                indexState: .stale
            )
            _ = try database.setFolderColorLabel(folderID: videos.id, label: .purple)
            _ = try database.upsertFolder(
                volumeID: root.volumeID,
                parentID: root.id,
                path: try RelativePath("Library/Archive"),
                indexState: .notIndexed
            )
            let oldTrips = try database.upsertFolder(
                volumeID: root.volumeID,
                parentID: root.id,
                path: try RelativePath("Library/Old Trips"),
                indexState: .indexed
            )
            _ = try database.setFolderColorLabel(folderID: oldTrips.id, label: .green)
            _ = try database.markFolderMissing(folderID: oldTrips.id)
        }

        let photoMetadata = try PhotoMetadata(
            captureDate: 1_700_000_000_000,
            width: 4000,
            height: 3000,
            orientation: .up
        )
        let videoMetadata = try VideoMetadata(
            captureDate: 1_700_100_000_000,
            width: 1920,
            height: 1080,
            durationMilliseconds: 42_000,
            codec: "h264"
        )
        func photoDraft(
            name: String,
            randomKey: Int64,
            fileSize: Int64,
            modifiedAt: Int64,
            dateAdded: Int64
        ) throws -> MediaItemDraft {
            try MediaItemDraft(
                volumeID: root.volumeID,
                folderID: photos.id,
                kind: .photo,
                path: RelativePath("Library/Photos/\(name)"),
                randomKey: makeRandomKey(randomKey),
                metadata: .photo(photoMetadata),
                fileSize: fileSize,
                modifiedAt: modifiedAt,
                dateAdded: dateAdded
            )
        }
        let drafts: [MediaItemDraft] = [
            try photoDraft(
                name: "beach.jpg",
                randomKey: 11,
                fileSize: 420_000,
                modifiedAt: 1_700_000_000_000,
                dateAdded: 1_700_000_001_000
            ),
            try photoDraft(
                name: "sunset.jpg",
                randomKey: 12,
                fileSize: 380_000,
                modifiedAt: 1_700_000_100_000,
                dateAdded: 1_700_000_002_000
            ),
            try photoDraft(
                name: "harbor.jpg",
                randomKey: 13,
                fileSize: 410_000,
                modifiedAt: 1_700_000_200_000,
                dateAdded: 1_700_000_003_000
            ),
            try photoDraft(
                name: "forest.jpg",
                randomKey: 14,
                fileSize: 450_000,
                modifiedAt: 1_700_000_300_000,
                dateAdded: 1_700_000_004_000
            ),
            try MediaItemDraft(
                volumeID: root.volumeID,
                folderID: photos.id,
                kind: .video,
                path: try RelativePath("Library/Photos/clip.mkv"),
                randomKey: try makeRandomKey(15),
                metadata: .video(videoMetadata),
                fileSize: 8_400_000,
                modifiedAt: 1_700_100_000_000,
                dateAdded: 1_700_100_004_000
            ),
            try photoDraft(
                name: "missing.jpg",
                randomKey: 16,
                fileSize: 300_000,
                modifiedAt: 1_700_000_400_000,
                dateAdded: 1_700_000_005_000
            ),
            try MediaItemDraft(
                volumeID: root.volumeID,
                folderID: photos.id,
                kind: .unsupported,
                path: try RelativePath("Library/Photos/notes.xyz"),
                randomKey: try makeRandomKey(17),
                metadata: .unsupported,
                fileSize: 1_200,
                modifiedAt: 1_700_000_500_000,
                dateAdded: 1_700_000_006_000
            ),
        ]
        try database.upsertMediaItems(drafts)
        let items = try database.mediaItems(inFolder: photos.id)
        let byName = Dictionary(uniqueKeysWithValues: items.map { ($0.displayName, $0) })
        let labels: [(String, ChidoriDomain.Label)] = [
            ("beach.jpg", .red),
            ("sunset.jpg", .yellow),
            ("harbor.jpg", .green),
            ("forest.jpg", .blue),
            ("clip.mkv", .purple),
        ]
        for (name, label) in labels {
            if let item = byName[name] {
                _ = try database.setMediaItemColorLabel(itemID: item.id, label: label)
            }
        }
        if let missing = byName["missing.jpg"] {
            try database.markMediaItemsMissing(ids: [missing.id])
        }
    }

    // MARK: - Thumbnails and composite previews

    static func thumbnailStates(for items: [MediaItem]) -> [Int64: ThumbnailState] {
        var states: [Int64: ThumbnailState] = [:]
        for item in items where !item.isMissing && item.kind != .unsupported {
            states[item.id] = .loaded(thumbnailData(seed: item.id))
        }
        return states
    }

    static func mixedThumbnailStates(for items: [MediaItem]) -> [Int64: ThumbnailState] {
        var states: [Int64: ThumbnailState] = [:]
        var index = 0
        for item in items where !item.isMissing && item.kind != .unsupported {
            switch index % 3 {
            case 0:
                states[item.id] = .loaded(thumbnailData(seed: item.id))
            case 1:
                states[item.id] = .loading
            default:
                states[item.id] = .unavailable
            }
            index += 1
        }
        return states
    }

    @MainActor
    static func thumbnailGridPreview(
        layout: ThumbnailGridViewLayout,
        thumbnailSize: Double = 160,
        mixedStates: Bool = false
    ) -> AnyView {
        do {
            let environment = try makeEnvironment(includePartialFolders: true)
            let model = try makeModel(using: environment, selection: .photos)
            guard let contents = model.folderContents else {
                throw PreviewFixtureError.missingFolder("Photos")
            }
            if mixedStates {
                model.thumbnailStates = mixedThumbnailStates(
                    for: contents.snapshot.itemIDs.compactMap { contents.loadedItems[$0] }
                )
            }
            let label: String
            let height: CGFloat
            switch layout {
            case .grid:
                label = "Items in Photos"
                height = 460
            case .filmstrip:
                label = "Filmstrip"
                height = 198
            }
            return AnyView(
                ThumbnailGridView(
                    model: model,
                    folderID: contents.folder.id,
                    snapshot: contents.snapshot,
                    snapshotRevision: 1,
                    loadedItems: contents.loadedItems,
                    accessibilityLabel: label,
                    selectedItemID: model.selectedItemID,
                    layout: layout,
                    thumbnailSize: thumbnailSize
                )
                .frame(width: 760, height: height)
            )
        } catch {
            return AnyView(PreviewFixtureErrorView(message: "Preview fixtures failed: \(error)"))
        }
    }

    static func thumbnailData(seed: Int64) -> Data {
        let width = 320
        let height = 240
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return Data()
        }
        let hue = CGFloat((seed * 67) % 360) / 360
        let top = NSColor(calibratedHue: hue, saturation: 0.45, brightness: 0.85, alpha: 1).cgColor
        let bottom = NSColor(
            calibratedHue: (hue + 0.12).truncatingRemainder(dividingBy: 1),
            saturation: 0.65,
            brightness: 0.55,
            alpha: 1
        ).cgColor
        if let gradient = CGGradient(
            colorsSpace: colorSpace,
            colors: [top, bottom] as CFArray,
            locations: [0, 1]
        ) {
            context.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: CGFloat(height)),
                end: CGPoint(x: CGFloat(width), y: 0),
                options: []
            )
        }
        for step in 0..<8 {
            let fraction = CGFloat((step * 31 + Int(seed) * 17) % 100) / 100
            context.setFillColor(
                NSColor(
                    calibratedHue: (hue + fraction * 0.5).truncatingRemainder(dividingBy: 1),
                    saturation: 0.4,
                    brightness: 0.95,
                    alpha: 0.25
                ).cgColor
            )
            let size = CGFloat(40 + ((step * 29 + Int(seed) * 7) % 80))
            let x = CGFloat((step * 41 + Int(seed) * 13) % width)
            let y = CGFloat((step * 37 + Int(seed) * 11) % height)
            context.fillEllipse(in: CGRect(x: x, y: y, width: size, height: size))
        }
        guard let image = context.makeImage() else {
            return Data()
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return Data()
        }
        CGImageDestinationAddImage(
            destination,
            image,
            [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else {
            return Data()
        }
        return data as Data
    }
}

// MARK: - Preview-only ports

private struct PreviewMountResolver: VolumeMountResolver {
    func mountPath(for volume: Volume) -> String? {
        "/Volumes/Preview"
    }
}

private struct PreviewVolumeConnection: VolumeConnection {
    func currentMount(of volume: Volume) -> VolumeMount? {
        VolumeMount(path: "/Volumes/Preview", sessionID: 1)
    }

    func readFirstBytes(atPath path: String) -> UncachedReadResult {
        .succeeded
    }
}

private struct PreviewFolderLocationResolver: FolderLocationResolver {
    func location(forFolderAtPath path: String) throws -> FolderLocation {
        guard let identity = VolumeIdentity(networkServer: "preview.local", share: "photos") else {
            throw PreviewFixtureError.invalidConstant("volume identity")
        }
        return FolderLocation(
            volumeIdentity: identity,
            relativePath: try RelativePath("Library")
        )
    }
}

private struct PreviewFileSystem: FileSystem {
    func listDirectory(atPath path: String) throws -> [FileEntry] {
        []
    }

    func entryKind(atPath path: String) throws -> FileEntryKind? {
        nil
    }
}

private struct PreviewContentHasher: ContentHasher {
    func quickFingerprint(atPath path: String) throws -> ContentFingerprint {
        try ContentFingerprint(
            fileSize: 100,
            sha256: String(repeating: "a", count: 64)
        )
    }
}

private struct PreviewImageDecoder: ImageDecoder, ThumbnailGenerator {
    func photoMetadata(atPath path: String) throws -> PhotoMetadata {
        try PhotoMetadata(
            captureDate: 1_700_000_000_000,
            width: 4000,
            height: 3000,
            orientation: .up
        )
    }

    func videoMetadata(atPath path: String) throws -> VideoMetadata {
        try VideoMetadata(
            captureDate: 1_700_100_000_000,
            width: 1920,
            height: 1080,
            durationMilliseconds: 42_000,
            codec: "h264"
        )
    }

    func thumbnailJPEG(
        atPath path: String,
        kind: MediaKind,
        spec: ThumbnailSpec
    ) async throws -> Data {
        PreviewFixtures.thumbnailData(seed: Int64(path.count))
    }
}

private final class PreviewThumbnailFileStore: ThumbnailFileStore, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Data] = [:]

    func readThumbnail(for key: ThumbnailKey) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return files[key.hex]
    }

    func writeThumbnail(_ data: Data, for key: ThumbnailKey) throws {
        lock.lock()
        files[key.hex] = data
        lock.unlock()
    }

    func removeThumbnail(for key: ThumbnailKey) throws {
        lock.lock()
        files.removeValue(forKey: key.hex)
        lock.unlock()
    }
}

private final class PreviewThumbnailCacheIndex: ThumbnailCacheIndex, @unchecked Sendable {
    private let lock = NSLock()
    private var rows: [String: ThumbnailCacheEntry] = [:]

    func entry(for key: ThumbnailKey) throws -> ThumbnailCacheEntry? {
        lock.lock()
        defer { lock.unlock() }
        return rows[key.hex]
    }

    func upsert(_ entry: ThumbnailCacheEntry) throws {
        lock.lock()
        rows[entry.key.hex] = entry
        lock.unlock()
    }

    func touch(keys: [ThumbnailKey], at timestamp: Int64) throws {
        lock.lock()
        defer { lock.unlock() }
        for key in keys {
            guard let old = rows[key.hex] else { continue }
            rows[key.hex] = try ThumbnailCacheEntry(
                key: old.key,
                itemID: old.itemID,
                spec: old.spec,
                editVersion: old.editVersion,
                fileSize: old.fileSize,
                lastAccess: timestamp
            )
        }
    }

    func oldestEntries(limit: Int) throws -> [ThumbnailCacheEntry] {
        lock.lock()
        defer { lock.unlock() }
        let sorted = rows.values.sorted {
            ($0.lastAccess, $0.key.hex) < ($1.lastAccess, $1.key.hex)
        }
        return Array(sorted.prefix(limit))
    }

    func totalBytes() throws -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return rows.values.reduce(0) { $0 + $1.fileSize }
    }

    func remove(
        keys: [ThumbnailKey],
        deletingFile deleteFile: (ThumbnailKey) throws -> Void
    ) throws {
        lock.lock()
        defer { lock.unlock() }
        for key in keys {
            try deleteFile(key)
        }
        for key in keys {
            rows.removeValue(forKey: key.hex)
        }
    }
}

private struct PreviewMediaFileProbe: MediaItemFileProbing {
    func isPresent(atPath path: String) throws -> Bool {
        true
    }
}

/// Preview-only performer: actions never open system windows or launch apps.
@MainActor
private final class PreviewMediaItemActionPerformer: MediaItemActionPerforming {
    func perform(_ target: ResolvedMediaItemAction) async throws {}
}
#endif
