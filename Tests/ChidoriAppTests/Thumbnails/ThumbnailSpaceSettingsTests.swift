// Covers features/thumbnails/thumbnail-cache-settings.feature, and what the settings say in
// features/thumbnails/thumbnail-cache-recovery.feature.
#if DEBUG
import AppKit
import SQLite3
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

private let gigabyte = ThumbnailCacheSettings.gigabyte
private let megabyte = ThumbnailCacheSettings.megabyte

/// The app with a real thumbnail cache in a temporary folder.
@MainActor
private final class CacheApp {
    let folder: URL
    let model: AppModel
    var cache: URL { folder.appendingPathComponent("Cache", isDirectory: true) }

    init(limit: Int64 = 2 * gigabyte) async throws {
        folder = try makeTemporaryDirectory()
        let settings = ThumbnailCacheSettingsStore.ephemeral(
            initial: try ThumbnailCacheSettings(capBytes: limit))
        let environment = try makeTestEnvironment(
            databaseURL: folder.appendingPathComponent("Chidori/catalog.sqlite"),
            // The files of `addThumbnail`. A thumbnail is kept only if its file is still the same.
            fileSystem: FakeFileSystem(["/Volumes/Test": (1...50).map {
                FileEntry(name: "\($0).jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000)
            }]),
            thumbnailCacheDirectoryURL: folder.appendingPathComponent("Cache", isDirectory: true),
            thumbnailCacheSettingsStore: settings)
        model = AppModel(openEnvironment: { environment }, thumbnailCacheSettingsStore: settings)
        await model.start()
        await environment.thumbnailCleanup?.waitUntilDone()
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }

    /// Entries without files, because real thumbnails would fill the disk.
    func addEntries(_ count: Int, bytes: Int64) throws {
        try execute("""
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < \(count))
            INSERT INTO thumbnail_cache (
                key, item_id, spec_version, spec_format, spec_max_pixel_size, spec_jpeg_quality_bits,
                renderer_version, edit_version, file_size, last_access)
            SELECT printf('%064x', i), i, 1, 'jpeg-baseline', 512, 4605380978949069210, 1, 0, \(bytes), i FROM n
            """)
    }

    func execute(_ sql: String) throws {
        sqlite3_close(try connection(running: sql))
    }

    /// Locks the index, as another copy of chidori does, until the result is closed with
    /// `sqlite3_close`.
    func lockIndex() throws -> OpaquePointer? {
        try connection(running: "BEGIN EXCLUSIVE")
    }

    private func connection(running sql: String) throws -> OpaquePointer? {
        var database: OpaquePointer?
        try #require(sqlite3_open(AppCacheLocation.cacheIndexURL(in: cache).path, &database) == SQLITE_OK)
        // chidori may be writing at that moment, and SQLite doesn't wait by itself.
        sqlite3_busy_timeout(database, 60_000)
        try #require(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
        return database
    }

    /// Makes a real thumbnail.
    func addThumbnail(_ number: Int64) async throws {
        _ = try await #require(model.environment).thumbnailService.requestThumbnail(for: ThumbnailRequest(
            itemID: number, kind: .photo, absolutePath: "/Volumes/Test/\(number).jpg", mountPath: "/Volumes/Test",
            volumeID: 1, relativePath: try RelativePath("\(number).jpg"), fileSize: 100, modifiedAt: 1_000, editVersion: 0))
    }

    func files() -> [String] {
        let all = FileManager.default.enumerator(atPath: cache.appendingPathComponent("thumbs").path)
        return (all?.allObjects as? [String] ?? []).filter { $0.hasSuffix(".jpg") }
    }
}

/// The Settings window, which is never shown.
@MainActor
private final class HostedSettings {
    let window: NSWindow

    init(_ model: AppModel) async {
        window = PretendWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 760),
            styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        describeScrolledContent()
        window.contentView = NSHostingView(
            rootView: SettingsView(model: model).environment(\.accessibilityEnabled, true))
        await settle()
    }

    func close() { window.close() }

    func settle() async {
        for _ in 0..<3 {
            window.layoutIfNeeded()
            await waitUntilMainThreadIsIdle()
        }
    }

    /// All texts, in the order in which VoiceOver reads them.
    var texts: [String] {
        elements(in: window).filter { $0.role == NSAccessibility.Role.staticText.rawValue || $0.role == "AXHeading" }
            .map { $0.value ?? $0.text }
    }

    func elements(in window: NSWindow) -> [ExposedElement] {
        window.contentView.map { ExposedElement($0).all } ?? []
    }

    /// Presses the button as VoiceOver does.
    func press(_ name: String) throws {
        func search(_ element: NSObject) -> NSObject? {
            guard element.responds(to: NSSelectorFromString("accessibilityRole")) else { return nil }
            if element.value(forKey: "accessibilityRole") as? String == NSAccessibility.Role.button.rawValue,
               ["accessibilityLabel", "accessibilityTitle"].contains(where: { element.value(forKey: $0) as? String == name }) {
                return element
            }
            return (element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).lazy.compactMap(search).first
        }
        let button = try #require(window.contentView.flatMap(search), "\(name)")
        _ = button.perform(NSSelectorFromString("accessibilityPerformPress"))
    }

    func hasButton(_ name: String) -> Bool {
        elements(in: window).contains { $0.role == NSAccessibility.Role.button.rawValue && $0.text == name }
    }

    /// Presses Empty Cache… and returns the question.
    func askToEmpty() async throws -> NSWindow {
        try press("Empty Cache…")
        await waitUntil { self.window.attachedSheet != nil }
        return try #require(window.attachedSheet)
    }

    static func buttons(of question: NSWindow) -> [NSButton] {
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        return question.contentView.map(all)?.compactMap { $0 as? NSButton } ?? []
    }
}

