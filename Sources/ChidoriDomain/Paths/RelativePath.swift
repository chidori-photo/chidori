import Foundation

/// Typed reasons an untrusted path cannot become a `RelativePath`.
public enum PathError: Error, Equatable, Sendable {
    case empty
    case absolute
    case containsNUL
    case currentOrParentComponent(String)
}

/// A path relative to the catalog's root folder.
///
/// Two forms are kept (decision 0007 / domain invariant D4):
/// - `displayPath` preserves the spelling the user and disk see. It is never
///   Unicode-normalized or lowercased.
/// - `canonicalKey` is built from Unicode NFC plus locale-independent case
///   folding with single `/` separators. Uniqueness and comparisons use it.
///
/// Only `/` is a separator. A backslash is a legal character in a macOS file
/// name and stays part of the name.
public struct RelativePath: Hashable, Sendable {
    /// The path with original component spelling and single `/` separators.
    public let displayPath: String

    /// The normalized comparison key (NFC, folded case, single `/` separators).
    public let canonicalKey: String

    /// The final path component, preserving its display spelling. It looks for the last `/` as
    /// `canonicalName` does.
    public var lastComponent: String {
        guard let slash = displayPath.utf8.lastIndex(of: UInt8(ascii: "/")) else {
            return displayPath
        }
        return String(displayPath[displayPath.utf8.index(after: slash)...])
    }

    /// The name part of `canonicalKey`. Two files have the same name, apart from
    /// case and Unicode form, if these are equal.
    ///
    /// It looks for the last `/` as a byte: as a `Character`, a slash followed
    /// by a combining mark would count as one other character.
    public var canonicalName: String {
        guard let slash = canonicalKey.utf8.lastIndex(of: UInt8(ascii: "/")) else {
            return canonicalKey
        }
        return String(canonicalKey[canonicalKey.utf8.index(after: slash)...])
    }

    /// The part of `canonicalKey` before the name, which is the canonical key of
    /// the folder. Empty if there is none.
    var canonicalFolder: String {
        guard let slash = canonicalKey.utf8.lastIndex(of: UInt8(ascii: "/")) else {
            return ""
        }
        return String(canonicalKey[..<slash])
    }

    /// The separator as a Unicode scalar, not a grapheme cluster.
    ///
    /// Swift `Character` groups a `/` with a following combining mark into one
    /// grapheme, so `raw.hasPrefix("/")` or `raw.split(separator: "/")` would
    /// miss that slash. Separators are therefore matched on `unicodeScalars`.
    private static let slash: Unicode.Scalar = "/"

    /// Parses a relative path from untrusted input.
    ///
    /// Repeated and trailing `/` separators are collapsed. The path is rejected
    /// when it is empty, starts with `/`, contains a NUL character, or uses
    /// `.` or `..` as a folder/file name.
    public init(_ raw: String) throws {
        guard !raw.isEmpty else {
            throw PathError.empty
        }
        guard raw.unicodeScalars.first != Self.slash else {
            throw PathError.absolute
        }
        guard !raw.utf8.contains(UInt8(0)) else {
            throw PathError.containsNUL
        }

        let components = Self.components(of: raw)
        guard !components.isEmpty else {
            throw PathError.empty
        }
        for component in components {
            try Self.validateComponent(component)
        }

        displayPath = components.joined(separator: "/")
        canonicalKey = components.map(Self.canonicalComponent).joined(separator: "/")
    }

    /// Parses a path like `init(_:)`, with the same result or error for every text, but quicker if
    /// it is directly inside `folder`. Whoever reads many paths mostly knows the folder already.
    ///
    /// `folder` was checked when it was made, so if the text is its path, one slash and one name,
    /// only that name is left to check and to fold. Anything else goes the usual way, so a wrong
    /// `folder` only costs time.
    public init(_ raw: String, inside folder: RelativePath) throws {
        let bytes = raw.utf8
        let slash = UInt8(ascii: "/")
        // Bytes, because `==` for strings calls two Unicode forms of a name equal, and because a
        // slash followed by a combining mark isn't a `Character` of its own.
        // `case let name = …` always matches: that is how a `guard` names a value between two conditions.
        guard bytes.starts(with: folder.displayPath.utf8),
              case let rest = bytes.dropFirst(folder.displayPath.utf8.count), rest.first == slash,
              case let name = rest.dropFirst(), !name.isEmpty, !name.contains(slash), !name.contains(0),
              case let component = String(Substring(name)), (try? Self.validateComponent(component)) != nil else {
            try self.init(raw)
            return
        }
        self.init(checked: raw, canonicalKey: folder.canonicalKey + "/" + Self.canonicalComponent(component))
    }

    /// Private, because it checks nothing. An `init` that calls another one can't set the
    /// properties itself.
    private init(checked displayPath: String, canonicalKey: String) {
        self.displayPath = displayPath
        self.canonicalKey = canonicalKey
    }

