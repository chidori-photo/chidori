#if DEBUG
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import ChidoriDomain
import ChidoriServices
import ChidoriPersistence
import ChidoriFileSystem
import ChidoriImaging

/// Debug-only synthetic fixtures for SwiftUI previews.
///
/// Everything here is in-memory and synthetic: an ephemeral SQLite catalog,
/// fake ports and generated JPEG thumbnails. Previews never read the real
/// catalog, a mounted volume, the NAS or the user's thumbnail cache/settings.
enum PreviewFixtures {
    enum FolderChoice {
        case photos
        case videos
        case archive
    }

    // MARK: - Environments and models

    /// Creates an in-memory preview model with synthetic folders, items and
    /// preloaded thumbnail states. `hasStarted` is true so the app shell's
    /// startup task is a no-op.
    @MainActor
    static func makeModel(
        selection: FolderChoice = .photos,
        includePartialFolders: Bool = true
    ) -> AppModel {
        let environment = makeEnvironment(includePartialFolders: includePartialFolders)
        let snapshot = (try? environment.getLibrarySnapshot.execute())
            ?? LibrarySnapshot(rootFolder: nil, coverage: nil, volumeStatus: nil)
        let rows = (try? environment.getLibraryFolders.execute()) ?? []
        let selectedID = folderID(for: selection, in: rows) ?? rows.first?.folder.id
        let contents = selectedID.flatMap {
            try? environment.getFolderContentsPage.execute(folderID: $0)
        }
        let model = AppModel(
            openEnvironment: { environment },
            thumbnailCacheSettingsStore: previewSettingsStore()
        )
        model.hasStarted = true
        model.environment = environment
        model.phase = .ready(environment)
        model.libraryState = .ready(snapshot)
        model.currentSnapshot = snapshot
        model.folderRows = rows
        model.selectedFolderID = selectedID
        model.folderContents = contents
        model.folderSnapshotRevision = 1
        if let items = contents?.items {
            model.thumbnailStates = thumbnailStates(for: items)
            model.selectedItemID = items.first(where: { $0.kind == .photo && !$0.isMissing })?.id
        }
        return model
    }

    @MainActor
    static func makeNoRootModel() -> AppModel {
        let environment = makeEnvironment(includePartialFolders: false)
        let model = AppModel(
            openEnvironment: { environment },
            thumbnailCacheSettingsStore: previewSettingsStore()
        )
        model.hasStarted = true
        model.environment = environment
        model.phase = .ready(environment)
        model.libraryState = .noRootFolder
        model.currentSnapshot = nil
        model.folderRows = []
        model.selectedFolderID = nil
        model.folderContents = nil
        return model
    }

    @MainActor
    static func makeStartupFailureModel() -> AppModel {
        let model = AppModel(
            openEnvironment: { throw AppStartupError.catalogOpenFailed },
            thumbnailCacheSettingsStore: previewSettingsStore()
        )
        model.hasStarted = true
        model.phase = .failed(.catalogOpenFailed)
        return model
    }

    @MainActor
    static func makeLibraryFailureModel() -> AppModel {
        let environment = makeEnvironment(includePartialFolders: false)
        let model = AppModel(
            openEnvironment: { environment },
            thumbnailCacheSettingsStore: previewSettingsStore()
        )
        model.hasStarted = true
        model.environment = environment
        model.phase = .ready(environment)
        model.libraryState = .failed(.catalogReadFailed)
        return model
    }

    static func snapshot(includePartialFolders: Bool = true) -> LibrarySnapshot {
        let environment = makeEnvironment(includePartialFolders: includePartialFolders)
        return (try? environment.getLibrarySnapshot.execute())
            ?? LibrarySnapshot(rootFolder: nil, coverage: nil, volumeStatus: nil)
    }

    static func folderRows(includePartialFolders: Bool = true) -> [LibraryFolderRow] {
        let environment = makeEnvironment(includePartialFolders: includePartialFolders)
        return (try? environment.getLibraryFolders.execute()) ?? []
    }

    static func folderContents(
        selection: FolderChoice = .photos,
        includePartialFolders: Bool = true
    ) -> FolderContents? {
        let environment = makeEnvironment(includePartialFolders: includePartialFolders)
        let rows = (try? environment.getLibraryFolders.execute()) ?? []
        guard let id = folderID(for: selection, in: rows) else {
            return nil
        }
        return try? environment.getFolderContentsPage.execute(folderID: id)
    }

    static func folderID(for choice: FolderChoice, in rows: [LibraryFolderRow]) -> Int64? {
        let path: String
        switch choice {
        case .photos: path = "Library/Photos"
        case .videos: path = "Library/Videos"
        case .archive: path = "Library/Archive"
        }
        return rows.first(where: { $0.folder.path.displayPath == path })?.folder.id
    }

    // MARK: - Environment and seeding

