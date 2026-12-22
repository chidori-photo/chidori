import Foundation

/// Whether this process is the installed release or a development build.
public enum AppBuild: Equatable, Sendable {
    case release
    case development

    /// The kind of build that is running now.
    public static let current = AppBuild(bundleIdentifier: Bundle.main.bundleIdentifier)

    init(bundleIdentifier: String?) {
        self = .release
    }

    /// The build's folder under both Application Support and Caches.
    var directoryName: String {
        "Chidori"
    }

    /// The main window's title.
    public var windowTitle: String {
        "chidori"
    }
}