    /// Returns true when `self` is an immediate child of `parent`.
    ///
    /// Both the display spelling and canonical key are compared component by
    /// component using Unicode scalars, so a combining mark after `/` cannot
    /// hide a separator and a case-only or normalization-only parent spelling
    /// mismatch is rejected rather than silently accepted.
    public func isDirectChild(of parent: RelativePath) -> Bool {
        let childDisplay = Self.components(of: displayPath)
        let parentDisplay = Self.components(of: parent.displayPath)
        guard childDisplay.count == parentDisplay.count + 1,
              zip(childDisplay.dropLast(), parentDisplay)
                  .allSatisfy({ Self.scalarEqual($0, $1) }),
              let childName = childDisplay.last else {
            return false
        }
        let childCanonical = Self.components(of: canonicalKey)
        let parentCanonical = Self.components(of: parent.canonicalKey)
        return childCanonical.count == parentCanonical.count + 1
            // swift-mutation-testing:disable-next-line the display scalars above fix the same canonical components
            && Array(childCanonical.dropLast()) == parentCanonical
            // swift-mutation-testing:disable-next-line the display scalars above fix the same canonical components
            && childCanonical.last == Self.canonicalComponent(childName)
    }

    /// Whether both are directly in the same folder, which has to be spelled the same in both.
    func isInSameFolder(as other: RelativePath) -> Bool {
        let (folder, otherFolder) = (Self.components(of: displayPath), Self.components(of: other.displayPath))
        return folder.dropLast().elementsEqual(otherFolder.dropLast(), by: Self.scalarEqual)
    }

    /// Returns true when `self` is anywhere below `folder`, comparing canonical
    /// keys, so differences in case or Unicode form don't matter.
    public func isInside(_ folder: RelativePath) -> Bool {
        canonicalKey.utf8.starts(with: (folder.canonicalKey + "/").utf8)
    }

    /// Where this is once the folder `old` is at `new`: `new` for `old` itself. Nil if it is neither `old` nor
    /// inside it, as the two are spelled.
    public func moved(from old: RelativePath, to new: RelativePath) -> RelativePath? {
        // Bytes, because for a string, a slash and an accent after it are one character.
        let (bytes, oldBytes) = (displayPath.utf8, old.displayPath.utf8)
        let rest = bytes.dropFirst(oldBytes.count)
        guard bytes.starts(with: oldBytes), rest.isEmpty || rest.first == UInt8(ascii: "/") else { return nil }
        return try? RelativePath(new.displayPath + String(Substring(rest)))
    }

    /// Whether this folder comes before `other` in the folder tree: siblings by name, and
    /// each folder right before everything inside it. The window shows folders in this
    /// order and index jobs read them in it, so both use this rule.
    public func isBeforeInTree(_ other: RelativePath) -> Bool {
        // A slash has to come before every other character. Otherwise "A b" would come
        // between "A" and "A/c", because a space is smaller than a slash.
        canonicalKey.utf8.lexicographicallyPrecedes(other.canonicalKey.utf8) { first, second in
            let slash = UInt8(ascii: "/")
            return first != second && second != slash && (first == slash || first < second)
        }
    }

    /// Returns true when both paths have code-point-identical display spelling.
    ///
    /// Swift's `String ==` uses Unicode canonical equivalence, so NFC and NFD
    /// spellings compare equal even though they are distinct file names on a
    /// case-sensitive volume. Noticing a new spelling needs exact scalars.
    public func hasSameDisplaySpelling(as other: RelativePath) -> Bool {
        Self.scalarEqual(displayPath, other.displayPath)
    }

    /// Whether `otherName` is a second name for this path's last component: another
    /// spelling of the same name, differing only by case or Unicode form. Nil means
    /// there is no second name, which is always valid.
    public func isAnotherSpelling(_ otherName: String?) -> Bool {
        guard let otherName else { return true }
        return CanonicalText.folded(otherName) == CanonicalText.folded(lastComponent)
            && !Self.scalarEqual(otherName, lastComponent)
    }

    /// Compares two optional names by code points, like `hasSameDisplaySpelling`.
    static func isSameSpelling(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs, let rhs else {
            return lhs == nil && rhs == nil
        }
        return scalarEqual(lhs, rhs)
    }

    private static func scalarEqual(_ lhs: String, _ rhs: String) -> Bool {
        lhs.unicodeScalars.elementsEqual(rhs.unicodeScalars)
    }

    /// Splits any path, also an absolute one, on the `/` scalar itself, without
    /// checking it. Building each component from scalars preserves every code
    /// point (including NFD sequences), while repeated and trailing separators
    /// produce no empty component. Using `Character` splitting here would miss
    /// a slash followed by a combining mark.
    public static func components(of raw: String) -> [String] {
        var components: [String] = []
        var current = ""
        for scalar in raw.unicodeScalars {
            if scalar == Self.slash {
                if !current.isEmpty {
                    components.append(current)
                    current = ""
                }
            } else {
                current.unicodeScalars.append(scalar)
            }
        }
        if !current.isEmpty {
            components.append(current)
        }
        return components
    }

    /// Rejects the special relative-path components `.` and `..`.
    private static func validateComponent(_ component: String) throws {
        if component == "." || component == ".." {
            throw PathError.currentOrParentComponent(component)
        }
    }

    /// NFC-normalizes and case-folds one path component with the shared
    /// domain normalization rules.
    private static func canonicalComponent(_ component: String) -> String {
        CanonicalText.folded(component)
    }
}
