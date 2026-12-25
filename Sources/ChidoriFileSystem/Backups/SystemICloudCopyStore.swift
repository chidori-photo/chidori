import Darwin
import Foundation
import ChidoriServices

/// The folder "Chidori Backups" in iCloud Drive.
///
/// iCloud Drive is an ordinary folder in the user's Library, which macOS keeps in
/// sync. An app needs no iCloud entitlement to use it that way.
public struct SystemICloudCopyStore: ICloudCopyStore {
    public static let folderName = "Chidori Backups"

    private let drive: URL
    private let isSignedIn: @Sendable () -> Bool
    private var folder: URL { drive.appendingPathComponent(Self.folderName, isDirectory: true) }

    /// - Parameters:
    ///   - drive: The top of iCloud Drive.
    ///   - isSignedIn: Whether iCloud Drive is on. Its folder can still be there
    ///     after signing out, and nothing in it would ever be uploaded.
    public init(
        drive: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true),
        isSignedIn: @escaping @Sendable () -> Bool = { FileManager.default.ubiquityIdentityToken != nil }
    ) {
        self.drive = drive
        self.isSignedIn = isSignedIn
    }

    public func files() throws -> [ICloudFile] {
        try requireDrive()
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey, .ubiquitousItemIsUploadedKey, .ubiquitousItemUploadingErrorKey,
        ]
        do {
            return try FileManager.default
                .contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
                .compactMap { url in
                    // One that was removed meanwhile has no values.
                    guard let values = try? url.resourceValues(forKeys: keys),
                          values.isRegularFile == true else {
                        return nil
                    }
                    return ICloudFile(name: url.lastPathComponent, upload: Self.upload(
                        isUploaded: values.ubiquitousItemIsUploaded, error: values.ubiquitousItemUploadingError
                    ))
                }
        } catch CocoaError.fileReadNoSuchFile {
            return []
        } catch CocoaError.fileReadNoPermission {
            throw ICloudCopyError.noPermission
        } catch {
            throw ICloudCopyError.failed
        }
    }

    public func add(fileAtPath path: String, as name: String) throws {
        try requireDrive()
        if mkdir(folder.path, 0o755) != 0, errno != EEXIST {
            throw Self.error(errno)
        }
        // A clone shares the file's blocks, so it takes no time and no space, and
        // iCloud never sees half a file. It needs both on the same volume, as
        // the temporary folder and the user's Library are.
        guard clonefile(path, folder.appendingPathComponent(name).path, 0) == 0 else {
            throw Self.error(errno)
        }
    }

    public func path(of name: String) -> String {
        folder.appendingPathComponent(name, isDirectory: false).path
    }

    public func remove(_ name: String) throws {
        try requireDrive()
        // Unlike `FileManager.removeItem`, this never removes a folder.
        guard unlink(folder.appendingPathComponent(name).path) == 0 else {
            throw Self.error(errno)
        }
    }

    private func requireDrive() throws {
        guard isSignedIn(), FileManager.default.fileExists(atPath: drive.path) else {
            throw ICloudCopyError.unavailable
        }
    }

    /// - Parameter isUploaded: Nil while macOS hasn't noticed the file yet.
    static func upload(isUploaded: Bool?, error: NSError?) -> ICloudUpload {
        if isUploaded == true {
            return .done
        }
        guard let error else {
            return .waiting
        }
        return switch (error.domain, error.code) {
        case (NSCocoaErrorDomain, NSUbiquitousFileNotUploadedDueToQuotaError): .iCloudFull
        // The Mac is offline. macOS goes on by itself.
        case (NSCocoaErrorDomain, NSUbiquitousFileUbiquityServerNotAvailable): .waiting
        default: .failed
        }
    }

    private static func error(_ code: Int32) -> ICloudCopyError {
        switch code {
        case ENOSPC, EDQUOT: .macFull
        case EACCES, EPERM: .noPermission
        default: .failed
        }
    }
}
