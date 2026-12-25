import AppKit
import ChidoriDomain
import ChidoriServices

/// System adapter for Reveal in Finder and external video opening.
///
/// All AppKit calls run on the main actor; catalog lookup, mount resolution
/// and the file probe happen before this performer is called off the main
/// actor. The injected closures make the adapter testable without opening
/// windows or launching apps.
struct SystemMediaItemActionPerformer: MediaItemActionPerforming {
    let revealInFinder: @MainActor @Sendable (URL) async throws -> Void
    let preferredVideoPlayer: @MainActor @Sendable () -> URL?
    let openVideoWithPlayer: @MainActor @Sendable (URL, URL) async throws -> Void
    let openVideoDefault: @MainActor @Sendable (URL) async throws -> Void

    nonisolated init(
        revealInFinder: @escaping @MainActor @Sendable (URL) async throws -> Void,
        preferredVideoPlayer: @escaping @MainActor @Sendable () -> URL?,
        openVideoWithPlayer: @escaping @MainActor @Sendable (URL, URL) async throws -> Void,
        openVideoDefault: @escaping @MainActor @Sendable (URL) async throws -> Void
    ) {
        self.revealInFinder = revealInFinder
        self.preferredVideoPlayer = preferredVideoPlayer
        self.openVideoWithPlayer = openVideoWithPlayer
        self.openVideoDefault = openVideoDefault
    }

    nonisolated init() {
        self.revealInFinder = { url in
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
        self.preferredVideoPlayer = {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.colliderli.iina")
        }
        self.openVideoWithPlayer = { url, player in
            let configuration = NSWorkspace.OpenConfiguration()
            _ = try await NSWorkspace.shared.open(
                [url],
                withApplicationAt: player,
                configuration: configuration
            )
        }
        self.openVideoDefault = { url in
            guard NSWorkspace.shared.open(url) else {
                throw MediaItemActionError.playerUnavailable
            }
        }
    }

    @MainActor
    func perform(_ target: ResolvedMediaItemAction) async throws {
        // Without `isDirectory`, `URL` looks at the disk to find out whether this is
        // a folder, and on the main thread that must never happen for a NAS path.
        let url = URL(fileURLWithPath: target.absolutePath, isDirectory: false)
        switch target.action {
        case .revealInFinder:
            try await reveal(url)
        case .openVideoExternally:
            if let player = preferredVideoPlayer() {
                do {
                    try await openVideoWithPlayer(url, player)
                    return
                } catch {
                    // Fall through to the system default handler when the
                    // preferred player is installed but cannot open the file.
                }
            }
            do {
                try await openVideoDefault(url)
            } catch {
                throw MediaItemActionError.playerUnavailable
            }
        }
    }

    @MainActor
    func revealFolder(atPath path: String) async throws {
        try await reveal(URL(fileURLWithPath: path, isDirectory: true))
    }

    @MainActor
    private func reveal(_ url: URL) async throws {
        do {
            try await revealInFinder(url)
        } catch {
            throw MediaItemActionError.actionFailed
        }
    }
}
