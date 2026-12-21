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
        randomKey: try #require(RandomKey(1)),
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
@Test func systemPerformerUsesInjectedOpenersForQuickLookAndReveal() throws {
    let opened = OpenedURLs()
    let performer = SystemMediaItemActionPerformer(
        quickLook: { url in opened.urls.append(url) },
        revealInFinder: { url in opened.urls.append(url) },
        preferredVideoPlayer: { nil },
        openVideoWithPlayer: { _, _ in Issue.record("no player expected") },
        openVideoDefault: { _ in Issue.record("no video expected") }
    )

    try performer.perform(try actionTarget(.quickLook))
    #expect(opened.urls.map(\.path) == [URL(fileURLWithPath: "/Volumes/Test/Library/a.jpg").path])

    opened.urls.removeAll()
    try performer.perform(try actionTarget(.revealInFinder, path: "/Volumes/Test/Library/notes.xyz"))
    #expect(opened.urls.map(\.path) == [URL(fileURLWithPath: "/Volumes/Test/Library/notes.xyz").path])

    let failure = SystemMediaItemActionPerformer(
        quickLook: { _ in throw UnexpectedFailure() },
        revealInFinder: { _ in throw UnexpectedFailure() },
        preferredVideoPlayer: { nil },
        openVideoWithPlayer: { _, _ in },
        openVideoDefault: { _ in }
    )
    #expect(throws: MediaItemActionError.actionFailed) {
        try failure.perform(try actionTarget(.quickLook))
    }
    #expect(throws: MediaItemActionError.actionFailed) {
        try failure.perform(try actionTarget(.revealInFinder))
    }
}

@MainActor
@Test func systemPerformerPrefersVideoPlayerAndFallsBackToDefaultHandler() throws {
    let iina = URL(fileURLWithPath: "/Applications/IINA.app")
    let opened = OpenedURLs()
    let preferred = SystemMediaItemActionPerformer(
        quickLook: { _ in },
        revealInFinder: { _ in },
        preferredVideoPlayer: { iina },
        openVideoWithPlayer: { url, player in
            opened.urls.append(url)
            opened.playerURLs.append(player)
        },
        openVideoDefault: { _ in Issue.record("default handler should not be used") }
    )
    try preferred.perform(try actionTarget(.openVideoExternally, path: "/Volumes/Test/Library/clip.mkv", kind: .video))
    #expect(opened.urls.map(\.path) == [URL(fileURLWithPath: "/Volumes/Test/Library/clip.mkv").path])
    #expect(opened.playerURLs == [iina])

    let fallback = OpenedURLs()
    let withoutPlayer = SystemMediaItemActionPerformer(
        quickLook: { _ in },
        revealInFinder: { _ in },
        preferredVideoPlayer: { nil },
        openVideoWithPlayer: { _, _ in Issue.record("no player available") },
        openVideoDefault: { url in fallback.urls.append(url) }
    )
    try withoutPlayer.perform(try actionTarget(.openVideoExternally, path: "/Volumes/Test/Library/clip.mkv", kind: .video))
    #expect(fallback.urls.map(\.path) == [URL(fileURLWithPath: "/Volumes/Test/Library/clip.mkv").path])

    let preferredFailure = OpenedURLs()
    let fallbackAfterFailure = SystemMediaItemActionPerformer(
        quickLook: { _ in },
        revealInFinder: { _ in },
        preferredVideoPlayer: { iina },
        openVideoWithPlayer: { _, _ in throw UnexpectedFailure() },
        openVideoDefault: { url in preferredFailure.urls.append(url) }
    )
    try fallbackAfterFailure.perform(
        try actionTarget(.openVideoExternally, path: "/Volumes/Test/Library/clip.mkv", kind: .video)
    )
    #expect(preferredFailure.urls.count == 1)

    let failing = SystemMediaItemActionPerformer(
        quickLook: { _ in },
        revealInFinder: { _ in },
        preferredVideoPlayer: { nil },
        openVideoWithPlayer: { _, _ in },
        openVideoDefault: { _ in throw UnexpectedFailure() }
    )
    #expect(throws: MediaItemActionError.playerUnavailable) {
        try failing.perform(try actionTarget(.openVideoExternally, kind: .video))
    }
}