    static func makeEnvironment(includePartialFolders: Bool = true) -> AppEnvironment {
        let database = try! CatalogDatabase(path: ":memory:")
        seed(database, includePartialFolders: includePartialFolders)
        let mountResolver = PreviewMountResolver()
        let decoder = PreviewImageDecoder()
        let hasher = PreviewContentHasher()
        let clock = SystemCatalogClock()
        let thumbnailService = ThumbnailService(
            generator: decoder,
            fileStore: PreviewThumbnailFileStore(),
            cacheIndex: PreviewThumbnailCacheIndex(),
            clock: clock,
            budget: try! ThumbnailCacheBudget(
                highWaterBytes: 2 * 1_048_576,
                lowWaterBytes: 1_572_864
            ),
            maxConcurrentGenerations: 2
        )
        let indexer = CatalogIndexer(
            store: database,
            writer: database,
            fileSystem: PreviewFileSystem(),
            decoder: decoder,
            mountResolver: mountResolver,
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
            getFolderContents: GetFolderContents(store: database),
            getFolderContentsPage: GetFolderContentsPage(store: database, pageSize: 512),
            getMediaItems: GetMediaItems(store: database),
            setFolderColorLabel: SetFolderColorLabel(writer: database),
            setMediaItemColorLabels: SetMediaItemColorLabels(writer: database),
            indexer: indexer,
            thumbnailService: thumbnailService,
            thumbnailRequestBuilder: ThumbnailRequestBuilder(
                store: database,
                mountResolver: mountResolver
            )
        )
    }

    private static func seed(_ database: CatalogDatabase, includePartialFolders: Bool) {
        let identity = VolumeIdentity(networkServer: "preview.local", share: "photos")!
        let root = try! database.addRootFolder(
            AddRootFolderCommand(volumeIdentity: identity, rootPath: try! RelativePath("Library"))
        )
        let scope = ChooseIndexScope(store: database, writer: database)
        _ = try! scope.execute(.everything)
        _ = try! database.startNextIndexJob()
        _ = try! database.markFolderIndexed(folderID: root.id)
        _ = try! database.completeActiveIndexJob()

        let photos = try! database.upsertFolder(
            volumeID: root.volumeID,
            parentID: root.id,
            path: try! RelativePath("Library/Photos"),
            indexState: .indexed
        )
        _ = try! database.upsertFolder(
            volumeID: root.volumeID,
            parentID: photos.id,
            path: try! RelativePath("Library/Photos/2024"),
            indexState: .indexed
        )
        _ = try! database.setFolderColorLabel(folderID: photos.id, label: .red)
        if includePartialFolders {
            let videos = try! database.upsertFolder(
                volumeID: root.volumeID,
                parentID: root.id,
                path: try! RelativePath("Library/Videos"),
                indexState: .stale
            )
            _ = try! database.setFolderColorLabel(folderID: videos.id, label: .purple)
            _ = try! database.upsertFolder(
                volumeID: root.volumeID,
                parentID: root.id,
                path: try! RelativePath("Library/Archive"),
                indexState: .notIndexed
            )
        }

        let photoMetadata = try! PhotoMetadata(
            captureDate: 1_700_000_000_000,
            width: 4000,
            height: 3000,
            orientation: .up
        )
        let videoMetadata = try! VideoMetadata(
            captureDate: 1_700_100_000_000,
            width: 1920,
            height: 1080,
            durationMilliseconds: 42_000,
            codec: "h264"
        )
        let drafts: [MediaItemDraft] = [
            try! MediaItemDraft(
                volumeID: root.volumeID,
                folderID: photos.id,
                kind: .photo,
                path: try! RelativePath("Library/Photos/beach.jpg"),
                randomKey: RandomKey(11)!,
                metadata: .photo(photoMetadata),
                fileSize: 420_000,
                modifiedAt: 1_700_000_000_000,
                dateAdded: 1_700_000_001_000
            ),
            try! MediaItemDraft(
                volumeID: root.volumeID,
                folderID: photos.id,
                kind: .photo,
                path: try! RelativePath("Library/Photos/sunset.jpg"),
                randomKey: RandomKey(12)!,
                metadata: .photo(photoMetadata),
                fileSize: 380_000,
                modifiedAt: 1_700_000_100_000,
                dateAdded: 1_700_000_002_000
            ),
            try! MediaItemDraft(
                volumeID: root.volumeID,
                folderID: photos.id,
                kind: .photo,
                path: try! RelativePath("Library/Photos/harbor.jpg"),
                randomKey: RandomKey(13)!,
                metadata: .photo(photoMetadata),
                fileSize: 410_000,
                modifiedAt: 1_700_000_200_000,
                dateAdded: 1_700_000_003_000
            ),
            try! MediaItemDraft(
                volumeID: root.volumeID,
                folderID: photos.id,
                kind: .photo,
                path: try! RelativePath("Library/Photos/forest.jpg"),
                randomKey: RandomKey(14)!,
                metadata: .photo(photoMetadata),
                fileSize: 450_000,
                modifiedAt: 1_700_000_300_000,
                dateAdded: 1_700_000_004_000
            ),
            try! MediaItemDraft(
                volumeID: root.volumeID,
                folderID: photos.id,
                kind: .video,
                path: try! RelativePath("Library/Photos/clip.mkv"),
                randomKey: RandomKey(15)!,
                metadata: .video(videoMetadata),
                fileSize: 8_400_000,
                modifiedAt: 1_700_100_000_000,
                dateAdded: 1_700_100_004_000
            ),
            try! MediaItemDraft(
                volumeID: root.volumeID,
                folderID: photos.id,
                kind: .photo,
                path: try! RelativePath("Library/Photos/missing.jpg"),
                randomKey: RandomKey(16)!,
                metadata: .photo(photoMetadata),
                fileSize: 300_000,
                modifiedAt: 1_700_000_400_000,
                dateAdded: 1_700_000_005_000
            ),
            try! MediaItemDraft(
                volumeID: root.volumeID,
                folderID: photos.id,
                kind: .unsupported,
                path: try! RelativePath("Library/Photos/notes.xyz"),
                randomKey: RandomKey(17)!,
                metadata: .unsupported,
                fileSize: 1_200,
                modifiedAt: 1_700_000_500_000,
                dateAdded: 1_700_000_006_000
            ),
        ]
        try! database.upsertMediaItems(drafts)
        let items = try! database.mediaItems(inFolder: photos.id)
        let byName = Dictionary(uniqueKeysWithValues: items.map { ($0.displayName, $0) })
        if let item = byName["beach.jpg"] {
            _ = try! database.setMediaItemColorLabel(itemID: item.id, label: .red)
        }
        if let item = byName["sunset.jpg"] {
            _ = try! database.setMediaItemColorLabel(itemID: item.id, label: .yellow)
        }
        if let item = byName["harbor.jpg"] {
            _ = try! database.setMediaItemColorLabel(itemID: item.id, label: .green)
        }
        if let item = byName["forest.jpg"] {
            _ = try! database.setMediaItemColorLabel(itemID: item.id, label: .blue)
        }
        if let item = byName["clip.mkv"] {
            _ = try! database.setMediaItemColorLabel(itemID: item.id, label: .purple)
        }
        if let item = byName["missing.jpg"] {
            try! database.markMediaItemsMissing(ids: [item.id])
        }
    }

