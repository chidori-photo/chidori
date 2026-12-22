import Foundation
import ChidoriServices

/// The temporary copy on the Mac and the backup folder on the NAS. Not
/// implemented yet.
public struct SystemBackupFileStore: BackupFileStore {
    public init(temporaryDirectory: URL = FileManager.default.temporaryDirectory) {}

    public func makeTemporaryFolder() throws -> String { "" }
    public func removeTemporaryFolder(atPath path: String) throws {}
    public func readTemporaryFile(atPath path: String, from offset: Int64, count: Int) throws -> Data { Data() }
    public func openBackupFolder(on mount: VolumeMount) throws -> [String] { [] }
    public func write(_ data: Data, to name: String, at offset: Int64, on mount: VolumeMount) throws {}
    public func read(_ name: String, from offset: Int64, count: Int, on mount: VolumeMount) throws -> Data { Data() }
    public func rename(_ name: String, to newName: String, on mount: VolumeMount) throws {}
    public func remove(_ name: String, on mount: VolumeMount) throws {}

    static func error(_ code: Int32) -> CatalogBackupError { .tookTooLong }
}
