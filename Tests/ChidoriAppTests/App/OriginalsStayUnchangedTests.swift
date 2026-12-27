// Covers system invariant S1 in docs/ARCHITECTURE.md: chidori never changes an original.
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import ChidoriDomain
import ChidoriFileSystem
@testable import ChidoriServices
@testable import ChidoriApp

private let ffmpeg = "/opt/homebrew/bin/ffmpeg"
/// As in the tests of the video adapters: the merge check sets the variable, so that a missing
/// tool fails the test there instead of skipping it.
///
/// A closure, because Swift 6.4 refuses `AppBuildTests.swift` if a file of this module passes on a
/// method of `FileManager` itself.
private let canMakeVideos = ProcessInfo.processInfo.environment["CHIDORI_REQUIRE_FFMPEG"] == "1"
    || [ffmpeg, "/opt/homebrew/bin/ffprobe"].allSatisfy { FileManager.default.isExecutableFile(atPath: $0) }

private struct Failure: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) { self.description = "\(description) (errno \(errno))" }
}

/// A folder that stands for the share on the NAS, with a library of real files in `Photos` and
/// an empty backup folder in `Backups`. What chidori keeps on the Mac is in a folder of its own.
private struct TemporaryNAS {
    let directory: URL
    var share: URL { directory.appendingPathComponent("NAS") }
    var mac: URL { directory.appendingPathComponent("Mac") }
    var library: URL { share.appendingPathComponent("Photos") }

    static let photos = ["photo.jpg", "photo.heic", "Trip/moved.jpg", "Sorted/other.heic"]
    static let videos = ["Trip/clip.mp4", "Trip/later.mov"]
    /// Cut off in the middle, something else, empty, not supported, and one that nobody may read.
    static let unreadable = ["cut.heic", "text.jpg", "text.mp4", "empty.heic", "raw.dng", "locked.jpg"]

    init() async throws {
        directory = try makeTemporaryDirectory()
        for folder in ["Mac", "NAS/Backups", "NAS/Photos/Trip", "NAS/Photos/Sorted", "NAS/Photos/Locked"] {
            try FileManager.default.createDirectory(
                at: directory.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        // Different colors, so that no two photos have the same content.
        for (number, path) in Self.photos.enumerated() {
            try write(Self.photo(path.hasSuffix("heic") ? .heic : .jpeg, red: Double(number) / 10), to: path)
        }
        for (number, path) in Self.videos.enumerated() {
            try await Self.makeVideo(at: library.appendingPathComponent(path), rate: 10 + number)
        }
        let heic = try Self.photo(.heic, red: 0.9)
        try write(heic.prefix(heic.count * 3 / 4), to: "cut.heic")
        try write(Data(), to: "empty.heic")
        for path in ["text.jpg", "text.mp4", "raw.dng", "locked.jpg", "Locked/inside.jpg", ".hidden"] {
            try write(Data("not a photo".utf8), to: path)
        }
        for path in try FileManager.default.subpathsOfDirectory(atPath: library.path) {
            try Self.addDetails(toFileAt: library.appendingPathComponent(path).path)
        }
        try setPermissions(file: 0, folder: 0)
    }

    private func write(_ data: Data, to path: String) throws {
        try data.write(to: library.appendingPathComponent(path))
    }

    private static func photo(_ type: UTType, red: Double) throws -> Data {
        let data = NSMutableData()
        guard let context = CGContext(
            data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ), let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw Failure("Can't make a photo")
        }
        context.setFillColor(CGColor(red: red, green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 600, height: 300))
        guard let image = context.makeImage() else { throw Failure("Can't make a photo") }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw Failure("Can't make a photo") }
        return data as Data
    }

