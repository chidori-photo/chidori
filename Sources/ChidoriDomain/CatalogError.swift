// Stub entry point for catalog errors; implementation follows the failing tests.

public enum CatalogError: Error, Equatable, Sendable {
    case rootFolderAlreadyExists
    case storageFailure
    case invalidStoredData
}
