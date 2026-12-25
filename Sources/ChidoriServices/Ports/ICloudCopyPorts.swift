import Foundation

/// Why there is no new copy in iCloud Drive. The backup on the NAS is never
/// affected.
public enum ICloudCopyError: Error, Equatable, Sendable {
    /// iCloud Drive is off, or nobody is signed in.
    case unavailable
    /// chidori may not use iCloud Drive.
    case noPermission
    case macFull
    /// The catalog couldn't be copied on the Mac, so there was nothing to put into
    /// iCloud Drive.
    case catalog(CatalogBackupError)
    /// Any other problem with the folder in iCloud Drive.
    case failed
}

/// How far macOS is with uploading a file.
public enum ICloudUpload: Equatable, Sendable {
    case done
    /// Not yet, for example because the Mac is offline.
    case waiting
    /// iCloud has no space left.
    case iCloudFull
    case failed
}

public struct ICloudFile: Equatable, Sendable {
    public let name: String
    public let upload: ICloudUpload

    public init(name: String, upload: ICloudUpload) {
        self.name = name
        self.upload = upload
    }
}

/// Port for chidori's own folder in iCloud Drive.
///
/// The folder is on the Mac, and macOS uploads what is in it. Every call can block
/// while macOS is busy with iCloud. All throw `ICloudCopyError`.
public protocol ICloudCopyStore: Sendable {
    /// The files in the folder, or none if the folder doesn't exist yet.
    func files() throws -> [ICloudFile]
    /// Puts a copy of a file on the Mac into the folder and creates the folder if
    /// needed. The copy appears complete or not at all. Fails if there already is
    /// something with that name.
    func add(fileAtPath path: String, as name: String) throws
    /// Where a file of the folder is on the Mac. Looks at nothing.
    func path(of name: String) -> String
    /// Removes a file. A folder with that name stays.
    func remove(_ name: String) throws
}
