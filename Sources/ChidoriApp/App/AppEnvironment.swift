import Foundation
import ChidoriDomain
import ChidoriServices
import ChidoriPersistence
import ChidoriFileSystem
import ChidoriImaging

/// Typed failures while opening the local catalog and app services.
enum AppStartupError: Error, Equatable, Sendable, CaseIterable {
    case applicationSupportUnavailable
    case catalogDirectoryUnavailable
    case catalogOpenFailed
    case catalogDamaged
    /// There was a catalog, and its file is gone.
    case catalogMissing
    /// There was a catalog, and its file has none in it now.
    case catalogEmpty
    /// The file has no catalog in it, and chidori doesn't remember one. That is so after a
    /// first launch that was interrupted, but also if the settings are lost too.
    case catalogNeverFinished
    case catalogHasUnknownChanges
    case catalogReadFailed
    case unexpected

    /// Plain recovery copy produced for the app shell.
    var userMessage: String {
        switch self {
        case .applicationSupportUnavailable:
            return "Can't find the Application Support folder. Check your home folder permissions, then reopen chidori."
        case .catalogDirectoryUnavailable:
            return "Can't create the local catalog folder. Check that you can write to ~/Library/Application Support, then reopen chidori."
        case .catalogOpenFailed:
            return "Can't open the local catalog. Check disk space and folder permissions, then reopen chidori."
        case .catalogDamaged:
            return "The catalog is damaged."
        case .catalogMissing:
            return "The catalog is missing. Your labels and keywords are only in it and in its backups. Nothing was changed."
        case .catalogEmpty:
            return "The file of the catalog is empty, so your labels and keywords aren't in it. Nothing was changed."
        case .catalogNeverFinished:
            return "The file of the catalog is empty, and chidori doesn't remember one on this Mac. Its first launch was probably interrupted. Nothing was changed. If you have used chidori before, restore a backup. Otherwise start with an empty catalog."
        case .catalogHasUnknownChanges:
            return "This catalog has changes that this version of chidori doesn't know. A newer version probably made them. The catalog wasn't changed. Open it with the newer version."
        case .catalogReadFailed:
            return "Can't read the local catalog. Reopen chidori; if it keeps failing, check the local catalog folder."
        case .unexpected:
            return "chidori couldn't start. Reopen the app; if it keeps failing, check the local catalog folder."
        }
    }

    /// Whether a backup can help, because the catalog is gone or can't be used.
    var offersRestoring: Bool {
        switch self {
        case .catalogOpenFailed, .catalogDamaged, .catalogReadFailed, .catalogMissing, .catalogEmpty,
            .catalogNeverFinished: true
        // The catalog in the last of them is fine, but only for a newer version.
        case .applicationSupportUnavailable, .catalogDirectoryUnavailable, .unexpected, .catalogHasUnknownChanges: false
        }
    }

    /// Whether the user can start with a new catalog, because there is none to lose.
    var offersStartingAnew: Bool { isCatalogGone || self == .catalogNeverFinished }

    /// Whether there was a catalog, and only a backup can bring back what was in it.
    var isCatalogGone: Bool { self == .catalogMissing || self == .catalogEmpty }
}

/// Location rules for the local catalog on the Mac's SSD.
enum AppCatalogLocation {
    static let databaseFileName = "catalog.sqlite"

    /// Places `catalog.sqlite` inside the build's own folder under Application Support.
    static func databaseURL(in applicationSupportDirectory: URL, build: AppBuild) -> URL {
        applicationSupportDirectory
            .appendingPathComponent(build.directoryName, isDirectory: true)
            .appendingPathComponent(databaseFileName, isDirectory: false)
    }

    /// Resolves the current user's Application Support directory.
    static func defaultDatabaseURL(
        build: AppBuild,
        fileManager: FileManager = .default
    ) throws -> URL {
        guard let applicationSupport = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            throw AppStartupError.applicationSupportUnavailable
        }
        return databaseURL(in: applicationSupport, build: build)
    }

    /// The folder with the event log, which is the one with the catalog. So each build has its own.
    static func defaultEventLogDirectoryURL(build: AppBuild, fileManager: FileManager) throws -> URL {
        try defaultDatabaseURL(build: build, fileManager: fileManager).deletingLastPathComponent()
    }
}

