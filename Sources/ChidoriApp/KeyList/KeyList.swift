import SwiftUI
import ChidoriDomain
import ChidoriServices

/// All keys of chidori, for the window that lists them. Menu items and views declare their keys
/// themselves, and `KeyListTests` compares this list with the menus.
///
/// What a key does is called as in the menu that has it, or else as in docs/design/keyboard.md. Keys
/// that work in every Mac app, such as ⌘C and ⌘W, aren't here.
enum KeyList {
    struct Group: Identifiable {
        let name: String
        /// What goes for all of it.
        var note: String?
        /// Whether each key works with Shift too, as the note says.
        var worksWithShift = false
        var rows: [Row]

        var id: String { name }
    }

    struct Row: Identifiable {
        let action: String
        let keys: [KeyboardShortcut]
        /// Whether the keys follow each other, so that the first and the last one say it.
        var isRange = false
        /// The one that the row is about, for its dot.
        var label: ChidoriDomain.Label?

        init(_ action: String, _ keys: KeyboardShortcut...) {
            self.action = action
            self.keys = keys
        }

        init(_ action: String, from first: Int, to last: Int, modifiers: EventModifiers = []) {
            self.action = action
            keys = (first...last).map { KeyboardShortcut(KeyEquivalent(Character("\($0)")), modifiers: modifiers) }
            isRange = true
        }

        init(_ label: ChidoriDomain.Label?, called action: String, _ key: KeyboardShortcut) {
            self.action = action
            keys = [key]
            self.label = label
        }

        /// No two rows of a group do the same.
        var id: String { action }

        /// Such as "E, Return or Space" and "1 – 5".
        var keyText: String {
            let symbols = keys.map(\.symbol)
            guard let last = symbols.last, symbols.count > 1 else { return symbols.first ?? "" }
            return isRange
                ? "\(symbols[0]) – \(last)" : "\(symbols.dropLast().joined(separator: ", ")) or \(last)"
        }
    }

