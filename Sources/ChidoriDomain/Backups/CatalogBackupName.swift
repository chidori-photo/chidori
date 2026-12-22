import Foundation

/// The file name of one catalog backup. Not implemented yet.
public struct CatalogBackupName: Hashable, Sendable {
    public let time: Date
    public let catalogNumber: Int

    public init(time: Date, catalogNumber: Int) {
        self.time = time
        self.catalogNumber = catalogNumber
    }

    public init(time: Date, catalogNumber: Int, notUsedIn existing: [CatalogBackupName]) {
        self.init(time: time, catalogNumber: catalogNumber)
    }

    public init?(fileName: String) { nil }

    public var fileName: String { "\(time.timeIntervalSince1970)" }

    public func unfinishedFileName(id: UUID) -> String { fileName }

    public static func isUnfinished(fileName: String) -> Bool { false }

    public static func outdated(
        among existing: [CatalogBackupName],
        after new: CatalogBackupName,
        keeping count: Int = 5
    ) -> [CatalogBackupName] { [] }
}