/// Location rules for the disposable thumbnail cache.
enum AppCacheLocation {
    static func cacheDirectoryURL(in cachesDirectory: URL, build: AppBuild) -> URL {
        cachesDirectory.appendingPathComponent(build.directoryName, isDirectory: true)
    }

    static func cacheIndexURL(in cacheDirectory: URL) -> URL {
        cacheDirectory.appendingPathComponent(SelfRepairingThumbnailCacheIndex.fileName, isDirectory: false)
    }

    /// Nil if `fileManager` names no folder for caches.
    ///
    /// chidori deletes files in this folder. So the caller has to say whose it is: with a
    /// default, a test that forgets to would work on the real cache.
    static func defaultCacheDirectoryURL(build: AppBuild, fileManager: FileManager) -> URL? {
        fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first.map {
            cacheDirectoryURL(in: $0, build: build)
        }
    }
}

/// The places on this Mac that backups of the catalog use. Both are deleted from: what a backup left
/// behind in the folder for temporary files, and old copies in iCloud Drive.
///
/// So whoever opens a catalog with backups has to name them, as for the cache. They come as a pair,
/// because then there can't be backups of which one place is the real one by mistake.
struct CatalogBackupStores: Sendable {
    let files: any BackupFileStore
    let iCloud: any ICloudCopyStore

    /// The real ones. Only the start of the app names them (`AppModel.init(eventLog:)`).
    static var ofThisMac: CatalogBackupStores {
        CatalogBackupStores(
            files: SystemBackupFileStore(),
            // Found like this, a test gets one in its temporary home (docs/CI.md, "A home folder for each run").
            iCloud: SystemICloudCopyStore(
                drive: FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)))
    }
}

/// Composition root: the only place that wires concrete adapters to ports.
///
/// Views and view models call the use cases and actor services exposed here;
/// they never import GRDB, ImageIO or the filesystem adapter. The database
/// opens on the Mac's local SSD, and all catalog mutations go through the same
/// `CatalogDatabase` instance as both store and writer.
struct AppEnvironment: Sendable {
    var catalogStore: any CatalogStore & MoveMatchingCatalog
    /// Tells this catalog's file from another one that takes its place, such as a restored backup:
    /// each new file has a number of its own (`CatalogCopier.catalogFileID`). Nil in previews.
    var catalogFileID: UInt64?
    let folderLocationResolver: any FolderLocationResolver
    let addRootFolder: AddRootFolder
    let chooseIndexScope: ChooseIndexScope
    let chooseIndexSubtrees: ChooseIndexSubtrees
    let getIndexCoverage: GetIndexCoverage
    var getVolumeStatus: GetVolumeStatus
    var getLibrarySnapshot: GetLibrarySnapshot
    var getLibraryFolders: GetLibraryFolders
    let listSubfolders: ListSubfolders
    var getFolderContentsPage: GetFolderContentsPage
    var getMediaItems: GetMediaItems
    /// Nil only in tests that make an environment of their own.
    var labelNames: ColorLabelNames?
    /// Every change to photos, keywords, labels of folders and smart collections goes through this one, which
    /// lasts as long as the app (`AppModel.makeChange`).
    var undoableChanges: UndoableChanges
    /// For reading. `undoableChanges` changes them.
    var photoKeywords: PhotoKeywords
    var filterMediaItems: FilterMediaItems
    /// This and the other `var`s can be replaced in a copy, for tests.
    var shuffle: ShuffleServices
    var resolveMediaItemAction: ResolveMediaItemAction
    var mediaItemActionPerformer: any MediaItemActionPerforming
    let indexer: CatalogIndexer
    /// The clock the indexer saves times with.
    var clock: any CatalogClock = SystemCatalogClock()
    let thumbnailService: ThumbnailService
    /// False if the cache can't be used, so that every thumbnail is made again.
    var keepsThumbnails = true
    /// Tests wait for its end. Nil in previews and without a cache.
    var thumbnailCleanup: UncountedThumbnailCleanup?
    /// Counts for the folder tree. Nil in previews, which have made-up numbers.
    var countPhotosInFolders: CountPhotosInFolders?
    /// The same for the Keyword List.
    var countPhotosOfKeywords: CountPhotosOfKeywords?
    /// The same for the list of collections.
    var countPhotosOfCollections: CountPhotosOfCollections?
    /// What the Statistics window shows. Nil in previews and tests that make their report themselves.
    var getStatistics: GetStatistics? = nil
    /// Nil in previews.
    var checkMoveReadiness: CheckMoveReadiness?
    /// Nil in previews.
    var findLosingCollections: FindLosingCollections? = nil
    /// Nil only in tests that make an environment of their own.
    var smartCollections: SmartCollections?
    let thumbnailRequestBuilder: ThumbnailRequestBuilder
    let thumbnailDecoding: ThumbnailDecoding
    /// Loads the photos for Loupe view.
    var largePhotos: LargePhotos
    /// Frees large photos when memory runs short. Nothing calls it, but it works
    /// only as long as something holds it. Nil in previews.
    var memoryPressureObserver: (any Sendable)?
    /// Calls a function whenever memory runs short, for as long as something holds the
    /// object it returns. `AppModel` frees thumbnails with it. Nil in previews.
    var observeMemoryPressure: (@Sendable (@escaping @Sendable () -> Void) -> any Sendable)?
    /// Reports that volumes were mounted or unmounted. Nil in previews.
    var volumeMonitor: (any VolumeMonitor)?
    /// Connects the share of a network volume. Nil in previews.
    var volumeMounter: (any VolumeMounter)?
    /// Tells macOS that chidori is at work. Nil in previews.
    var workActivity: (any WorkActivity)?
    /// Nil in a development build, which never backs up its catalog. A `var`, so
    /// that tests can replace it in a copy.
    var catalogBackups: CatalogBackups?