    /// - Parameter labels: It knows the user's names for the color labels.
    static func groups(labels: ColorLabelText) -> [Group] {
        [
            Group(
                name: "Rate and label", note: "With ⇧, chidori also goes to the next photo.", worksWithShift: true,
                rows: [
                    Row("1 to 5 stars", from: 1, to: 5),
                    Row(RatingText.name(for: .rejected), .plain("x")),
                    Row(RatingText.name(for: .unrated), .plain("0")),
                    Row(.red, called: labels.labelText(for: .red), .plain("6")),
                    Row(.yellow, called: labels.labelText(for: .yellow), .plain("7")),
                    Row(.green, called: labels.labelText(for: .green), .plain("8")),
                    Row(.blue, called: labels.labelText(for: .blue), .plain("9")),
                    Row(.purple, called: labels.labelText(for: .purple), .plain("p")),
                    Row(nil, called: labels.labelText(for: nil), .plain("u")),
                ]),
            Group(name: "Select and undo", rows: [
                Row("Select All", .init("a")),
                Row("Select None", .init("d")),
                Row("Select None, in the grid", .plain(.escape)),
                Row("Select Only Active Photo", .init("d", modifiers: [.shift, .command])),
                Row("Deselect Active Photo", .plain("/")),
                Row("Select more or fewer photos, in the grid",
                    .init(.leftArrow, modifiers: .shift), .init(.rightArrow, modifiers: .shift),
                    .init(.upArrow, modifiers: .shift), .init(.downArrow, modifiers: .shift)),
                Row("Undo", .init("z")),
                Row("Redo", .init("z", modifiers: [.shift, .command])),
                Row("Repeat the last label, rating or keywords", .init("y")),
            ]),
            Group(name: "Grid and Loupe view", rows: [
                Row("Grid", .plain("g"), .plain(.escape)),
                Row("Loupe", .plain("e"), .plain(.return), .plain(.space)),
                Row("Zoom between fit and the level used last", .plain("z"), .plain(.space)),
                Row("Zoom In", .init("="), .plain("=")),
                Row("Zoom Out", .init("-"), .plain("-")),
                Row("Larger Thumbnails", .init("="), .plain("=")),
                Row("Smaller Thumbnails", .init("-"), .plain("-")),
                Row("Previous Photo", .plain(.leftArrow)),
                Row("Next Photo", .plain(.rightArrow)),
                Row("Photo above or below, in the grid", .plain(.upArrow), .plain(.downArrow)),
                Row("First Photo", .plain(.home)),
                Row("Last Photo", .plain(.end)),
                Row("Scroll the grid by what is in view", .plain(.pageUp), .plain(.pageDown)),
                Row(MediaItemBrowserAction.revealInFinder.title, .init("r")),
                Row(MediaItemBrowserAction.openVideoExternally.title, .init("o", modifiers: [.shift, .command])),
            ]),
            Group(name: "Keywords", rows: [
                Row(KeywordText.addTitle(for: 1), .init("k")),
                Row("Add one of the nine keywords used last", from: 1, to: 9, modifiers: .option),
                Row("Add or Remove the Chosen Keyword", .init("k", modifiers: .shift)),
                Row("Choose Keyword for Shift-K…", .init("k", modifiers: [.option, .shift, .command])),
                Row("Go to Keyword List", .init("k", modifiers: [.shift, .command])),
                Row("Delete Keyword…", .init(.delete)),
            ]),
            Group(name: "Filter", rows: [
                Row("Show or Hide Filter Bar", .plain("\\")),
                Row("Filter by Keyword…", .init("f")),
            ]),
            Group(name: "Collections", rows: [
                Row(CollectionText.new, .init("n")),
                Row("Delete Smart Collection…", .init(.delete)),
                Row("Edit the rules of the open smart collection", .plain(.return)),
                Row("Go to the controls of a rule", .plain(.return)),
                Row("Move a rule within its group",
                    .init(.upArrow, modifiers: .option), .init(.downArrow, modifiers: .option)),
                Row("Take a rule out of its group", .init(.leftArrow, modifiers: .option)),
                Row("Put a rule into the group above it", .init(.rightArrow, modifiers: .option)),
                Row("Remove a rule", .plain(.delete)),
                Row("Save the rules", CollectionEditorView.saveKey),
            ]),
            Group(name: "Library", rows: [
                Row("Index or Reindex Folder", .init("i")),
                Row(LibraryIndexAction.chooseFolders.title, .init("i", modifiers: [.shift, .command])),
                Row("Pause or Resume Indexing", .init("p", modifiers: [.control, .command])),
                Row(LibraryStatusControl.stopRescan.title, .init(".")),
                Row(LibraryStatusControl.abandon.title, .init(.delete, modifiers: [.shift, .command])),
                Row(LibraryIndexAction.checkForChanges.title, .init("r", modifiers: [.option, .command])),
                Row("Index Details", LibraryCommands.detailsShortcut),
            ]),
            Group(name: "Panels and window", rows: [
                Row("Show or Hide Sidebar", .plain(.f7)),
                Row("Show or Hide Filmstrip", .plain(.f6)),
                Row("Show or Hide Right Panel", .plain(.f8)),
                Row(KeyListButton.title, KeyListButton.key),
            ]),
            Group(
                name: "While typing in a field", note: "Letters, digits and signs only type text there.",
                rows: [
                    Row("Go through the suggestions or the Keyword List", .plain(.upArrow), .plain(.downArrow)),
                    Row("Add the chosen suggestion, or else the text as typed", .plain(.return)),
                    Row("Go through the keywords of the selection, in the empty field",
                        .plain(.upArrow), .plain(.downArrow)),
                    Row("Remove the chosen keyword from the selection", .plain(.delete)),
                    Row("Give the chosen keyword to all selected photos", .plain(.return)),
                    Row("Add or remove the keyword highlighted in the Keyword List", .plain(.return)),
                    Row("Filter by the highlighted keyword alone, or no longer", .init(.return, modifiers: .option)),
                    Row("Open or close the highlighted keyword, in the empty field", .plain(.rightArrow), .plain(.leftArrow)),
                    Row("Give the keyboard back to the photos", .plain(.escape)),
                ]),
        ]
    }
}

// MARK: - Finding a row

extension [KeyList.Group] {
    /// What fits the search, in the groups that have something. Everything without a search.
    ///
    /// A row fits if each word begins one of its action, or if all of it names one of its keys.
    func matching(_ search: String) -> [KeyList.Group] {
        let words = search.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return self }
        let named = NamedKey(search)
        return compactMap { group in
            var group = group
            group.rows = group.rows.filter { row in
                let actionWords = row.action.split { !$0.isLetter && !$0.isNumber }
                // "8" and also "3 stars", which one row has together with the others.
                let fits = words.allSatisfy { word in
                    row.keys.contains { $0.modifiers.isEmpty && $0.names.contains(word.lowercased()) }
                        || actionWords.contains {
                            $0.range(of: word, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
                        }
                }
                return fits || row.keys.contains { key in
                    named.fits(key) || group.worksWithShift && named.fits(.init(key.key, modifiers: .shift))
                }
            }
            return group.rows.isEmpty ? nil : group
        }
    }
}

