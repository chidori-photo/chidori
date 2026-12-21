import Foundation
import ChidoriDomain
import ChidoriServices
import ChidoriPersistence
import ChidoriFileSystem
import ChidoriImaging

/// Typed failures while opening the local catalog and app services.
enum AppStartupError: Error, Equatable, Sendable {
    case applicationSupportUnavailable
    case catalogDirectoryUnavailable
    case catalogOpenFailed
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
        case .catalogReadFailed:
            return "Can't read the local catalog. Reopen chidori; if it keeps failing, check the local catalog folder."
        case .unexpected:
            return "chidori couldn't start. Reopen the app; if it keeps failing, check the local catalog folder."
        }
    }
}

/// Location rules for the local catalog on the Mac's SSD.
enum AppCatalogLocation {
    static let directoryName = "Chidori"
    static let databaseFileName = "catalog.sqlite"

    /// Places `catalog.sqlite` inside the Chidori folder under Application Support.
    static func databaseURL(in applicationSupportDirectory: URL) -> URL {
        applicationSupportDirectory
            .appendingPathComponent(directoryName, isDirectory: true)
            .appendingPathComponent(databaseFileName, isDirectory: false)
    }

    /// Resolves the real Application Support directory for the current user.
    static func defaultDatabaseURL(fileManager: FileManager = .default) throws -> URL {
        guard let applicationSupport = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            throw AppStartupError.applicationSupportUnavailable
        }
        return databaseURL(in: applicationSupport)
    }
}

/// Composition root: the only place that wires concrete adapters to ports.
///
/// Views and view models call the use cases and actor services exposed here;
/// they never import GRDB, ImageIO or the filesystem adapter. The database
/// opens on the Mac's local SSD, and all catalog mutations go through the same
/// `CatalogDatabase` instance as both store and writer.
struct AppEnvironment: Sendable {
    let catalogStore: any CatalogStore
    let folderLocationResolver: any FolderLocationResolver
    let addRootFolder: AddRootFolder
    let chooseIndexScope: ChooseIndexScope
    let chooseIndexSubtrees: ChooseIndexSubtrees
    let getIndexCoverage: GetIndexCoverage
    let getVolumeStatus: GetVolumeStatus
    let getLibrarySnapshot: GetLibrarySnapshot
    let getLibraryFolders: GetLibraryFolders
    let getFolderContents: GetFolderContents
    let indexer: CatalogIndexer

    /// Opens the local catalog and wires live adapters; adapters are injectable
    /// so tests can prove the composition without touching real volumes.
    ///
    /// This creates the catalog directory if needed with `FileManager` and
    /// applies schema migrations inside `CatalogDatabase.init`. Do not call
    /// this on the main actor during UI interaction; the app shell invokes it
    /// from a detached task so startup I/O never blocks the window.
    static func open(
        databaseURL: URL,
        fileSystem: any FileSystem = LocalFileSystem(),
        decoder: any ImageDecoder = ChidoriImageDecoder(),
        mountResolver: any VolumeMountResolver = SystemVolumeMountResolver(),
        contentHasher: any ContentHasher = FileContentHasher(),
        clock: any CatalogClock = SystemCatalogClock(),
        folderLocationResolver: any FolderLocationResolver = SystemFolderLocationResolver(),
        randomSeed: UInt64 = UInt64.random(in: UInt64.min...UInt64.max),
        fileManager: FileManager = .default
    ) throws -> AppEnvironment {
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
            database = try CatalogDatabase(path: databaseURL.path)
        } catch {
            throw AppStartupError.catalogOpenFailed
        }

        let indexer = CatalogIndexer(
            store: database,
            writer: database,
            fileSystem: fileSystem,
            decoder: decoder,
            mountResolver: mountResolver,
            contentHasher: contentHasher,
            clock: clock,
            randomSeed: randomSeed
        )
        return AppEnvironment(
            catalogStore: database,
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
            getFolderContents: GetFolderContents(store: database),
            indexer: indexer
        )
    }

    /// Opens the production catalog at the default Application Support path.
    static func openDefault(fileManager: FileManager = .default) throws -> AppEnvironment {
        let databaseURL = try AppCatalogLocation.defaultDatabaseURL(fileManager: fileManager)
        return try open(databaseURL: databaseURL, fileManager: fileManager)
    }
}
