import AppKit
import ChidoriDomain
import ChidoriServices

/// System adapter for Quick Look, Reveal in Finder and external video opening.
struct SystemMediaItemActionPerformer: MediaItemActionPerforming {
    let quickLook: @MainActor @Sendable (URL) throws -> Void
    let revealInFinder: @MainActor @Sendable (URL) throws -> Void
    let preferredVideoPlayer: @Sendable () -> URL?
    let openVideoWithPlayer: @MainActor @Sendable (URL, URL) throws -> Void
    let openVideoDefault: @MainActor @Sendable (URL) throws -> Void

    nonisolated init(
        quickLook: @escaping @MainActor @Sendable (URL) throws -> Void,
        revealInFinder: @escaping @MainActor @Sendable (URL) throws -> Void,
        preferredVideoPlayer: @escaping @Sendable () -> URL?,
        openVideoWithPlayer: @escaping @MainActor @Sendable (URL, URL) throws -> Void,
        openVideoDefault: @escaping @MainActor @Sendable (URL) throws -> Void
    ) {
        self.quickLook = quickLook
        self.revealInFinder = revealInFinder
        self.preferredVideoPlayer = preferredVideoPlayer
        self.openVideoWithPlayer = openVideoWithPlayer
        self.openVideoDefault = openVideoDefault
    }

    nonisolated init() {
        self.quickLook = { _ in }
        self.revealInFinder = { _ in }
        self.preferredVideoPlayer = { nil }
        self.openVideoWithPlayer = { _, _ in }
        self.openVideoDefault = { _ in }
    }

    @MainActor
    func perform(_ target: ResolvedMediaItemAction) throws {
        throw MediaItemActionError.actionFailed
    }
}
