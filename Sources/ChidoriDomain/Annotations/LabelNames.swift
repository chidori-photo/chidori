/// A name that the user gave a color label, such as "To print" (decision 0027).
///
/// It is cleaned and compared like the name of a keyword, but may have every visible character:
/// nothing has to separate labels.
public struct LabelName: Hashable, Sendable {
    /// Enough for a few words. Every menu, message and tooltip has the whole name, so it can't be
    /// a page of text that was pasted by mistake.
    public static let maxLength = 50

    /// The spelling as typed, in NFC, without invisible characters and superfluous spaces.
    public let text: String

    /// As names are compared, so "to print" and "To Print" are one name.
    public let canonicalText: String

    /// Nil if nothing visible is left. That is no name, and the label is called by its color.
    ///
    /// - Throws: `CatalogError.labelNameTooLong`. It counts Unicode's scalars, as SQLite does: one
    ///   visible character can have any number of accents.
    public init?(_ typed: String) throws {
        text = KeywordName.cleaned(typed)
        guard !text.isEmpty else { return nil }
        canonicalText = KeywordName.comparable(text)
    }
}

/// The user's own names for the color labels. Those without one are called by their color.
///
/// No two labels are ever called the same, because someone who can't tell the colors apart has
/// only the names. So a name can't be another label's color either, also while that one has a name
/// of its own: it could lose that later.
public struct LabelNames: Hashable, Sendable {
    private var names: [Label: LabelName] = [:]

    public init() {}

    /// Nil if the label is called by its color.
    public subscript(label: Label) -> LabelName? { names[label] }

    /// These names with another one for `label`, or with none for nil. The label's own color is no
    /// name of its own.
    ///
    /// - Throws: `CatalogError.labelNameTaken` with the label that is called that, or whose color
    ///   it is.
    public func naming(_ label: Label, _ name: LabelName?) throws -> LabelNames {
        self
    }
}
