/// The closed set of media kinds stored for every indexed item
/// (decision 0001 / domain invariant D5).
///
/// Raw values are the stable identifiers persisted in the catalog. `photo`
/// covers supported stills, `video` covers supported video containers, and
/// `unsupported` keeps other non-junk files visible as generic tiles.
public enum MediaKind: String, CaseIterable, Hashable, Sendable {
    case photo
    case video
    case unsupported

    /// Whether the user can give such an item keywords. chidori doesn't show unsupported
    /// files, so they get none (decision 0021).
    public var canGetKeywords: Bool { self != .unsupported }
}