    /// Opens the local catalog and wires live adapters; adapters are injectable
    /// so tests can prove the composition without touching real volumes.
    ///
    /// This creates the catalog directory if needed with `FileManager` and
    /// applies schema migrations inside `CatalogDatabase.init`. Do not call
    /// this on the main actor during UI interaction; the app shell invokes it
    /// from a detached task so startup I/O never blocks the window.
    ///
    /// Work in the background makes way for what the user waits for, so `indexingReader` needs
    /// the same `userWaits`.
    ///
    /// Without `backupStores`, the catalog isn't backed up. With them, this never makes a new catalog
    /// where there was one. Only `startAnew` does.
    static func open(
        databaseURL: URL,
        fileSystem: any FileSystem = LocalFileSystem(),
        decoder: any ImageDecoder = ChidoriImageDecoder(),
        mountResolver: any VolumeMountResolver = SystemVolumeMountResolver(),
        connection: (any VolumeConnection)? = nil,
        volumeMonitor: any VolumeMonitor = SystemVolumeMonitor(),
        volumeMounter: any VolumeMounter = SystemVolumeMounter(),
        workActivity: any WorkActivity = SystemWorkActivity(),
        contentHasher: any ContentHasher = FileContentHasher(),
        userWaits: UserWaits = UserWaits(),
        indexingReader: NASReader? = nil,
        slowFolderStore: any SlowFolderStore = EphemeralSlowFolderStore(),
        waitingFolderStore: any WaitingFolderStore = EphemeralWaitingFolderStore(),
        folderTreeReader: NASReader = AppEnvironment.makeFolderTreeReader(),
        clock: any CatalogClock = SystemCatalogClock(),
        folderLocationResolver: any FolderLocationResolver = SystemFolderLocationResolver(),
        randomSeed: UInt64 = UInt64.random(in: UInt64.min...UInt64.max),
        thumbnailGenerator: any ThumbnailGenerator = ChidoriImageDecoder(),
        thumbnailReader: NASReader = ThumbnailService.makeReader(),
        thumbnailDecoder: any ThumbnailDecoder = ImageIOLargePhotoLoader(),
        thumbnailCacheDirectoryURL cacheDirectory: URL?,
        thumbnailBudget: ThumbnailCacheBudget? = nil,
        thumbnailCacheSettingsStore: ThumbnailCacheSettingsStore = .ephemeral(),
        shuffleSeed: ShuffleSeed = .random(),
        thumbnailSpec: ThumbnailSpec = .current,
        thumbnailAccessBatchSize: Int = 32,
        largePhotoLoader: any LargePhotoLoader = ImageIOLargePhotoLoader(),
        largePhotoReader: NASReader = AppEnvironment.makeLargePhotoReader(),
        observeMemoryPressure: @escaping @Sendable (@escaping @Sendable () -> Void) -> any Sendable = {
            MemoryPressureObserver(onPressure: $0)
        },
        folderPageSize: Int = 512,
        mediaItemFileProbe: any MediaItemFileProbing = LocalMediaItemFileProbe(),
        mediaItemActionPerformer: any MediaItemActionPerforming = SystemMediaItemActionPerformer(),
        backupStores: CatalogBackupStores? = nil,
        catalogBackupSettings: any CatalogBackupSettingsStore = EphemeralCatalogBackupSettingsStore(),
        eventLog: EventLog? = nil,
        fileManager: FileManager = .default,
        willUpgradeCatalog: () -> Void = {}
    ) throws -> AppEnvironment {
        // First, because this must not leave anything behind.
        if backupStores != nil {
            try refuseLostCatalog(at: databaseURL, wasThere: catalogBackupSettings.rememberCatalog)
        }
        let directory = databaseURL.deletingLastPathComponent()
        do {
            try fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
        } catch {
            throw AppStartupError.catalogDirectoryUnavailable
        }

        let database: CatalogDatabase
        do {
            database = try CatalogDatabase(
                path: databaseURL.path, clock: clock,
                willUpgrade: willUpgradeCatalog,
                noteWork: { catalogBackupSettings.noteWork(onPhotos: $0, at: clock.now) })
        } catch CatalogError.unknownMigrations {
            throw AppStartupError.catalogHasUnknownChanges
        } catch {
            throw damaged(error) ?? .catalogOpenFailed
        }

        let connection = connection ?? SystemVolumeConnection(mountResolver: mountResolver)
        // Create the service with the saved limit. Starting with the
        // default could remove thumbnails that a larger limit allows.
        let budget = try thumbnailBudget ?? thumbnailCacheSettingsStore.load().makeBudget()
        let thumbnailCache = OpenedThumbnailCache.open(in: cacheDirectory)
        let thumbnailService = ThumbnailService(
            generator: thumbnailGenerator,
            fileSystem: fileSystem,
            fileStore: thumbnailCache.fileStore,
            cacheIndex: thumbnailCache.index,
            clock: clock,
            budget: budget,
            spec: thumbnailSpec,
            reader: thumbnailReader,
            userWaits: userWaits,
            accessBatchSize: thumbnailAccessBatchSize
        )
        let largePhotos = LargePhotos(
            store: database,
            connectionCheckCatalog: database,
            connection: connection,
            loader: largePhotoLoader,
            fileSystem: fileSystem,
            reader: largePhotoReader,
            userWaits: userWaits,
            randomSeed: randomSeed
        )
        let indexer = CatalogIndexer(
            store: database,
            writer: database,
            fileSystem: fileSystem,
            decoder: decoder,
            connection: connection,
            contentHasher: contentHasher,
            clock: clock,
            randomSeed: randomSeed,
            reader: indexingReader ?? makeIndexingReader(makingWayFor: userWaits),
            slowFolderStore: slowFolderStore,
            waitingFolderStore: waitingFolderStore,
            eventLog: eventLog,
            forgetPictures: { item in
                await thumbnailService.forgetThumbnail(of: item)
                await largePhotos.forget(item)
            }
        )
        return AppEnvironment(
            catalogStore: database,
            catalogFileID: database.catalogFileID,
            folderLocationResolver: folderLocationResolver,
            addRootFolder: AddRootFolder(store: database, writer: database),
            chooseIndexScope: ChooseIndexScope(store: database, writer: database),
            chooseIndexSubtrees: ChooseIndexSubtrees(store: database, writer: database),
            getIndexCoverage: GetIndexCoverage(store: database),
            getVolumeStatus: GetVolumeStatus(store: database, mountResolver: mountResolver),
            getLibrarySnapshot: GetLibrarySnapshot(
                store: database,
                mountResolver: mountResolver
            ),
            getLibraryFolders: GetLibraryFolders(store: database),
            listSubfolders: ListSubfolders(
                store: database,
                writer: database,
                fileSystem: fileSystem,
                connection: connection,
                reader: folderTreeReader
            ),
            getFolderContentsPage: GetFolderContentsPage(store: database, pageSize: folderPageSize),
            getMediaItems: GetMediaItems(store: database),
            labelNames: ColorLabelNames(catalog: database, writer: database),
            undoableChanges: UndoableChanges(
                keywords: database, writer: database, eventLog: eventLog,
                // Only with a fingerprint do labels and keywords follow a photo that moves. A
                // task of its own, so that no change waits for the indexer.
                newlyAnnotated: { itemIDs in
                    Task { await indexer.readFingerprints(ofItems: itemIDs) }
                }
            ),
            photoKeywords: PhotoKeywords(catalog: database, writer: database),
            filterMediaItems: FilterMediaItems(catalog: database),
            shuffle: ShuffleServices(catalog: database, seed: shuffleSeed),
            resolveMediaItemAction: ResolveMediaItemAction(
                store: database,
                mountResolver: mountResolver,
                fileProbe: mediaItemFileProbe
            ),
            mediaItemActionPerformer: mediaItemActionPerformer,
            indexer: indexer,
            clock: clock,
            thumbnailService: thumbnailService,
            keepsThumbnails: thumbnailCache.cleanup != nil,
            thumbnailCleanup: thumbnailCache.cleanup,
            countPhotosInFolders: CountPhotosInFolders(catalog: database),
            countPhotosOfKeywords: CountPhotosOfKeywords(catalog: database),
            countPhotosOfCollections: CountPhotosOfCollections(catalog: database),
            getStatistics: GetStatistics(catalog: database),
            checkMoveReadiness: CheckMoveReadiness(catalog: database, indexer: indexer, clock: clock),
            findLosingCollections: FindLosingCollections(catalog: database),
            smartCollections: SmartCollections(catalog: database, writer: database),
            thumbnailRequestBuilder: ThumbnailRequestBuilder(
                store: database,
                mountResolver: mountResolver
            ),
            thumbnailDecoding: ThumbnailDecoding(decoder: thumbnailDecoder),
            largePhotos: largePhotos,
            // `weak`, because macOS lets go of this closure some time after the
            // observer is gone. The catalog would stay open until then.
            memoryPressureObserver: observeMemoryPressure { [weak largePhotos] in
                Task { await largePhotos?.freeMemory() }
            },
            observeMemoryPressure: observeMemoryPressure,
            volumeMonitor: volumeMonitor,
            volumeMounter: volumeMounter,
            workActivity: workActivity,
            catalogBackups: backupStores.map {
                makeCatalogBackups(
                    of: database, in: $0, connection: connection, settings: catalogBackupSettings, clock: clock,
                    userWaits: userWaits, eventLog: eventLog, randomSeed: randomSeed)
            }
        )
    }

