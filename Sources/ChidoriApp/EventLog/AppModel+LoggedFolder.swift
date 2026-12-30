import ChidoriDomain
import ChidoriServices

/// Why the folder of an entry of the event log can't be shown.
enum LoggedFolderProblem: Equatable {
    /// The library isn't open yet, or can't be opened.
    case noLibrary
    /// It is gone, or has another name by now. The entry has the path that it had then.
    case gone(name: String)
}

extension AppModel {
    /// Opens the folder of an entry in the library's window, which comes to the front. If the folder is
    /// open or opening already, nothing else happens there.
    ///
    /// - Parameter showWindow: Also opens the window if it was closed (`LibraryAppDelegate.showWindow`).
    /// - Returns: Nil if the folder is there.
    func showLoggedFolder(_ logged: LoggedFolder, showWindow: () -> Void) -> LoggedFolderProblem? {
        guard hasLibrary else { return .noLibrary }
        guard let path = try? RelativePath(logged.path), let folder = folderList.folder(at: path) else {
            return .gone(name: logged.name)
        }
        showWindow()
        if selectedSource != .folder(folder.id) {
            Task { await selectFolder(folder.id) }
        }
        return nil
    }
}

extension LoggedFolder {
    /// The last part of its path.
    var name: String { RelativePath.components(of: path).last ?? path }
}
