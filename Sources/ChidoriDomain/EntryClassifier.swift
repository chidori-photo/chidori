// Stub entry points for filename classification; implementation follows tests.

public enum EntryClassifier {
    public static func isJunk(name: String) -> Bool {
        false
    }

    public static func mediaKind(forFileName name: String) -> MediaKind {
        .unsupported
    }
}