    /// Makes a new catalog where one is missing or empty, because the user wants that. What is
    /// left of the earlier one is set aside.
    static func startAnew(at databaseURL: URL, clock: any CatalogClock = SystemCatalogClock()) throws {
        do {
            try CatalogDatabase.startAnew(atPath: databaseURL.path, clock: clock)
        } catch {
            // The user can have restored a damaged backup meanwhile.
            throw damaged(error) ?? .catalogOpenFailed
        }
    }

    /// Refuses to go on if the catalog's file is empty, or missing although there was one, or
    /// if it can't be looked at (decision 0014).
    private static func refuseLostCatalog(at url: URL, wasThere: Bool) throws {
        let state: CatalogFileState
        do {
            state = try CatalogDatabase.stateOfFile(atPath: url.path)
        } catch {
            // Opening it could make a new catalog of an empty file.
            throw damaged(error) ?? .catalogReadFailed
        }
        switch state {
        case .missing(let hasLog) where hasLog || wasThere:
            throw AppStartupError.catalogMissing
        // Never a new start on its own, because the settings can be lost as well.
        case .empty:
            throw wasThere ? AppStartupError.catalogEmpty : .catalogNeverFinished
        case .missing, .catalog:
            break
        }
    }

    private static func damaged(_ error: any Error) -> AppStartupError? {
        CatalogDatabase.meansDamage(error) ? .catalogDamaged : nil
    }

