#if DEBUG
@testable import ChidoriApp

/// Collects what the app hands to macOS for VoiceOver to say. Only for tests in
/// `WindowTests`, which run one after another.
@MainActor
final class RecordedAnnouncements {
    private var texts: [String] = []

    init() {
        Announcement.onPost = { [weak self] in self?.texts.append($0) }
    }

    /// What was said since the last call, once the window has come to rest.
    func said(in app: HostedApp) async -> [String] {
        await app.settle()
        defer { texts = [] }
        return texts
    }

    func stop() {
        Announcement.onPost = nil
    }
}
#endif