    private static func makeVideo(at url: URL, rate: Int) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = [
            "-v", "error", "-f", "lavfi", "-i", "testsrc=size=64x48:rate=\(rate):duration=1", "-c:v", "mpeg4", url.path,
        ]
        process.standardInput = FileHandle.nullDevice
        let status = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
        guard status == 0 else { throw Failure("ffmpeg ended with \(status)") }
    }

    /// A Finder tag, and a date that a rounded one or the current one would replace.
    private static func addDetails(toFileAt path: String) throws {
        let tags = try PropertyListSerialization.data(fromPropertyList: ["Red\n6"], format: .binary, options: 0)
        let didTag = tags.withUnsafeBytes {
            setxattr(path, "com.apple.metadata:_kMDItemUserTags", $0.baseAddress, $0.count, 0, 0)
        }
        let date = timespec(tv_sec: 1_500_000_000, tv_nsec: 123_456_789)
        guard didTag == 0, utimensat(AT_FDCWD, path, [date, date], 0) == 0 else {
            throw Failure("Can't prepare \(path)")
        }
    }

    private func setPermissions(file: Int, folder: Int) throws {
        for (path, permissions) in [("locked.jpg", file), ("Locked", folder)] {
            try FileManager.default.setAttributes(
                [.posixPermissions: permissions], ofItemAtPath: library.appendingPathComponent(path).path)
        }
    }

    func remove() {
        try? setPermissions(file: 0o644, folder: 0o755)
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Comparing

    /// What is known about every file and folder on the share, but not in the backup folder, which
    /// chidori writes to. As text, so that a failure can say which fact changed.
    func facts() throws -> [String: [String: String]] {
        var facts = [".": try Self.facts(atPath: share.path)]
        let paths = FileManager.default.enumerator(atPath: share.path)
        while let path = paths?.nextObject() as? String {
            if path == "Backups" {
                paths?.skipDescendants()
            } else {
                facts[path] = try Self.facts(atPath: share.appendingPathComponent(path).path)
            }
        }
        return facts
    }

    /// What is new, gone or different since `before`, or nothing.
    func changes(since before: [String: [String: String]]) throws -> [String] {
        let after = try facts()
        return Set(before.keys).union(after.keys).sorted().flatMap { path -> [String] in
            guard let old = before[path] else { return ["\(path) is new"] }
            guard let new = after[path] else { return ["\(path) is gone"] }
            return Set(old.keys).union(new.keys).sorted().filter { old[$0] != new[$0] }.map { "\(path): \($0)" }
        }
    }

    /// Not the time of the last access: macOS sets it by itself when anyone reads the file, also
    /// this test, so it says nothing about chidori.
    ///
    /// macOS sets the "last change" (`ctime`) whenever anything else about the file changes, and
    /// nobody can set it back. So it stands for what isn't listed here, such as the owner. It also
    /// gives away an attribute that was added and removed again and, for a folder, a file that was
    /// in it for a moment. And it covers what is locked: changing that takes other permissions.
    private static func facts(atPath path: String) throws -> [String: String] {
        var info = stat()
        guard lstat(path, &info) == 0 else { throw Failure("Can't look at \(path)") }
        func text(_ time: timespec) -> String { "\(time.tv_sec) s \(time.tv_nsec) ns" }
        var facts = [
            "size": "\(info.st_size)", "type and permissions": String(info.st_mode, radix: 8),
            "date created": text(info.st_birthtimespec), "date modified": text(info.st_mtimespec),
            "last change": text(info.st_ctimespec),
        ]
        guard access(path, R_OK) == 0 else { return facts }
        if info.st_mode & S_IFMT == S_IFREG {
            facts["content"] = try Data(contentsOf: URL(fileURLWithPath: path)).base64EncodedString()
        }
        // The names follow each other, each with a zero at its end.
        let names = try read("the attributes of \(path)") { listxattr(path, $0, $1, XATTR_NOFOLLOW) }
        for name in names.split(separator: 0).map({ String(decoding: $0, as: UTF8.self) }) {
            facts["attribute \(name)"] = try read("\(name) of \(path)") {
                getxattr(path, name, $0, $1, 0, XATTR_NOFOLLOW)
            }.base64EncodedString()
        }
        return facts
    }

    /// Calls a function of macOS twice: without a buffer it only says how long the result is.
    private static func read(
        _ what: String, with function: (UnsafeMutablePointer<CChar>?, Int) -> Int
    ) throws -> Data {
        let length = function(nil, 0)
        guard length >= 0 else { throw Failure("Can't read \(what)") }
        var data = Data(count: length)
        let count = data.withUnsafeMutableBytes { function($0.bindMemory(to: CChar.self).baseAddress, length) }
        guard count == length else { throw Failure("Can't read \(what)") }
        return data
    }
}

/// All items that aren't missing, by their path in the library.
private func items(in store: any CatalogStore) throws -> [String: MediaItem] {
    let root = try #require(try store.rootFolder()).path.displayPath
    let items = try store.folders().flatMap { try store.mediaItems(inFolder: $0.id) }.filter { !$0.isMissing }
    return Dictionary(uniqueKeysWithValues: items.map { (String($0.path.displayPath.dropFirst(root.count + 1)), $0) })
}

