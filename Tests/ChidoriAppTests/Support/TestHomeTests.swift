// No feature file: this is about the tests themselves (docs/CI.md, "A home folder
// for each run").

import Foundation
import TestHome
import Testing

/// The folders that code under test finds must not be the maintainer's. These
/// tests open none of them, and their messages name no path.
struct TestHomeTests {
    /// The real home, from the user database. No environment variable changes it.
    private static let realHome: String? = getpwuid(getuid()).map { user in
        URL(fileURLWithPath: String(cString: user.pointee.pw_dir)).resolvingSymlinksInPath().path
    }

    /// Where Foundation looks for a folder. An enum, so that a failed test names
    /// the folder and not its path.
    enum Folder: String, CaseIterable {
        case home, tilde, applicationSupport, caches, preferences

        var url: URL? {
            let files = FileManager.default
            switch self {
            case .home: return files.homeDirectoryForCurrentUser
            case .tilde: return URL(fileURLWithPath: ("~" as NSString).expandingTildeInPath)
            case .applicationSupport:
                return files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            case .caches: return files.urls(for: .cachesDirectory, in: .userDomainMask).first
            case .preferences:
                return files.urls(for: .libraryDirectory, in: .userDomainMask).first?
                    .appendingPathComponent("Preferences", isDirectory: true)
            }
        }

        /// Only compares paths.
        var isInRealHome: Bool {
            guard let realHome = TestHomeTests.realHome, let path = url?.resolvingSymlinksInPath().path
            else { return true }
            return path == realHome || path.hasPrefix(realHome + "/")
        }
    }

    @Test(arguments: Folder.allCases)
    func foldersAreNotInTheRealHome(folder: Folder) {
        // A constant, because #expect prints the parts of an expression, and so the path.
        let isInRealHome = folder.isInRealHome
        #expect(!isInRealHome, "Run the tests with `just test`, not `swift test`.")
    }

    /// macOS keeps the settings in the real home whatever Foundation says, unless
    /// the process can't reach the service that stores them.
    @Test func userDefaultsAreNotStoredInTheRealHome() {
        let isReachable = preferencesServiceIsReachable()
        #expect(!isReachable, "Run the tests with `just test`, not `swift test`.")
    }

    /// Also holds for code that finds the real home in another way.
    @Test func theRealLibraryFolderCannotBeChanged() {
        let isWritable = realLibraryIsWritable()
        #expect(!isWritable, "Run the tests with `just test`, not `swift test`.")
    }

    /// The NAS and every other disk. It only asks for the permission.
    @Test func theVolumesCannotBeRead() {
        let areReadable = volumesAreReadable()
        #expect(!areReadable, "Run the tests with `just test`, not `swift test`.")
    }
}
