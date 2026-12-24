import Foundation

/// Shared normalization for comparison keys.
///
/// NFC composes canonically equivalent Unicode spellings, and case folding
/// uses a fixed POSIX locale so results never depend on the user's system
/// locale. This is the same rule decisions 0007 and 0013 require for paths and
/// volume identities.
public enum CanonicalText {
    private static let caseFoldLocale = Locale(identifier: "en_US_POSIX")

    public static func folded(_ value: String) -> String {
        let nfc = value.precomposedStringWithCanonicalMapping
        let folded = nfc.folding(options: [.caseInsensitive], locale: caseFoldLocale)
        return folded.precomposedStringWithCanonicalMapping
    }

    /// The same without accents, only for searching. Names that differ by an accent
    /// are different ones.
    static func foldedWithoutAccents(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: caseFoldLocale)
            .precomposedStringWithCanonicalMapping
    }
}
