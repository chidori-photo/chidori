#if DEBUG
import Foundation
import ChidoriDomain
import ChidoriServices
import ChidoriImaging
import ChidoriPersistence

/// The synthetic library, and a model that shows it.
extension PreviewFixtures {
    // MARK: - Models

    /// Creates an in-memory preview model with synthetic folders, items and
    /// preloaded thumbnail states. `hasStarted` is true and scheduled rescans
    /// are disabled, as nothing may run in a preview.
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

    /// Two smart collections, one of them in a collection folder.
    @MainActor
    static func makeCollectionsModel() -> AppModel {
        let model = makeModel()
        if let writer = model.environment?.catalogStore as? any CatalogWriter,
           let trips = try? writer.createCollectionFolder(named: CollectionName("Trips"), inFolder: nil) {
            for (name, label, folderID) in [("Italy", ChidoriDomain.Label.red, trips.id), ("To Print", .blue, nil)] {
                _ = try? writer.createSmartCollection(
                    named: CollectionName(name), rules: RuleTree(.label(label)), inFolder: folderID)
            }
        }
        model.collections.tree = try? model.environment?.smartCollections?.tree()
        return model
    }

    /// More smart collections than fit into the sidebar.
    @MainActor
    static func makeManyCollectionsModel(_ count: Int = 170) -> AppModel {
        let model = makeModel()
        if let writer = model.environment?.catalogStore as? any CatalogWriter {
            for number in 0..<count {
                _ = try? writer.createSmartCollection(
                    named: CollectionName("Trip \(1_001 + number)"), rules: RuleTree(.label(.red)), inFolder: nil)
            }
        }
        model.collections.tree = try? model.environment?.smartCollections?.tree()
        return model
    }

    /// The sheet for a new smart collection, or for one with this rule.
    @MainActor
    static func makeEditor(of rule: CollectionRule?) throws -> CollectionEditor {
        let model = makeCollectionsModel()
        guard let environment = model.environment else {
            throw PreviewFixtureError.missingFolder("Library")
        }
        let context = RuleContext(
            keywords: try environment.photoKeywords.all(), folders: model.folderList.rows.map(\.folder),
            collections: model.collections.tree)
        return CollectionEditor(
            rule == nil ? nil : model.collections.tree?.collections.first, rules: try rule.map(RuleTree.init),
            context: context, today: CaptureDay(containing: 1_704_067_200_000))
    }

    static func ruleOfEveryKind() -> CollectionRule {
        let from2024 = CaptureDateRange(from: 1_704_067_200_000, before: nil).map(CollectionRule.captured)
        return .all([
            .keyword(1, includesNested: true), .not(.noKeyword),
            NumberOfKeywords(3).map { .numberOfKeywords(.atLeast($0)) } ?? .noKeyword, .not(.rejected), RatingFilter.unrated.rule,
            .any([
                .label(.red), .stars(atLeast: .three), .kind(.video),
                PathText("/Winter/").map(CollectionRule.pathContains) ?? .noKeyword,
                .not(from2024 ?? .noKeyword),
            ]),
        ])
    }

    /// The smart collection Italy is open, and Update would change this. Its photos are made up,
    /// because previews can't wait for an ordering session.
    @MainActor
    static func makeOpenCollectionModel(changes: FitChanges? = nil) -> AppModel {
        let model = makeCollectionsModel()
        if let contents = model.folderContents, let italy = model.collections.tree?.collections.first,
           let snapshot = try? MediaIDSnapshot(population: .collection(italy.id), itemIDs: contents.snapshot.itemIDs) {
            model.selectedSource = .collection(italy.id)
            model.folderContents = OpenFolderContents(
                opened: .collection(italy), snapshot: snapshot, allItems: snapshot, filter: MediaFilter(),
                loadedItems: contents.loadedItems, hasPhotosInSubfolders: nil)
        }
        if let changes {
            model.collections.comparison.photosWereCompared(after: 0, changes)
        }
        return model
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
        selection: FolderChoice = .photos,
        loupeDefaults: UserDefaults? = nil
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
            sortPreferenceStore: .ephemeral(),
            loupeDefaults: loupeDefaults
        )
        model.hasStarted = true
        model.environment = environment
        model.phase = .ready(environment)
        model.libraryState = .ready(snapshot)
        model.currentSnapshot = snapshot
        model.folderList = FolderList(rows: rows)
        model.selectedSource = .folder(selectedID)
        model.folderContents = OpenFolderContents(
            folder: contents.folder,
            snapshot: contents.snapshot,
            loadedItems: LoadedMediaItems(contents.items)
        )
        model.folderSnapshotRevision = 1
        for (itemID, state) in thumbnailStates(for: contents.items) {
            model.thumbnails[itemID] = state
        }
        model.selection = MediaSelection(
            contents.items.first(where: { $0.kind == .photo && !$0.isMissing })?.id
        )
        return model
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

