import AppKit
import Quartz
import ChidoriDomain
import ChidoriServices

/// System adapter for Quick Look, Reveal in Finder and external video opening.
///
/// All AppKit calls run on the main actor; catalog lookup, mount resolution
/// and the file probe happen before this performer is called off the main
/// actor. The injected closures make the adapter testable without opening
/// windows or launching apps.
struct SystemMediaItemActionPerformer: MediaItemActionPerforming {
    let quickLook: @MainActor @Sendable (URL) async throws -> Void
    let revealInFinder: @MainActor @Sendable (URL) async throws -> Void
    let preferredVideoPlayer: @MainActor @Sendable () -> URL?
    let openVideoWithPlayer: @MainActor @Sendable (URL, URL) async throws -> Void
    let openVideoDefault: @MainActor @Sendable (URL) async throws -> Void

    nonisolated init(
        quickLook: @escaping @MainActor @Sendable (URL) async throws -> Void,
        revealInFinder: @escaping @MainActor @Sendable (URL) async throws -> Void,
        preferredVideoPlayer: @escaping @MainActor @Sendable () -> URL?,
        openVideoWithPlayer: @escaping @MainActor @Sendable (URL, URL) async throws -> Void,
        openVideoDefault: @escaping @MainActor @Sendable (URL) async throws -> Void
    ) {
        self.quickLook = quickLook
        self.revealInFinder = revealInFinder
        self.preferredVideoPlayer = preferredVideoPlayer
        self.openVideoWithPlayer = openVideoWithPlayer
        self.openVideoDefault = openVideoDefault
    }

    nonisolated init() {
        self.quickLook = { url in
            try QuickLookPreviewPresenter.shared.present(url: url)
        }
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
        let url = URL(fileURLWithPath: target.absolutePath)
        switch target.action {
        case .quickLook:
            do {
                try await quickLook(url)
            } catch {
                throw MediaItemActionError.actionFailed
            }
        case .revealInFinder:
            do {
                try await revealInFinder(url)
            } catch {
                throw MediaItemActionError.actionFailed
            }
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
}

/// Retains the active Quick Look panel data source while the panel is shown.
@MainActor
final class QuickLookPreviewPresenter: NSObject, @preconcurrency QLPreviewPanelDataSource {
    static let shared = QuickLookPreviewPresenter()
    private var previewURL: URL?

    func present(url: URL) throws {
        guard let panel = QLPreviewPanel.shared() else {
            throw MediaItemActionError.actionFailed
        }
        previewURL = url
        panel.dataSource = self
        panel.delegate = self
        panel.currentPreviewItemIndex = 0
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel) -> Int {
        previewURL == nil ? 0 : 1
    }

    func previewPanel(
        _ panel: QLPreviewPanel,
        previewItemAt index: Int
    ) -> any QLPreviewItem {
        guard let previewURL else {
            return NSURL(fileURLWithPath: "")
        }
        return previewURL as NSURL
    }
}