    // MARK: - Thumbnails

    static func thumbnailStates(for items: [MediaItem]) -> [Int64: ThumbnailState] {
        var states: [Int64: ThumbnailState] = [:]
        for item in items where !item.isMissing && item.kind != .unsupported {
            states[item.id] = .loaded(thumbnailData(seed: item.id))
        }
        return states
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

    static func previewSettingsStore() -> ThumbnailCacheSettingsStore {
        let defaults = UserDefaults(suiteName: "chidori.preview.settings") ?? .standard
        return ThumbnailCacheSettingsStore(defaults: defaults)
    }
}

// MARK: - Preview-only ports

private struct PreviewMountResolver: VolumeMountResolver {
    func mountPath(for volume: Volume) -> String? {
        "/Volumes/Preview"
    }
}

private struct PreviewFolderLocationResolver: FolderLocationResolver {
    func location(forFolderAtPath path: String) throws -> FolderLocation {
        FolderLocation(
            volumeIdentity: VolumeIdentity(networkServer: "preview.local", share: "photos")!,
            relativePath: try RelativePath("Library")
        )
    }
}

private struct PreviewFileSystem: FileSystem {
    func listDirectory(atPath path: String) throws -> [FileEntry] {
        []
    }
}

private struct PreviewContentHasher: ContentHasher {
    func quickFingerprint(atPath path: String) async throws -> ContentFingerprint {
        try ContentFingerprint(
            fileSize: 100,
            sha256: String(repeating: "a", count: 64)
        )
    }
}

private struct PreviewImageDecoder: ImageDecoder, ThumbnailGenerator {
    func photoMetadata(atPath path: String) async throws -> PhotoMetadata {
        try PhotoMetadata(
            captureDate: 1_700_000_000_000,
            width: 4000,
            height: 3000,
            orientation: .up
        )
    }

    func videoMetadata(atPath path: String) async throws -> VideoMetadata {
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

    func entries() throws -> [ThumbnailCacheEntry] {
        lock.lock()
        defer { lock.unlock() }
        return Array(rows.values)
    }

    func totalBytes() throws -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return rows.values.reduce(0) { $0 + $1.fileSize }
    }

    func remove(keys: [ThumbnailKey]) throws {
        lock.lock()
        for key in keys {
            rows.removeValue(forKey: key.hex)
        }
        lock.unlock()
    }
}
#endif
