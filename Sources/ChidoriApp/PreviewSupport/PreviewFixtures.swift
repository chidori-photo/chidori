#if DEBUG
import Foundation
import SwiftUI
import ChidoriDomain
import ChidoriServices

/// Failures while constructing synthetic preview fixtures.
enum PreviewFixtureError: Error, CustomStringConvertible {
    case invalidConstant(String)
    case missingFolder(String)

    var description: String {
        switch self {
        case .invalidConstant(let name):
            return "Invalid preview fixture constant: \(name)"
        case .missingFolder(let choice):
            return "Missing preview fixture folder: \(choice)"
        }
    }
}

/// Diagnostic shown instead of a view when a preview fixture cannot be built.
struct PreviewFixtureErrorView: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.role(.explanation))
            .foregroundStyle(.red)
            .multilineTextAlignment(.leading)
            .padding(16)
    }
}

/// Debug-only synthetic fixtures for SwiftUI previews.
///
/// Everything here is in-memory and synthetic: an ephemeral SQLite catalog,
/// fake ports, in-memory cache storage and generated JPEG thumbnails. Previews
/// never read the real catalog, a mounted volume, the NAS or the user's
/// thumbnail cache/settings.
enum PreviewFixtures {
    enum FolderChoice: String {
        case photos
        case videos
        case archive
        case emptyFolder
        case missingFolder
    }

    /// A long and a short name of the user's own. The other labels are called by their color.
    static let ownLabelText: ColorLabelText = {
        let own = [(ChidoriDomain.Label.blue, "To print for the grandparents"), (.green, "Done")]
        return ColorLabelText(names: own.reduce(LabelNames()) { names, own in
            (try? names.naming(own.0, LabelName(own.1))) ?? names
        })
    }()

    static let backupFolder: FolderLocation? = {
        guard let identity = VolumeIdentity(networkServer: "server", share: "share"),
              let path = try? RelativePath("backups/chidori") else {
            return nil
        }
        return FolderLocation(volumeIdentity: identity, relativePath: path)
    }()

    static let overdueCatalogBackupStatus = CatalogBackupStatus(
        folder: backupFolder,
        lastBackup: Date(timeIntervalSince1970: 1_700_000_000),
        isOverdue: true,
        failure: .notConnected
    )
}
#endif
