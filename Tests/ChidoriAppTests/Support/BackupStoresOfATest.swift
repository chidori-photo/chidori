import Foundation
import ChidoriFileSystem
@testable import ChidoriApp

extension CatalogBackupStores {
    /// The real adapters with folders of one test: temporary files go directly into `directory`, and
    /// iCloud Drive is "icloud" in it, if the test makes that folder.
    static func inside(_ directory: URL, isSignedIn: Bool = false) -> CatalogBackupStores {
        CatalogBackupStores(
            files: SystemBackupFileStore(temporaryDirectory: directory),
            iCloud: SystemICloudCopyStore(
                drive: directory.appendingPathComponent("icloud"), isSignedIn: { isSignedIn }))
    }
}
