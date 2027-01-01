// The window with all keys, Help > Keyboard Shortcuts.
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
@testable import ChidoriApp

/// All keys in the menu bar's items of chidori, with the titles of their items. Some items have their
/// key only in the grid, in Loupe view, or while something is highlighted.
@MainActor
private func itemsWithKeys() async throws -> [(title: String, key: KeyboardShortcut)] {
    let model = PreviewFixtures.makeModel()
    try model.select(["beach.jpg"])
    await model.readKeywordTree()
    try #require(model.moveInKeywordList(forward: true))
    model.recentKeywordIDs = [try #require(model.keywordList.highlighted)]
    try #require(!model.recentKeywords.isEmpty)
    let collection = try model.addCollection("Italy")
    await model.readCollections()
    model.collections.highlighted = .collection(collection)

    func items(_ menu: NSMenu) -> [(String, KeyboardShortcut)] {
        menu.update()
        return menu.items.flatMap { item -> [(String, KeyboardShortcut)] in
            if let submenu = item.submenu { return items(submenu) }
            guard let key = item.keyEquivalent.first else { return [] }
            let flags: [(NSEvent.ModifierFlags, EventModifiers)] = [
                (.command, .command), (.shift, .shift), (.option, .option), (.control, .control),
            ]
            let modifiers = flags.filter { item.keyEquivalentModifierMask.contains($0.0) }.map(\.1)
            return [(item.title, KeyboardShortcut(KeyEquivalent(key), modifiers: EventModifiers(modifiers)))]
        }
    }
    var all: [(String, KeyboardShortcut)] = []
    for isLoupe in [false, true] {
        isLoupe ? model.openLoupe() : model.closeLoupe()
        model.collections.hasKeyboard = isLoupe
        for view in [
            AnyView(RepeatMenuItem(model: model)), AnyView(SelectionMenuItems(model: model)),
            AnyView(GridMenuItems(model: model)),
            AnyView(PhotoMenuItems(model: model)), AnyView(KeywordMenuItems(model: model)),
            AnyView(LibraryMenuItems(model: model)), AnyView(KeyListButton()),
        ] {
            all += items(NSHostingMenu(rootView: view))
        }
    }
    return all
}

/// What the list calls the actions whose items have other titles from time to time.
private let otherWords = [
    "1": "1 to 5 stars", "2": "1 to 5 stars", "3": "1 to 5 stars", "4": "1 to 5 stars", "5": "1 to 5 stars",
    "Z": "Zoom between fit and the level used last", "⌥1": "Add one of the nine keywords used last",
    "\\": "Show or Hide Filter Bar", "F6": "Show or Hide Filmstrip", "F7": "Show or Hide Sidebar",
    "F8": "Show or Hide Right Panel", "⌃⌘P": "Pause or Resume Indexing",
    "⌘I": "Index or Reindex Folder", "⌘Y": "Repeat the last label, rating or keywords",
]

@MainActor
@Test func theListHasTheKeysOfAllMenuItems() async throws {
    let groups = KeyList.groups(labels: .colors)
    let items = try await itemsWithKeys()
    try #require(Set(["⌘K", "⌥1", "⌘/", "F8", "⇧8", "Home", "⌃⌘I"]).isSubset(of: items.map(\.key.symbol)))
    for (title, key) in items {
        // Quoted names are the user's own.
        let title = title.replacing(/\ “.*”/, with: " Keyword")
        let withNextPhoto = AnnotationKey.nameWithNextPhoto("")
        let isWithNextPhoto = title.hasSuffix(withNextPhoto)
        let plain = isWithNextPhoto ? KeyboardShortcut(key.key, modifiers: []) : key
        let action = otherWords[plain.symbol] ?? (isWithNextPhoto ? String(title.dropLast(withNextPhoto.count)) : title)
        #expect(groups.contains { group in
            (!isWithNextPhoto || group.worksWithShift)
                && group.rows.contains { $0.action == action && $0.keys.contains(plain) }
        }, "\(title) with \(key.symbol)")
    }
}

