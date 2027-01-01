// Scenarios: features/browsing/loupe-view.feature, features/indexing/metadata-readers.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// A library with one real video that is stored lying on its side, 640 by 480 pixels, with a note
/// to turn it. It is red with a yellow square in the middle, so a stretched picture shows. The
/// adapters that read it are the app's own.
private struct VideoLibrary {
    let directory: URL
    let environment: AppEnvironment

    init(turnedBy degrees: Int) async throws {
        directory = try makeTemporaryDirectory()
        let library = directory.appendingPathComponent("Photos")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let lying = directory.appendingPathComponent("lying.mp4").path
        try await runFFmpeg([
            "-f", "lavfi", "-i", "color=c=red:size=640x480:rate=5:duration=0.4",
            "-vf", "drawbox=x=220:y=140:w=200:h=200:color=yellow:t=fill", "-c:v", "mpeg4", "-q:v", "2", lying,
        ])
        try await runFFmpeg([
            "-display_rotation", "\(degrees)", "-i", lying, "-c", "copy", library.appendingPathComponent("clip.mp4").path,
        ])
        environment = try AppEnvironment.open(
            databaseURL: directory.appendingPathComponent("catalog.sqlite"),
            thumbnailCacheDirectoryURL: directory.appendingPathComponent("Thumbnails"))
        let location = try environment.folderLocationResolver.location(forFolderAtPath: library.path)
        _ = try environment.addRootFolder.execute(
            AddRootFolderCommand(volumeIdentity: location.volumeIdentity, rootPath: location.relativePath))
        try await index()
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Index Folder, or Reindex Folder if it was indexed before.
    func index() async throws {
        let root = try #require(try environment.catalogStore.rootFolder())
        _ = try environment.chooseIndexScope.execute(.folders([root.id]))
        _ = try await environment.indexer.runNextJob()
    }

    func video() throws -> MediaItem {
        let root = try #require(try environment.catalogStore.rootFolder())
        return try #require(try environment.catalogStore.mediaItems(inFolder: root.id).first)
    }

    func thumbnail(of video: MediaItem) async throws -> ThumbnailState {
        let request = try await environment.thumbnailRequestBuilder.makeRequest(for: video)
        let jpeg = try await environment.thumbnailService.requestThumbnail(for: request).data
        return .loaded(try #require(DecodedThumbnail(try PreviewFixtures.thumbnailDecoder.decodeThumbnail(jpeg))))
    }
}

private extension CellPicture.Pixel {
    var isYellow: Bool { red > 180 && green > 180 && blue < 120 }
    var isRed: Bool { red > 180 && green < 100 && blue < 100 }
}

/// Loupe view with this video, as it is drawn in a window.
@MainActor
private func loupePicture(of video: MediaItem, _ thumbnail: ThumbnailState) async throws -> CellPicture {
    let model = try makeLoupeModel(NumberedPhotoLoader())
    let open = try #require(model.folderContents)
    let folder = try #require(open.folder)
    let contents = OpenFolderContents(
        folder: folder,
        snapshot: try MediaIDSnapshot(folderID: folder.id, itemIDs: [video.id]),
        loadedItems: LoadedMediaItems([video]))
    model.thumbnails[video.id] = thumbnail
    model.folderContents = contents
    model.selectItem(video.id)
    model.loupe = LoupeState()
    let size = NSSize(width: 600, height: 400)
    let window = PretendWindow(
        contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    // Loupe view alone, because only the window server can draw a window with glass.
    let host = NSHostingView(rootView: LoupeView(model: model, contents: contents)
        .frame(width: size.width, height: size.height)
        .background(Color(nsColor: .windowBackgroundColor)))
    window.contentView = host
    for _ in 0..<5 {
        window.layoutIfNeeded()
        await waitUntilMainThreadIsIdle()
    }
    let bitmap = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    bitmap.size = size
    host.cacheDisplay(in: host.bounds, to: bitmap)
    return CellPicture(bitmap: bitmap, thumbnail: host.bounds)
}

extension WindowTests {
    @Test(
        .enabled(if: canMakeVideos, "ffmpeg is not installed"),
        arguments: [(90, 480.0 / 640), (-90, 480.0 / 640), (180, 640.0 / 480)])
    func aTurnedVideoHasTheSameShapeInEveryView(degrees: Int, widthByHeight: Double) async throws {
        let library = try await VideoLibrary(turnedBy: degrees)
        defer { library.remove() }
        let video = try library.video()
        let thumbnail = try await library.thumbnail(of: video)

        var pictures = [("Loupe view", try await loupePicture(of: video, thumbnail))]
        for place in CellPlace.allCases {
            let cell = CellOnScreen(place)
            defer { cell.close() }
            cell.show(video, thumbnail)
            pictures.append(("\(place)", try cell.picture()))
        }
        for (view, picture) in pictures {
            let everything = CGRect(origin: .zero, size: picture.bitmap.size)
            let area = view == "Loupe view" ? everything : picture.thumbnail
            let frame = try #require(picture.bounds(in: area) { $0.isRed || $0.isYellow }, "\(view)")
            let square = try #require(picture.bounds(in: area) { $0.isYellow }, "\(view)")
            #expect((frame.width < frame.height) == (widthByHeight < 1), "\(view): \(frame)")
            #expect(abs(frame.width - frame.height * widthByHeight) <= 1.5, "\(view): \(frame)")
            #expect(abs(square.width - square.height) <= 1.5, "\(view) stretches it: \(square)")
        }
    }
}

/// Before #948, chidori saved the size of such a video without its turn.
@Test(.enabled(if: canMakeVideos, "ffmpeg is not installed"))
func reindexingAFolderCorrectsTheShapeOfATurnedVideo() async throws {
    let library = try await VideoLibrary(turnedBy: 90)
    defer { library.remove() }
    let environment = library.environment
    let writer = try #require(environment.catalogStore as? any CatalogWriter)
    let indexed = try library.video()
    guard case .video(let details) = indexed.metadata else {
        Issue.record("\(indexed.kind)")
        return
    }
    try writer.upsertMediaItems([MediaItemDraft(
        volumeID: indexed.volumeID, folderID: indexed.folderID, kind: .video, path: indexed.path,
        metadata: .video(VideoMetadata(
            captureDate: details.captureDate, width: 640, height: 480,
            durationMilliseconds: details.durationMilliseconds, codec: details.codec)),
        fileSize: indexed.fileSize, modifiedAt: indexed.modifiedAt, dateAdded: indexed.dateAdded)])
    _ = try await environment.undoableChanges.setColorLabels([library.video()], label: .red)
    _ = try await environment.undoableChanges.setRatings([library.video()], rating: .stars(.three))
    let keyword = KeywordChoice.new(KeywordPath(try KeywordName("Rome")), inside: nil)
    _ = try await environment.undoableChanges.addKeywords([keyword], to: [library.video()])
    let before = try library.video()
    try #require(LoupeLayout.fullSize(of: before) == PixelSize(width: 640, height: 480))

    try await library.index()

    let after = try library.video()
    #expect(LoupeLayout.fullSize(of: after) == PixelSize(width: 480, height: 640))
    #expect(after.id == before.id && after.dateAdded == before.dateAdded)
    #expect(after.colorLabel == .red && after.rating == .stars(.three) && after.hasKeywords)
}
#endif
