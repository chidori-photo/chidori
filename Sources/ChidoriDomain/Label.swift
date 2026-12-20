/// The closed set of five named color labels shared by folders and media items
/// (decision 0004 / domain invariant D8).
///
/// Raw values are stable domain/persistence identifiers. User-facing names are
/// produced at the presentation layer, where each label is shown by name as
/// well as color.
public enum Label: String, CaseIterable, Hashable, Sendable {
    case red
    case yellow
    case green
    case blue
    case purple
}