    /// - Parameters:
    ///   - catalog: Nil if it couldn't be opened. Then this only finds the backups.
    ///   - userWaits: What the backups make way for, or nil without a catalog.
    static func makeCatalogBackups(
        of catalog: CatalogDatabase?,
        in stores: CatalogBackupStores,
        isDamaged: Bool = false,
        connection: any VolumeConnection = SystemVolumeConnection(mountResolver: SystemVolumeMountResolver()),
        settings: any CatalogBackupSettingsStore,
        clock: any CatalogClock = SystemCatalogClock(),
        userWaits: UserWaits? = nil,
        eventLog: EventLog? = nil,
        randomSeed: UInt64 = UInt64.random(in: UInt64.min...UInt64.max)
    ) -> CatalogBackups {
        CatalogBackups(
            store: catalog,
            copier: catalog,
            files: stores.files,
            iCloud: stores.iCloud,
            connection: connection,
            settings: settings,
            clock: clock,
            isCatalogDamaged: isDamaged,
            reader: CatalogBackups.makeReader(makingWayFor: userWaits),
            eventLog: eventLog,
            randomSeed: randomSeed
        )
    }

    /// The reader for index jobs, checks for changes and fingerprints.
    ///
    /// They make way for what the user waits for by `userWaits`, and not by a low priority: as
    /// `.utility`, each trip to the NAS takes several times as long, also while nothing else happens
    /// (docs/benchmarks/fingerprint-reads.md).
    static func makeIndexingReader(makingWayFor userWaits: UserWaits) -> NASReader {
        NASReader(makesWayFor: userWaits)
    }