/// Compares after each step, so that a failure says which one it was. Each step also makes sure
/// that chidori did its work: one that reads nothing changes nothing.
@MainActor
@Test(.timeLimit(.minutes(5)), .enabled(if: canMakeVideos, "ffmpeg is not installed"))
func originalsStayUnchangedWhateverChidoriDoesWithThem() async throws {
    let nas = try await TemporaryNAS()
    defer { nas.remove() }
    let readable = TemporaryNAS.photos + TemporaryNAS.videos
    var before = try nas.facts()
    /// Ends the test, because the next steps can wait in vain for a photo that has changed.
    func requireNoChange(after step: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let changes = try nas.changes(since: before)
        try #require(changes == [], "after \(step)", sourceLocation: sourceLocation)
    }

    // As the app opens itself: every adapter that reaches the library is the real one.
    let environment = try AppEnvironment.open(
        databaseURL: nas.mac.appendingPathComponent("catalog.sqlite"),
        thumbnailCacheDirectoryURL: nas.mac.appendingPathComponent("Thumbnails"))
    let store = environment.catalogStore
    let indexer = environment.indexer
    let location = try environment.folderLocationResolver.location(forFolderAtPath: nas.library.path)
    _ = try environment.addRootFolder.execute(
        AddRootFolderCommand(volumeIdentity: location.volumeIdentity, rootPath: location.relativePath))
    _ = try environment.chooseIndexScope.execute(.everything)
    _ = try await indexer.runNextJob()
    let indexed = try items(in: store)
    #expect(Set(indexed.keys) == Set(readable + TemporaryNAS.unreadable))
    #expect(try store.failedFolders().map(\.path.lastComponent) == ["Locked"])
    try requireNoChange(after: "indexing")

    // One video keeps no label, so that reading its fingerprint is left to the check.
    let labeled = indexed.filter { $0.key != "Trip/later.mov" }.map(\.value)
    _ = try await environment.undoableChanges.setColorLabels(labeled, label: .red)
    _ = try await environment.undoableChanges.setRatings(labeled, rating: .stars(.three))
    let keyword = KeywordChoice.new(KeywordPath(try KeywordName("Rome")), inside: nil)
    _ = try await environment.undoableChanges.addKeywords([keyword], to: labeled)
    func hasFingerprints(_ paths: [String]) -> Bool {
        (try? items(in: store)).map { items in paths.allSatisfy { items[$0]?.contentFingerprint != nil } } == true
    }
    // A photo that has changed never gets one.
    await waitUntil {
        hasFingerprints(readable.filter { $0 != "Trip/later.mov" }) || (try? nas.changes(since: before)) != []
    }
    await indexer.waitForFingerprints()
    #expect(!hasFingerprints(["Trip/later.mov"]))
    try requireNoChange(after: "labels, ratings and keywords")

    /// Check for Changes, and then the check that reads the photos without a fingerprint.
    func checkForChanges() async {
        let checks = ChangeChecks(
            store: store, indexer: indexer, clock: environment.clock, pauseBeforeContinuing: {}, report: { _ in })
        for end in [
            await checks.runForUser(),
            await checks.run(ScheduledRescan(readingWhatIsLeftAfter: nil), isAutomatic: true),
        ] {
            guard case .gotThrough = end else {
                Issue.record("The check ended with \(String(describing: end))")
                continue
            }
        }
    }
    await checkForChanges()
    #expect(hasFingerprints(readable))
    try requireNoChange(after: "a check for changes")

    let box = try #require(PixelSize(width: 300, height: 200))
    var thumbnails: Set<String> = []
    var large: Set<String> = []
    for (path, item) in try items(in: store) {
        if let request = try? await environment.thumbnailRequestBuilder.makeRequest(for: item),
           (try? await environment.thumbnailService.requestThumbnail(for: request, priority: .visible)) != nil {
            thumbnails.insert(path)
        }
        if (try? await environment.largePhotos.show(item, fitting: box)) != nil,
           (try? await environment.largePhotos.fullSize(of: item)) != nil {
            large.insert(path)
        }
    }
    #expect(thumbnails.isSuperset(of: readable))
    #expect(large == Set(TemporaryNAS.photos))
    try requireNoChange(after: "thumbnails and Loupe view")

    // The user moves a photo, which changes the two folders and the photo's "last change".
    try FileManager.default.moveItem(
        at: nas.library.appendingPathComponent("Trip/moved.jpg"),
        to: nas.library.appendingPathComponent("Sorted/moved.jpg"))
    before = try nas.facts()
    await checkForChanges()
    let found = try #require(try items(in: store)["Sorted/moved.jpg"])
    #expect(found.id == indexed["Trip/moved.jpg"]?.id && found.colorLabel == .red, "the photo was matched")
    try requireNoChange(after: "matching a moved photo")

    // Put together here, because a backup only goes to a network share, which no test has. So a
    // stand-in says where the share is. The app's own would also clear the folder for temporary
    // files, which the installed chidori uses too.
    let backups = CatalogBackups(
        store: store, copier: try #require(store as? any CatalogCopier),
        files: SystemBackupFileStore(temporaryDirectory: nas.mac),
        iCloud: SystemICloudCopyStore(drive: nas.mac, isSignedIn: { false }),
        connection: TemporaryVolume(url: nas.share), settings: EphemeralCatalogBackupSettingsStore(),
        clock: environment.clock, randomSeed: 1)
    let share = try #require(VolumeIdentity(networkServer: "server", share: "share"))
    try await backups.setFolder(FolderLocation(volumeIdentity: share, relativePath: RelativePath("Backups")))
    #expect(await backups.backUp())
    #expect(try FileManager.default.contentsOfDirectory(atPath: nas.share.path + "/Backups").count == 1)
    try requireNoChange(after: "a backup of the catalog")
}