/// A key that is gone from the menus fails here.
@MainActor
@Test func theListHasNoKeyWithCommandThatNothingHas() async throws {
    var known = Set(try await itemsWithKeys().map(\.key))
    // macOS's own items in the Edit menu: Select All, Undo and Redo.
    known.formUnion([.init("a"), .init("z"), .init("z", modifiers: [.shift, .command])])
    // A button of the sheet for the rules.
    known.insert(CollectionEditorView.saveKey)
    let listed = KeyList.groups(labels: .colors).flatMap(\.rows).flatMap(\.keys)
    let unknown = listed.filter { $0.modifiers.contains(.command) && !known.contains($0) }
    #expect(unknown.map(\.symbol) == [])
}

@Test(arguments: [
    ("8", ["Done (green label)"]),
    ("⇧8", ["Done (green label)"]),
    ("3 stars", ["1 to 5 stars"]),
    ("command k", ["Add Keywords…"]),
    ("⌘K", ["Add Keywords…"]),
    ("shift cmd k", ["Go to Keyword List"]),
    ("⌥⇧⌘K", ["Choose Keyword for Shift-K…"]),
    ("option 7", ["Add one of the nine keywords used last"]),
    ("command -", ["Zoom Out", "Smaller Thumbnails"]),
    ("/", ["Deselect Active Photo"]),
    ("page", ["Scroll the grid by what is in view"]),
    ("ctrl", ["Pause or Resume Indexing", "Index Details"]),
    ("label", [
        "Red label", "Yellow label", "Done (green label)", "To print for the grandparents (blue label)",
        "Purple label", "No label", "Repeat the last label, rating or keywords",
    ]),
    ("  FILTER bar ", ["Show or Hide Filter Bar"]),
    ("meadow", []),
])
func aSearchFindsActionsAndKeys(search: String, expected: [String]) {
    let found = KeyList.groups(labels: PreviewFixtures.ownLabelText).matching(search)
    #expect(found.flatMap(\.rows).map(\.action) == expected)
    #expect(found.allSatisfy { !$0.rows.isEmpty })
}

@Test func keysOfOneRowStandTogether() throws {
    let rows = KeyList.groups(labels: .colors).flatMap(\.rows)
    func text(_ action: String) -> String? { rows.first { $0.action == action }?.keyText }
    #expect(text("Loupe") == "E, Return or Space")
    #expect(text("1 to 5 stars") == "1 – 5")
    #expect(text("Add one of the nine keywords used last") == "⌥1 – ⌥9")
    #expect(text("Choose Keyword for Shift-K…") == "⌥⇧⌘K")
}

/// The one key without ⌘ that looks the same belongs to the photos.
@MainActor
@Test func commandSlashIsNotTheKeyForTheActivePhoto() throws {
    let model = PreviewFixtures.makeModel()
    try model.select(["beach.jpg"])
    let selection = model.selection
    let event = try #require(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
        characters: "/", charactersIgnoringModifiers: "/", isARepeat: false, keyCode: 44))
    for isLoupe in [false, true] {
        isLoupe ? model.openLoupe() : model.closeLoupe()
        #expect(!NSHostingMenu(rootView: SelectionMenuItems(model: model)).performKeyEquivalent(with: event))
        #expect(!model.performPhotoKey(event))
    }
    #expect(model.selection == selection)
}

/// The search field has the keyboard at once, and Escape empties it.
@MainActor
@Test func theSearchFieldHasTheKeyboard() async throws {
    let window = PretendWindow(
        contentRect: NSRect(x: 0, y: 0, width: 480, height: 640), styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = NSHostingView(rootView: KeyListView(labels: .colors))
    window.layoutIfNeeded()
    let editor = try #require(window.firstResponder as? NSTextView)
    let field = try #require(editor.delegate as? NSSearchField)
    editor.insertText("label", replacementRange: NSRange(location: 0, length: 0))
    await waitUntilMainThreadIsIdle()
    #expect(field.stringValue == "label")
    editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    await waitUntilMainThreadIsIdle()
    #expect(field.stringValue == "")
    #expect(window.firstResponder === editor)
}
#endif
