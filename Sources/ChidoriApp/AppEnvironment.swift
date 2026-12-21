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
        case .unexpected:
            return "chidori couldn't start. Reopen the app; if it keeps failing, check the local catalog folder."
        }
    }
}

/// Pure location rules for the local catalog on the Mac's SSD.
enum AppCatalogLocation {
    static func databaseURL(in applicationSupportDirectory: URL) -> URL {
        applicationSupportDirectory
    }
}

/// Composition root: the only place that wires concrete adapters to ports.
struct AppEnvironment: Sendable {
    let catalogStore: any CatalogStore
    let addRootFolder: AddRootFolder
    let chooseIndexScope: ChooseIndexScope
    let getIndexCoverage: GetIndexCoverage
    let getVolumeStatus: GetVolumeStatus
    let indexer: CatalogIndexer

    /// Opens the local catalog and wires live adapters; adapters are injectable
    /// so tests can prove the composition without touching real volumes.
    static func open(
        databaseURL: URL,
        fileSystem: any FileSystem = LocalFileSystem(),
        decoder: any ImageDecoder = ChidoriImageDecoder(),
        mountResolver: any VolumeMountResolver = SystemVolumeMountResolver(),
        contentHasher: any ContentHasher = FileContentHasher(),
        clock: any CatalogClock = SystemCatalogClock(),
        randomSeed: UInt64 = 0,
        fileManager: FileManager = .default
    ) throws -> AppEnvironment {
        throw AppStartupError.catalogOpenFailed
    }
}