    /// The real one, because the made-up thumbnails are real files.
    static let thumbnailDecoder: any ThumbnailDecoder = ImageIOLargePhotoLoader()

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
            reader: NASReader(maxReads: 2)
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
            getFolderContentsPage: GetFolderContentsPage(store: database, pageSize: 512),
            getMediaItems: GetMediaItems(store: database),
            setFolderColorLabel: SetFolderColorLabel(writer: database),
            labelNames: ColorLabelNames(catalog: database, writer: database),
            undoableChanges: UndoableChanges(
                keywords: database, writer: database, eventLog: nil, newlyAnnotated: { _ in }),
            photoKeywords: PhotoKeywords(catalog: database, writer: database),
            filterMediaItems: FilterMediaItems(catalog: database),
            shuffle: ShuffleServices(
                catalog: database, seed: ShuffleSeed(rawValue: 1)),
            resolveMediaItemAction: ResolveMediaItemAction(
                store: database,
                mountResolver: mountResolver,
                fileProbe: PreviewMediaFileProbe()
            ),
            mediaItemActionPerformer: PreviewMediaItemActionPerformer(),
            indexer: indexer,
            thumbnailService: thumbnailService,
            getStatistics: GetStatistics(catalog: database),
            smartCollections: SmartCollections(catalog: database, writer: database),
            thumbnailRequestBuilder: ThumbnailRequestBuilder(
                store: database,
                mountResolver: mountResolver
            ),
            thumbnailDecoding: ThumbnailDecoding(decoder: thumbnailDecoder),
            largePhotos: LargePhotos(
                store: database,
                connectionCheckCatalog: database,
                connection: PreviewVolumeConnection(),
                loader: PreviewLargePhotoLoader(),
                reader: NASReader(maxReads: 1),
                randomSeed: 1
            )
        )
    }

    private static func makeVolumeIdentity() throws -> VolumeIdentity {
        guard let identity = VolumeIdentity(networkServer: "preview.local", share: "photos") else {
            throw PreviewFixtureError.invalidConstant("volume identity")
        }
        return identity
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

        func addFolder(_ path: String, in parentID: Int64, foundBy finder: FolderFinder) throws -> Folder {
            try database.upsertFolder(
                volumeID: root.volumeID,
                parentID: parentID,
                path: try RelativePath(path),
                foundBy: finder
            )
        }
        func addIndexedFolder(_ path: String, in parentID: Int64) throws -> Folder {
            let folder = try addFolder(path, in: parentID, foundBy: .indexJob)
            return try database.markFolderIndexed(folderID: folder.id, checkedAt: 1_700_000_000_000)
        }
        let photos = try addIndexedFolder("Library/Photos", in: root.id)
        _ = try addIndexedFolder("Library/Photos/2024", in: photos.id)
        _ = try database.setFolderColorLabel(folderID: photos.id, label: .red)
        if includePartialFolders {
            // Indexing it stopped halfway.
            let videos = try addFolder("Library/Videos", in: root.id, foundBy: .indexJob)
            _ = try database.markFolderStale(folderID: videos.id)
            _ = try database.setFolderColorLabel(folderID: videos.id, label: .purple)
            _ = try addFolder("Library/Archive", in: root.id, foundBy: .other)
            let oldTrips = try addIndexedFolder("Library/Old Trips", in: root.id)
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
            metadata: PhotoMetadata = photoMetadata,
            fileSize: Int64,
            modifiedAt: Int64,
            dateAdded: Int64
        ) throws -> MediaItemDraft {
            try MediaItemDraft(
                volumeID: root.volumeID,
                folderID: photos.id,
                kind: .photo,
                path: RelativePath("Library/Photos/\(name)"),
                metadata: .photo(metadata),
                fileSize: fileSize,
                modifiedAt: modifiedAt,
                dateAdded: dateAdded
            )
        }
        let drafts: [MediaItemDraft] = [
            try photoDraft(
                name: "beach.jpg",
                fileSize: 420_000,
                modifiedAt: 1_700_000_000_000,
                dateAdded: 1_700_000_001_000
            ),
            try photoDraft(
                name: "sunset.jpg",
                fileSize: 380_000,
                modifiedAt: 1_700_000_100_000,
                dateAdded: 1_700_000_002_000
            ),
            try photoDraft(
                name: "harbor.jpg",
                fileSize: 410_000,
                modifiedAt: 1_700_000_200_000,
                dateAdded: 1_700_000_003_000
            ),
            try photoDraft(
                name: "forest.jpg",
                fileSize: 450_000,
                modifiedAt: 1_700_000_300_000,
                dateAdded: 1_700_000_004_000
            ),
            try MediaItemDraft(
                volumeID: root.volumeID,
                folderID: photos.id,
                kind: .video,
                path: try RelativePath("Library/Photos/clip.mkv"),
                metadata: .video(videoMetadata),
                fileSize: 8_400_000,
                modifiedAt: 1_700_100_000_000,
                dateAdded: 1_700_100_004_000
            ),
            try photoDraft(
                name: "missing.jpg",
                fileSize: 300_000,
                modifiedAt: 1_700_000_400_000,
                dateAdded: 1_700_000_005_000
            ),
            try MediaItemDraft(
                volumeID: root.volumeID,
                folderID: photos.id,
                kind: .unsupported,
                path: try RelativePath("Library/Photos/notes.xyz"),
                metadata: .unsupported,
                fileSize: 1_200,
                modifiedAt: 1_700_000_500_000,
                dateAdded: 1_700_000_006_000
            ),
            // What most real photos are like: other shapes, and many without a date.
            try photoDraft(
                name: "tower.jpg",
                metadata: PhotoMetadata(captureDate: 1_700_000_600_000, width: 3000, height: 4000, orientation: .up),
                fileSize: 430_000,
                modifiedAt: 1_700_000_600_000,
                dateAdded: 1_700_000_007_000
            ),
            try photoDraft(
                name: "valley.jpg",
                metadata: PhotoMetadata(captureDate: 1_700_000_700_000, width: 12_000, height: 3000, orientation: .up),
                fileSize: 900_000,
                modifiedAt: 1_700_000_700_000,
                dateAdded: 1_700_000_008_000
            ),
            try photoDraft(
                name: "wedding.jpg",
                metadata: PhotoMetadata(width: 4000, height: 3000, orientation: .up),
                fileSize: 440_000,
                modifiedAt: 1_700_000_800_000,
                dateAdded: 1_700_000_009_000
            ),
            try photoDraft(
                name: "京都で見た秋の紅葉と古いお寺の写真、二日目の午後に撮ったもの.jpg",
                metadata: PhotoMetadata(width: 4000, height: 3000, orientation: .up),
                fileSize: 460_000,
                modifiedAt: 1_700_000_900_000,
                dateAdded: 1_700_000_010_000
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
                _ = try database.setMediaItemColorLabels([item], label: label)
            }
        }
        let ratings: [(String, Rating)] = [("tower.jpg", .stars(.four)), ("wedding.jpg", .rejected)]
        for (name, rating) in ratings {
            if let item = byName[name] {
                _ = try database.setMediaItemRatings([item], rating: rating)
            }
        }
        let keywords: [(String, String)] = [
            ("beach.jpg", "Italy > Rome, Family"),
            ("sunset.jpg", "Family"),
            ("forest.jpg", "Family"),
        ]
        for (name, typed) in keywords {
            if let item = byName[name] {
                let choices = try KeywordPath.list(in: typed).map { KeywordChoice.new($0, inside: nil) }
                _ = try database.addKeywords(choices, to: [item])
            }
        }
        if let missing = byName["missing.jpg"] {
            try database.markMediaItemsMissing(ids: [missing.id])
        }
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

/// Every photo is a plain gray area.
private struct PreviewLargePhotoLoader: LargePhotoLoader {
    func readFile(atPath path: String, isCanceled: () -> Bool) throws -> ReadPicture {
        ReadPicture(data: Data(), file: nil)
    }

    func decode(_ file: Data, at size: LargePhotoSize) throws(LargePhotoError) -> LargePhoto {
        guard let full = PixelSize(width: 1_600, height: 1_200),
              let photo = LargePhoto(
                  size: full,
                  fullSize: full,
                  pixels: Data(repeating: 150, count: full.width * full.height * LargePhoto.bytesPerPixel)
              ) else {
            throw .damaged
        }
        return photo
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

    func entry(atPath path: String) throws -> FileEntry? {
        guard let kind = try entryKind(atPath: path) else {
            return nil
        }
        return FileEntry(name: String(path.split(separator: "/").last ?? ""), kind: kind)
    }

    func entryKind(atPath path: String) throws -> FileEntryKind? {
        nil
    }

    func openedEntry(atPath path: String, onVolumeAt mountPath: String) throws -> FileEntry? {
        try entry(atPath: path)
    }

    func folderModificationTime(atPath path: String) throws -> Int64? { nil }
}

private struct PreviewContentHasher: ContentHasher {
    func quickFingerprint(atPath path: String, size: Int64, modifiedAt: Int64) throws -> ContentFingerprint {
        try ContentFingerprint(
            fileSize: size,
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

    func videoMetadata(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata {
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
        spec: ThumbnailSpec,
        cancellation: ReadCancellation
    ) throws -> ReadPicture {
        ReadPicture(data: PreviewFixtures.thumbnailData(seed: Int64(path.count)), file: nil)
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
                lastAccess: timestamp,
                isChecked: old.isChecked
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
            rows.removeValue(forKey: key.hex)
        }
    }
}

private struct PreviewMediaFileProbe: MediaItemFileProbing {
    func isPresent(atPath path: String) throws -> Bool {
        true
    }

    func isFolderPresent(atPath path: String) throws -> Bool {
        true
    }
}

/// Preview-only performer: actions never open system windows or launch apps.
@MainActor
private final class PreviewMediaItemActionPerformer: MediaItemActionPerforming {
    func perform(_ target: ResolvedMediaItemAction) async throws {}

    func revealFolder(atPath path: String) async throws {}
}
#endif
