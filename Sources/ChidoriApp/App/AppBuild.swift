import Foundation

/// Whether this process is the installed release or a development build.
///
/// Only the release may open the real catalog, thumbnail cache and settings
/// (decision 0018). Everything else, such as `just run`, the tests and Xcode
/// previews, is a development build with its own.
public enum AppBuild: Equatable, Sendable {
    case release
    case development

    /// The bundle identifier that makes a build the release.
    ///
    /// A bundle identifier is the `CFBundleIdentifier` in the `Info.plist` of
    /// an `.app` folder. Only `just release` may set this one. Changing it
    /// would also leave the release's settings behind, because macOS stores
    /// them under this name.
    static let releaseBundleIdentifier = "io.github.chidori-photo.chidori"

    /// The kind of build that is running now.
    ///
    /// `swift run` starts a plain executable without an `Info.plist`, so its
    /// bundle identifier is nil.
    ///
    /// The settings need no rule of their own. `UserDefaults.standard` stores
    /// them under the bundle identifier, or under the process name ("Chidori")
    /// when there is none. Only a release that isn't installed shares them: it
    /// has the release's identifier, but opens the development catalog. So
    /// `scripts/build-app.sh` only builds one for `just release`.
    public static let current = AppBuild(
        bundleIdentifier: Bundle.main.bundleIdentifier,
        location: Bundle.main.bundleURL
    )

    /// Where `just release` installs the app.
    static let installedPath = "/Applications/Chidori.app"

    /// Both have to match exactly, so a build that doesn't say what it is can't
    /// open the real catalog by mistake. Neither can one that was made like a
    /// release but not installed, for example to look at its icon: it may
    /// contain unfinished work, and nothing backed up the catalog for it.
    ///
    /// - Parameter location: The `.app` folder the process was started from.
    init(bundleIdentifier: String?, location: URL) {
        let isInstalled = location.standardizedFileURL.path == Self.installedPath
        self = bundleIdentifier == Self.releaseBundleIdentifier && isInstalled
            ? .release
            : .development
    }

    /// The build's folder under both Application Support and Caches.
    ///
    /// `scripts/release.sh` backs up the release's catalog from this folder, so
    /// change both together.
    var directoryName: String {
        switch self {
        case .release: "Chidori"
        case .development: "Chidori Dev"
        }
    }

    /// Whether this build backs up its catalog to the NAS. A development build
    /// never writes there, and its catalog can be made again.
    var backsUpCatalog: Bool { self == .release }

    /// The version and catalog number the About window shows.
    ///
    /// - Parameter version: The version in the app's `Info.plist`, or nil if it
    ///   has none, like the plain executable `swift run` starts.
    func versionText(version: String?, catalogNumber: Int) -> String {
        // The comma means "and": it is the release, and it has a version.
        if self == .release, let version {
            return "\(version), catalog v\(catalogNumber)"
        }
        return "Development build, catalog v\(catalogNumber)"
    }

    /// The main window's title, which tells the two apart when both are open.
    ///
    /// - Parameter folder: The name of the open folder. Without one, the window
    ///   has the app's name.
    func windowTitle(folder: String? = nil) -> String {
        switch self {
        case .release: folder ?? "chidori"
        case .development: "\(folder ?? "chidori") – Development build"
        }
    }

    /// The title before the window knows what it shows.
    public var windowTitle: String { windowTitle(folder: nil) }
}