extension WindowTests {
    @Test func theSettingsShowHowMuchSpaceThumbnailsUse() async throws {
        let app = try await CacheApp()
        defer { app.remove() }
        // Just under 1.2 GB.
        try app.addEntries(12, bytes: 107_374_182)
        let settings = await HostedSettings(app.model)
        defer { settings.close() }
        await waitUntil { app.model.thumbnailSpace != .notRead }
        await settings.settle()
        #expect(settings.texts.contains(ThumbnailCacheSettingsView.spaceText(used: 12 * 107_374_182, limit: 2 * gigabyte)))
        #expect(ThumbnailCacheSettingsView.spaceText(
            used: 12 * 107_374_182, limit: 2 * gigabyte, locale: Locale(identifier: "en_US")) == "1.2 GB of 2 GB used")
        #expect(settings.texts.contains { $0.contains("from the volume") && $0.contains("lower limit") })
    }

    @Test func theSpaceIsReadAgainOnceALowerLimitIsReached() async throws {
        let app = try await CacheApp()
        defer { app.remove() }
        try app.addEntries(200, bytes: 10 * megabyte)
        await app.model.refreshThumbnailSpace()
        #expect(app.model.thumbnailSpace == .used(2_000 * megabyte))
        await app.model.updateThumbnailCacheCap(gigabyte)
        guard case .used(let bytes) = app.model.thumbnailSpace else {
            Issue.record("\(app.model.thumbnailSpace)")
            return
        }
        #expect(bytes <= gigabyte / 4 * 3 && bytes > 0)
    }

    @Test func returnAndEscapeKeepTheThumbnails() async throws {
        let app = try await CacheApp()
        defer { app.remove() }
        try await app.addThumbnail(1)
        let settings = await HostedSettings(app.model)
        defer { settings.close() }
        let question = try await settings.askToEmpty()
        let texts = settings.elements(in: question).map { $0.value ?? $0.text }
        #expect(texts.contains { $0.contains("photos, labels and keywords aren't touched") }, "\(texts)")
        #expect(Set(HostedSettings.buttons(of: question).map(\.title)).isSuperset(of: ["Cancel", "Empty Cache"]))

        func press(_ key: String, code: UInt16) throws {
            // Through the app, as macOS sends the keys.
            NSApplication.shared.sendEvent(try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: question.windowNumber, context: nil, characters: key,
                charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)))
        }
        try press("\r", code: 36)
        await settings.settle()
        #expect(!app.model.isEmptyingThumbnailCache)
        #expect(app.files().count == 1)

        try press("\u{1b}", code: 53)
        await waitUntil { settings.window.attachedSheet == nil }
        await settings.settle()
        #expect(app.files().count == 1)
        #expect(app.model.thumbnailSpace == .used(7))
    }

    @Test func emptyingTheCacheKeepsTheThumbnailsInView() async throws {
        let app = try await CacheApp()
        defer { app.remove() }
        for number in 1...3 { try await app.addThumbnail(Int64(number)) }
        let item = try MediaItem(
            id: 1, volumeID: 1, folderID: 1, kind: .photo, path: try RelativePath("1.jpg"),
            metadata: .photo(try PhotoMetadata()), fileSize: 100, modifiedAt: 1_000, dateAdded: 1_000,
            contentFingerprint: nil, isMissing: false)
        app.model.requestThumbnail(for: item)
        await waitUntil { if case .loaded = app.model.thumbnails[1] { true } else { false } }
        let shown = app.model.thumbnails[1]
        let settings = await HostedSettings(app.model)
        defer { settings.close() }
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }

        let question = try await settings.askToEmpty()
        try #require(HostedSettings.buttons(of: question).first { $0.title == "Empty Cache" }).performClick(nil)
        await waitUntil { app.model.thumbnailSpace == .used(0) }
        await settings.settle()

        #expect(app.files().isEmpty)
        #expect(app.model.thumbnails[1] == shown)
        #expect(announcements.said() == ["Removed all thumbnails"])
        #expect(settings.texts.contains(ThumbnailCacheSettingsView.spaceText(used: 0, limit: 2 * gigabyte)))
    }

    @Test func theSettingsSayWhyTheCacheCouldNotBeEmptied() async throws {
        let app = try await CacheApp()
        defer { app.remove() }
        try await app.addThumbnail(1)
        let file = app.cache.appendingPathComponent("thumbs").appendingPathComponent(try #require(app.files().first))
        let folder = file.deletingLastPathComponent().path
        chmod(folder, 0o500)
        defer { chmod(folder, 0o700) }
        let settings = await HostedSettings(app.model)
        defer { settings.close() }
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }

        let emptying = try #require(app.model.emptyThumbnailCache())
        #expect(app.model.thumbnailSpace == .removing)
        #expect(app.model.emptyThumbnailCache() == nil, "it is on its way already")
        await emptying.value
        await settings.settle()

        let message = ThumbnailCacheSettingsError.emptyingFailed.userMessage
        #expect(settings.texts.contains(message))
        #expect(announcements.said() == [message])
        #expect(app.model.thumbnailSpace == .used(7))
    }

    /// The cache must end up empty, and nothing else may be deleted for that.
    @Test func emptyingTheCacheDeletesOnlyThumbnails() async throws {
        let app = try await CacheApp()
        defer { app.remove() }
        for number in 1...3 { try await app.addThumbnail(Int64(number)) }
        let manager = FileManager.default
        let files = app.files().map { app.cache.appendingPathComponent("thumbs").appendingPathComponent($0) }
        try #require(files.count == 3)
        // The folder of the first one is a link now, and a folder is in the second one's place.
        let outside = app.folder.appendingPathComponent("outside", isDirectory: true)
        try manager.moveItem(at: files[0].deletingLastPathComponent(), to: outside)
        try manager.createSymbolicLink(at: files[0].deletingLastPathComponent(), withDestinationURL: outside)
        let inside = files[1].appendingPathComponent("inside.txt")
        try manager.removeItem(at: files[1])
        try manager.createDirectory(at: files[1], withIntermediateDirectories: false)
        try Data("x".utf8).write(to: inside)

        await app.model.emptyThumbnailCache()?.value

        #expect(app.model.thumbnailCacheSettingsError == nil)
        #expect(app.model.thumbnailSpace == .used(0))
        #expect(manager.fileExists(atPath: outside.appendingPathComponent(files[0].lastPathComponent).path))
        #expect(manager.fileExists(atPath: inside.path))
        #expect(!manager.fileExists(atPath: files[2].path))
    }

    /// Another copy of chidori may be using it, which says nothing about the cache.
    @Test func aLockedIndexKeepsTheLastNumber() async throws {
        let app = try await CacheApp()
        defer { app.remove() }
        try app.addEntries(2, bytes: 100)
        await app.model.refreshThumbnailSpace()
        let lock = try app.lockIndex()
        await app.model.refreshThumbnailSpace()
        #expect(app.model.thumbnailSpace == .used(200))
        await app.model.emptyThumbnailCache()?.value
        sqlite3_close(lock)
        #expect(app.model.thumbnailCacheSettingsError == .emptyingFailed)
        #expect(app.model.thumbnailSpace == .used(200))
        #expect(app.model.thumbnailCacheProblem == nil)

        try app.execute("DELETE FROM thumbnail_cache WHERE item_id = 1")
        await app.model.refreshThumbnailSpace()
        #expect(app.model.thumbnailSpace == .used(100))
    }

    @Test func aLimitThatIsNoLongerOfferedIsShown() async throws {
        let app = try await CacheApp(limit: 512 * megabyte)
        defer { app.remove() }
        let settings = await HostedSettings(app.model)
        defer { settings.close() }
        let limit = ThumbnailCacheSettingsView.label(for: 512 * megabyte)
        #expect(ThumbnailCacheSettings.choices(with: app.model.thumbnailCacheSettings.capBytes).contains(512 * megabyte))
        #expect(settings.elements(in: settings.window).contains {
            $0.role == NSAccessibility.Role.popUpButton.rawValue && $0.text == "Thumbnail cache size limit" && $0.value == limit
        })
        #expect(try await #require(app.model.environment).thumbnailService.currentBudget.highWaterBytes == 512 * megabyte)
    }

    @Test func aCacheThatCannotBeUsedIsReportedInItsSection() async throws {
        let model = PreviewFixtures.makeModelWithoutThumbnailCache()
        let settings = await HostedSettings(model)
        defer { settings.close() }
        let texts = settings.texts
        let message = try #require(model.thumbnailCacheProblem)
        let problem = try #require(texts.firstIndex(of: message), "\(texts)")
        let explanation = try #require(texts.firstIndex { $0.contains("lower limit") }, "\(texts)")
        #expect(problem < explanation)
        #expect(!settings.hasButton("Empty Cache…"))
        #expect(!texts.contains { $0.hasSuffix(" used") })
    }

    @Test func aCacheThatStopsWorkingIsReportedWhenTheSettingsOpen() async throws {
        let app = try await CacheApp()
        defer { app.remove() }
        await app.model.refreshThumbnailSpace()
        #expect(app.model.thumbnailCacheProblem == nil)
        // The index replaces itself only once.
        for _ in 1...2 {
            try app.execute("DROP TABLE thumbnail_cache_total")
            await app.model.refreshThumbnailSpace()
        }
        #expect(app.model.thumbnailSpace == .unreadable)
        #expect(app.model.thumbnailCacheProblem != nil)
    }
}
#endif