    /// The reader for folders that the user expands in the tree.
    ///
    /// A share of its own means that expanding never waits for indexing, which
    /// can keep all 16 of its reads busy. Only four at once leave the NAS free
    /// for thumbnails, and still let the user go on while one is slow.
    static func makeFolderTreeReader() -> NASReader {
        NASReader(maxReads: 4, maxThreads: 16)
    }

    /// The reader for Loupe view, which waits for one photo at a time.
    ///
    /// A share of its own means that neither indexing nor a stalled thumbnail holds
    /// up a large photo. The spare threads let the next photo start while reads of
    /// earlier ones are still blocked. There are few, so that holding an arrow key
    /// can't pile up reads: once all are blocked, only the newest photo waits.
    static func makeLargePhotoReader() -> NASReader {
        NASReader(maxReads: 1, maxThreads: 4)
    }

    /// The number of the newest catalog change this build knows, for the About
    /// window. It comes from the migrations and doesn't open a catalog.
    static var catalogNumber: Int { CatalogDatabase.catalogNumber }

    /// Opens the catalog and thumbnail cache that belong to this kind of build.
    /// Only the release backs up its catalog, and never opens without `backupStores`: it would say
    /// nothing, and the user would count on backups that aren't made.
    static func openDefault(
        build: AppBuild = .current,
        thumbnailCacheSettingsStore: ThumbnailCacheSettingsStore,
        slowFolderStore: any SlowFolderStore = EphemeralSlowFolderStore(),
        waitingFolderStore: any WaitingFolderStore = EphemeralWaitingFolderStore(),
        catalogBackupSettings: any CatalogBackupSettingsStore = EphemeralCatalogBackupSettingsStore(),
        backupStores: CatalogBackupStores?,
        eventLog: EventLog? = nil,
        fileManager: FileManager,
        willUpgradeCatalog: () -> Void = {}
    ) throws -> AppEnvironment {
        if build.backsUpCatalog, backupStores == nil {
            throw AppStartupError.unexpected
        }
        return try open(
            databaseURL: AppCatalogLocation.defaultDatabaseURL(build: build, fileManager: fileManager),
            slowFolderStore: slowFolderStore,
            waitingFolderStore: waitingFolderStore,
            thumbnailCacheDirectoryURL: AppCacheLocation.defaultCacheDirectoryURL(
                build: build,
                fileManager: fileManager
            ),
            thumbnailCacheSettingsStore: thumbnailCacheSettingsStore,
            backupStores: build.backsUpCatalog ? backupStores : nil,
            catalogBackupSettings: catalogBackupSettings,
            eventLog: eventLog,
            fileManager: fileManager,
            willUpgradeCatalog: willUpgradeCatalog
        )
    }
}
