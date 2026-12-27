import Foundation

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

    /// As names are compared, so "to print" and "To Print" are one name. Letters that only look
    /// different are the same too, such as full-width ones and the bold ones that websites make for
    /// headlines (NFKC). Similar letters of other alphabets aren't (decision 0027).
    public let canonicalText: String

    /// Nil if nothing visible is left. That is no name, and the label is called by its color.
    ///
    /// - Throws: `CatalogError.labelNameTooLong`. It counts Unicode's scalars, as SQLite does: one
    ///   visible character can have any number of accents.
    public init?(_ typed: String) throws {
        text = KeywordName.cleaned(typed)
        guard !text.isEmpty else { return nil }
        guard text.unicodeScalars.count <= Self.maxLength else { throw CatalogError.labelNameTooLong }
        var visible = String.UnicodeScalarView()
        visible.append(contentsOf: text.precomposedStringWithCompatibilityMapping.unicodeScalars.filter {
            // Nobody could tell two names apart by these. `cleaned` keeps some, for emoji.
            !$0.properties.isDefaultIgnorableCodePoint
        })
        canonicalText = KeywordName.comparable(String(visible))
    }
}

/// The user's own names for the color labels. Those without one are called by their color.
///
/// No two labels are ever called the same, because someone who can't tell the colors apart has
/// only the names. So a name can't be another label's color either, also while that one has a name
/// of its own: it could lose that later.
public struct LabelNames: Hashable, Sendable {
    /// What the choice without a label is called, as names are compared.
    private static let noLabel = "no label"

    private var names: [Label: LabelName] = [:]

    public init() {}

    /// Nil if the label is called by its color.
    public subscript(label: Label) -> LabelName? { names[label] }

    /// These names with another one for `label`, or with none for nil. The label's own color is no
    /// name of its own.
    ///
    /// - Throws: `CatalogError.labelNameTaken` with the label that is called that, or whose color
    ///   it is, and `labelNameMeansNone`.
    public func naming(_ label: Label, _ name: LabelName?) throws -> LabelNames {
        var changed = self
        changed.names[label] = nil
        guard let name else { return changed }
        guard name.canonicalText != Self.noLabel else { throw CatalogError.labelNameMeansNone }
        // The stable identifier of a label is the English word for its color.
        if let color = Label(rawValue: name.canonicalText) {
            guard color == label else { throw CatalogError.labelNameTaken(by: color) }
            return changed
        }
        // Compared by their canonical form, and in a fixed order.
        if let other = Label.allCases.first(where: { changed.names[$0]?.canonicalText == name.canonicalText }) {
            throw CatalogError.labelNameTaken(by: other)
        }
        changed.names[label] = name
        return changed
    }
}
