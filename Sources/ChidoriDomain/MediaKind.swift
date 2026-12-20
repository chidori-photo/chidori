// Stub entry point for media kinds; implementation follows the failing tests.

public enum MediaKind: String, CaseIterable, Hashable, Sendable {
    case photo
    case video
    case unsupported
}
