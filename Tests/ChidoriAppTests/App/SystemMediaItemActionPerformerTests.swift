// Covers features/browsing/media-item-actions.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private func actionMediaItem(kind: MediaKind) throws -> MediaItem {
    let metadata: TechnicalMetadata
    switch kind {
    case .photo:
        metadata = .photo(try PhotoMetadata(captureDate: 1))
    case .video:
        metadata = .video(try VideoMetadata(durationMilliseconds: 1_000))
    case .unsupported:
        metadata = .unsupported
    }
    return try MediaItem(
        id: 1,
        volumeID: 1,
        folderID: 1,
        kind: kind,
        path: try RelativePath("Library/a.jpg"),
        metadata: metadata,
        fileSize: 100,
        modifiedAt: 1_000,
        dateAdded: 1_000,
        contentFingerprint: nil
    )
}

private func actionTarget(
    _ action: MediaItemBrowserAction,
    path: String = "/Volumes/Test/Library/a.jpg",
    kind: MediaKind = .photo
) throws -> ResolvedMediaItemAction {
    ResolvedMediaItemAction(
        item: try actionMediaItem(kind: kind),
        action: action,
        absolutePath: path
    )
}

@MainActor
private final class OpenedURLs {
    var urls: [URL] = []
    var playerURLs: [URL] = []
}


@MainActor
private func expectActionError(
    _ expected: MediaItemActionError,
    performing operation: () async throws -> Void
) async {
    do {
        try await operation()
        Issue.record("Expected \(expected), but no error was thrown")
    } catch let error as MediaItemActionError {
        #expect(error == expected)
    } catch {
        Issue.record("Expected \(expected), got \(error)")
    }
}

@MainActor
@Test func systemPerformerUsesInjectedOpenersForReveal() async throws {
    let opened = OpenedURLs()
    let performer = SystemMediaItemActionPerformer(
        revealInFinder: { url in opened.urls.append(url) },
        preferredVideoPlayer: { nil },
        openVideoWithPlayer: { _, _ in Issue.record("no player expected") },
        openVideoDefault: { _ in Issue.record("no video expected") }
    )

    try await performer.perform(try actionTarget(.revealInFinder, path: "/Volumes/Test/Library/notes.xyz"))
    #expect(opened.urls.map(\.path) == [URL(fileURLWithPath: "/Volumes/Test/Library/notes.xyz").path])
    try await performer.revealFolder(atPath: "/Volumes/Test/Library/Trip")
    #expect(opened.urls.last?.path == "/Volumes/Test/Library/Trip")
    #expect(opened.urls.count == 2)

    let failure = SystemMediaItemActionPerformer(
        revealInFinder: { _ in throw UnexpectedFailure() },
        preferredVideoPlayer: { nil },
        openVideoWithPlayer: { _, _ in },
        openVideoDefault: { _ in }
    )
    await expectActionError(.actionFailed) {
        try await failure.perform(try actionTarget(.revealInFinder))
    }
    await expectActionError(.actionFailed) {
        try await failure.revealFolder(atPath: "/Volumes/Test/Library/Trip")
    }
}

@MainActor
@Test func systemPerformerPrefersVideoPlayerAndFallsBackToDefaultHandler() async throws {
    let iina = URL(fileURLWithPath: "/Applications/IINA.app")
    let opened = OpenedURLs()
    let preferred = SystemMediaItemActionPerformer(
        revealInFinder: { _ in },
        preferredVideoPlayer: { iina },
        openVideoWithPlayer: { url, player in
            opened.urls.append(url)
            opened.playerURLs.append(player)
        },
        openVideoDefault: { _ in Issue.record("default handler should not be used") }
    )
    try await preferred.perform(try actionTarget(.openVideoExternally, path: "/Volumes/Test/Library/clip.mkv", kind: .video))
    #expect(opened.urls.map(\.path) == [URL(fileURLWithPath: "/Volumes/Test/Library/clip.mkv").path])
    #expect(opened.playerURLs == [iina])

    let fallback = OpenedURLs()
    let withoutPlayer = SystemMediaItemActionPerformer(
        revealInFinder: { _ in },
        preferredVideoPlayer: { nil },
        openVideoWithPlayer: { _, _ in Issue.record("no player available") },
        openVideoDefault: { url in fallback.urls.append(url) }
    )
    try await withoutPlayer.perform(try actionTarget(.openVideoExternally, path: "/Volumes/Test/Library/clip.mkv", kind: .video))
    #expect(fallback.urls.map(\.path) == [URL(fileURLWithPath: "/Volumes/Test/Library/clip.mkv").path])

    let preferredFailure = OpenedURLs()
    let fallbackAfterFailure = SystemMediaItemActionPerformer(
        revealInFinder: { _ in },
        preferredVideoPlayer: { iina },
        openVideoWithPlayer: { _, _ in throw UnexpectedFailure() },
        openVideoDefault: { url in preferredFailure.urls.append(url) }
    )
    try await fallbackAfterFailure.perform(
        try actionTarget(.openVideoExternally, path: "/Volumes/Test/Library/clip.mkv", kind: .video)
    )
    #expect(preferredFailure.urls.count == 1)

    let failing = SystemMediaItemActionPerformer(
        revealInFinder: { _ in },
        preferredVideoPlayer: { nil },
        openVideoWithPlayer: { _, _ in },
        openVideoDefault: { _ in throw UnexpectedFailure() }
    )
    await expectActionError(.playerUnavailable) {
        try await failing.perform(try actionTarget(.openVideoExternally, kind: .video))
    }
}

/// Without being told, `URL` looks at the disk to find out whether a path is a
/// folder. That could freeze the window while the NAS doesn't answer. A folder at
/// the path shows whether it looked, because then the URL says so.
@MainActor
@Test func systemPerformerDoesNotLookAtTheFile() async throws {
    let folder = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: folder) }
    let opened = OpenedURLs()
    let performer = SystemMediaItemActionPerformer(
        revealInFinder: { url in opened.urls.append(url) },
        preferredVideoPlayer: { nil },
        openVideoWithPlayer: { _, _ in },
        openVideoDefault: { url in opened.urls.append(url) }
    )
    for action in MediaItemBrowserAction.allCases {
        try await performer.perform(try actionTarget(action, path: folder.path, kind: .video))
    }
    #expect(opened.urls.map(\.hasDirectoryPath) == [false, false])

    // Here a file is at the path, and the URL is still one of a folder.
    let file = folder.appendingPathComponent("file")
    try Data().write(to: file)
    try await performer.revealFolder(atPath: file.path)
    #expect(opened.urls.last?.hasDirectoryPath == true)
}
