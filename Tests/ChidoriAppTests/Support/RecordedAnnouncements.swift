#if DEBUG
@testable import ChidoriApp

/// Collects what the app hands to macOS for VoiceOver to say. Only for tests in
/// `WindowTests`, which run one after another.
@MainActor
final class RecordedAnnouncements {
    private var texts: [String] = []

    private let delay = Announcement.delay

    init() {
        // What an earlier test left.
        Announcement.flush()
        // Only `said` ends the wait, so a busy Mac can't split what belongs together.
        Announcement.delay = .seconds(86_400)
        Announcement.onPost = { [weak self] in self?.texts.append($0) }
    }

    /// What was said since the last call, once the window has come to rest.
    func said(in app: HostedApp) async -> [String] {
        await app.settle()
        return said()
    }

    /// The same for what another window has said by now.
    func said() -> [String] {
        Announcement.flush()
        defer { texts = [] }
        return texts
    }

    func stop() {
        Announcement.flush()
        Announcement.delay = delay
        Announcement.onPost = nil
    }
}
#endif