/// A key as somebody types it into the search: "⌘K", "command k", "shift-k", or only a part of it.
private struct NamedKey {
    private var modifiers: EventModifiers = []
    /// What comes after the modifiers.
    private let rest: String

    init(_ text: String) {
        var rest = text.lowercased().trimmingCharacters(in: .whitespaces)[...]
        /// Takes one modifier off the start.
        func next() -> EventModifiers? {
            for modifier in KeyboardShortcut.namedModifiers {
                if rest.hasPrefix(modifier.symbol) {
                    rest = rest.dropFirst()
                    return modifier.flag
                }
                for name in modifier.names where rest.hasPrefix(name) {
                    let after = rest.dropFirst(name.count)
                    // Not the first letters of another word.
                    guard after.first.map({ " -+".contains($0) }) != false else { continue }
                    rest = after.dropFirst()
                    return modifier.flag
                }
            }
            return nil
        }
        while let modifier = next() {
            modifiers.insert(modifier)
            rest = rest.drop(while: \.isWhitespace)
        }
        self.rest = String(rest)
    }

    func fits(_ key: KeyboardShortcut) -> Bool {
        if rest.isEmpty {
            return key.modifiers.isSuperset(of: modifiers)
        }
        if key.modifiers == modifiers, key.names.contains(rest) {
            return true
        }
        // The first letters of a longer name, whatever is held down with it. Three, or nearly every
        // word would begin like one.
        guard modifiers.isEmpty, rest.count > 2 else { return false }
        let held = KeyboardShortcut.namedModifiers.filter { key.modifiers.contains($0.flag) }.flatMap(\.names)
        let words = key.names.flatMap { $0.split(separator: " ").map(String.init) }
        return (held + key.names + words).contains { $0.hasPrefix(rest) }
    }
}

// MARK: - Names of keys

extension KeyEquivalent {
    /// AppKit has a character for each function key (`NSF6FunctionKey`).
    static let f6 = KeyEquivalent("\u{F709}")
    static let f7 = KeyEquivalent("\u{F70A}")
    static let f8 = KeyEquivalent("\u{F70B}")
}

extension KeyboardShortcut {
    /// In the order in which macOS writes them.
    fileprivate static let namedModifiers: [(flag: EventModifiers, symbol: String, names: [String])] = [
        (.control, "⌃", ["control", "ctrl"]), (.option, "⌥", ["option", "alt"]),
        (.shift, "⇧", ["shift"]), (.command, "⌘", ["command", "cmd"]),
    ]

    /// Those that aren't just their character. The first name is shown unless there is a sign.
    private static let special: [KeyEquivalent: (symbol: String, names: [String])] = [
        .leftArrow: ("←", ["left arrow"]), .rightArrow: ("→", ["right arrow"]),
        .upArrow: ("↑", ["up arrow"]), .downArrow: ("↓", ["down arrow"]),
        .home: ("Home", []), .end: ("End", []), .pageUp: ("Page Up", []), .pageDown: ("Page Down", []),
        .return: ("Return", ["enter"]), .space: ("Space", []), .escape: ("Esc", ["escape"]),
        .delete: ("⌫", ["delete", "backspace"]),
        .f6: ("F6", []), .f7: ("F7", []), .f8: ("F8", []),
        "/": ("/", ["slash"]), "\\": ("\\", ["backslash"]), ".": (".", ["period"]),
        "=": ("=", ["equals", "plus"]), "-": ("-", ["minus"]),
    ]

    /// A key without ⌘, which SwiftUI adds unless it is told otherwise.
    static func plain(_ key: KeyEquivalent) -> KeyboardShortcut { KeyboardShortcut(key, modifiers: []) }

    private var keySymbol: String { Self.special[key]?.symbol ?? key.character.uppercased() }

    /// As menus show it, but with words for the keys that have words on them: "⇧⌘K" and "⌥Return".
    var symbol: String {
        Self.namedModifiers.filter { modifiers.contains($0.flag) }.map(\.symbol).joined() + keySymbol
    }

    /// What the key alone is called, in small letters.
    fileprivate var names: [String] { [keySymbol.lowercased()] + (Self.special[key]?.names ?? []) }
}
