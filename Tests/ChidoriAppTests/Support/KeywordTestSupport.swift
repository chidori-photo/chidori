#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// The keywords of the made-up library. Reads can fail, or wait for a gate.
final class KeywordCatalogProbe: KeywordCatalog, @unchecked Sendable {
    private let base: PhotoKeywords
    private let lock = NSLock()
    private var fails = false
    private var treeFails = false
    private var gate: AppTestGate?
    private var treeGate: AppTestGate?
    private var reads = 0
    private var treeReadsOnMainThread: [Bool] = []
    private var sizes: [Int64] = []

    init(_ base: PhotoKeywords) { self.base = base }

    var readCount: Int { lock.withLock { reads } }
    /// Whether each read of all keywords ran on the main thread.
    var treeReads: [Bool] { lock.withLock { treeReadsOnMainThread } }
    /// The keywords whose photos were counted, and those inside them.
    var sizeReads: [Int64] { lock.withLock { sizes } }
    func setFails(_ fails: Bool) { lock.withLock { self.fails = fails } }
    /// Only reads of all keywords.
    func setTreeFails(_ fails: Bool) { lock.withLock { treeFails = fails } }
    func blockNextRead(with gate: AppTestGate) { lock.withLock { self.gate = gate } }
    /// Only the next read of all keywords.
    func blockNextTreeRead(with gate: AppTestGate) { lock.withLock { treeGate = gate } }

    func keywordTree() throws -> KeywordTree {
        let (fails, gate) = lock.withLock {
            defer { treeGate = nil }
            treeReadsOnMainThread.append(Thread.isMainThread)
            return (treeFails, treeGate)
        }
        // As below, a slow read has what was in the catalog when it started.
        let tree = fails ? nil : try base.all()
        gate?.blockUntilOpen()
        guard let tree else { throw CatalogError.storageFailure }
        return tree
    }

    func keywordCounts(ofItems itemIDs: Set<Int64>) throws -> KeywordCounts {
        let (fails, gate) = lock.withLock {
            defer { self.gate = nil }
            return (self.fails, self.gate)
        }
        if fails {
            lock.withLock { reads += 1 }
            gate?.blockUntilOpen()
            throw CatalogError.storageFailure
        }
        // A slow read has what was in the catalog when it started.
        let counts = try base.counts(ofSelection: itemIDs)
        // Not before, so that a test can change the catalog once this read is over.
        lock.withLock { reads += 1 }
        gate?.blockUntilOpen()
        return counts
    }

    func keywordDeletionSize(of keywordID: Int64) throws -> KeywordDeletionSize {
        lock.withLock { sizes.append(keywordID) }
        return try base.deletionSize(of: keywordID)
    }
}

extension KeywordActionError {
    static func notAdded(_ texts: [String], _ reason: Self) -> Self {
        .notChanged(added: texts, removed: [], reason)
    }

    static func notRemoved(_ names: [String], _ reason: Self) -> Self {
        .notChanged(added: [], removed: names, reason)
    }
}

@MainActor
func makeKeywordModel() throws -> (AppModel, KeywordCatalogProbe) {
    let model = PreviewFixtures.makeModel()
    var environment = try #require(model.environment)
    let probe = KeywordCatalogProbe(environment.photoKeywords)
    let database = try #require(environment.catalogStore as? any CatalogWriter)
    environment.photoKeywords = PhotoKeywords(catalog: probe, writer: database)
    model.environment = environment
    // It has every keyword, so most tests couldn't tell what the photos have. Those about it
    // open it.
    model.expandsKeywordList = false
    return (model, probe)
}

@MainActor
extension AppModel {
    func select(_ names: [String]) throws {
        selectItem(nil)
        for name in names {
            toggleItem(try #require(folderContents?.items.first { $0.displayName == name }).id)
        }
    }

    /// Without a window, no photo would count as in view.
    func seePhotos(_ ids: [Int64]? = nil) {
        visibleItemIDsByView[UUID()] = { [weak self] in ids ?? self?.folderContents?.snapshot.itemIDs ?? [] }
    }

    /// The keywords of each of these photos, as the catalog has them.
    func savedKeywords(of names: [String]) throws -> [[String]] {
        let items = try #require(folderContents).items
        return try names.map { name in
            try savedKeywords(ofItem: try #require(items.first { $0.displayName == name }).id)
        }
    }

    func savedKeywords(ofItem id: Int64) throws -> [String] {
        let keywords = try #require(environment).photoKeywords
        let tree = try keywords.all()
        return try keywords.counts(ofSelection: [id]).onAll.keys
            .map { tree.path(of: $0).map(\.name.text).joined(separator: " > ") }.sorted()
    }

    /// Creates keywords, and gives them to a photo that the tests don't look at.
    func createKeywords(_ typed: String) throws {
        let item = try #require(folderContents?.items.first { $0.displayName == "missing.jpg" })
        let choices = try KeywordPath.list(in: typed).map { KeywordChoice.new($0, inside: nil) }
        _ = try #require(environment).photoKeywords.add(choices, to: [item])
    }

    /// Saves the same file as another kind, as a check of the folder does. The window doesn't
    /// know it yet.
    func save(_ name: String, as kind: MediaKind) throws {
        let store = try #require(environment?.catalogStore)
        // Also those that the window hasn't loaded.
        let ids = try #require(folderContents?.snapshot.itemIDs)
        let item = try #require(try store.mediaItems(ids: ids).first { $0.displayName == name })
        let writer = try #require(store as? any CatalogWriter)
        try writer.upsertMediaItems([MediaItemDraft(
            volumeID: item.volumeID, folderID: item.folderID, kind: kind, path: item.path,
            metadata: kind == .photo ? .photo(PhotoMetadata(width: 10, height: 20)) : .unsupported,
            fileSize: item.fileSize, modifiedAt: item.modifiedAt, dateAdded: item.dateAdded
        )])
    }

    /// Gives `notes.xyz`, which chidori can't show, a keyword that it has from when it was a photo.
    func giveUnsupportedFile(_ typed: String) throws {
        let unsupportedFile = "notes.xyz"
        let item = try #require(folderContents?.items.first { $0.displayName == unsupportedFile })
        try save(unsupportedFile, as: .photo)
        let keywords = try #require(environment).photoKeywords
        let choices = try #require(try keywords.all().read(KeywordPath.list(in: typed)).choices)
        _ = try keywords.add(choices, to: [item])
        try save(unsupportedFile, as: .unsupported)
        #expect(try savedKeywords(of: [unsupportedFile]) == [[typed]])
    }

    /// Finds a keyword by its path, such as `Italy > Rome`.
    func keywordID(_ path: String) throws -> Int64 {
        let tree = try #require(environment).photoKeywords.all()
        return try #require(tree.keywords.first {
            tree.path(of: $0.id).map(\.name.text).joined(separator: " > ") == path
        }, "\(path)").id
    }

    /// A press on the box of a keyword that ends at once, as Return does.
    func pressBox(of keywordID: Int64) { startPress(on: keywordID)() }

    // These begin and end at once as well, so they are about the photos that are selected now.
    func changeSelectedKeyword(_ edit: KeywordEdit) { changeKeyword(edit, of: photosNow) }
    func addKeywordText(taking option: KeywordOption? = nil) { addKeywordText(taking: option, for: photosNow) }
    func addRecentKeyword(_ option: KeywordOption) { addRecentKeyword(option, to: photosNow) }
    func toggleChosenKeyword() { toggleChosenKeyword(of: photosNow) }
    func repeatLastChange() { repeatLastChange(lastChange.change, for: photosNow) }
    func rateSelectedPhotos(_ rating: Rating, goesOn: Bool = false) {
        chooseRating(rating, for: photosNow, goesOn: goesOn)
    }
    func chooseSelectedItemLabel(_ label: ChidoriDomain.Label?, goesOn: Bool = false) async {
        await chooseLabel(label, for: photosNow, goesOn: goesOn)
    }
    /// Without the question about many photos.
    func setSelectedItemLabel(_ label: ChidoriDomain.Label?) async {
        await chooseLabel(label, for: photosNow)
        if let question = labelToConfirm {
            labelToConfirm = nil
            await confirmLabel(question)
        }
    }
    var photosToChange: PhotosToChange { photosToChange(photosNow)! }
    /// Also if they aren't selected.
    func photosToChange(_ photos: MediaSelection) -> PhotosToChange {
        photosToChange(PhotosMeant(selection: photos, areSelected: false))!
    }

    /// Types into the field and presses Return.
    func addKeywords(_ typed: String) async {
        keywordEntry.text = typed
        takeKeywordText()
        await newestChange?.value
    }
}

/// The checkbox of a keyword in the Keyword List, as VoiceOver finds it.
@MainActor
struct KeywordBox {
    private let element: NSObject

    /// Nil if it is something else, or belongs to another keyword.
    init?(_ element: NSObject, of path: String) {
        guard element.responds(to: NSSelectorFromString("accessibilityRole")),
              element.value(forKey: "accessibilityRole") as? String == NSAccessibility.Role.checkBox.rawValue,
              let label = element.value(forKey: "accessibilityLabel") as? String,
              // What it says about the photos follows the path.
              label == path || label.hasPrefix("\(path), ") else { return nil }
        self.element = element
    }

    var label: String { element.value(forKey: "accessibilityLabel") as? String ?? "" }
    /// "checked", "mixed" or "unchecked", as VoiceOver reads the numbers that checkboxes have, or
    /// a text of the app.
    var state: String {
        switch element.value(forKey: "accessibilityValue") {
        case let number as Int: [0: "unchecked", 1: "checked", 2: "mixed"][number] ?? "\(number)"
        case let value: value as? String ?? "none"
        }
    }
    var isOn: Bool { element.value(forKey: "accessibilityEnabled") as? Bool == true }
    var help: String? { element.value(forKey: "accessibilityHelp") as? String }
    /// What the user can say to Voice Control.
    var spokenNames: [String]? { element.value(forKey: "accessibilityUserInputLabels") as? [String] }
    /// Where it is on the screen, as large as the area that takes clicks. AppKit's frame for
    /// VoiceOver has a point more on each side.
    var frame: NSRect {
        (element.value(forKey: "accessibilityFrame") as? NSRect ?? .zero).insetBy(dx: 1, dy: 1)
    }
    func press() { _ = element.perform(NSSelectorFromString("accessibilityPerformPress")) }
}

/// Where in the row of a keyword.
enum PlaceInKeywordRow {
    case beforeBox, box, edgeOfBox, name, upperEdge, lowerEdge, end
}

extension HostedApp {
    /// macOS hands clicks to SwiftUI's gestures only in an open window. This one is far away
    /// from every screen.
    func openForClicks() async {
        window.isInFront = true
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.openUnseen()
        await settle()
    }

    func point(_ place: PlaceInKeywordRow, of path: String) throws -> NSPoint {
        let box = window.convertFromScreen(try keywordBox(path).frame)
        let list = try panelList()
        let row = list.convert(list.rect(ofRow: list.row(at: list.convert(box, from: nil).origin)), to: nil)
        let x = switch place {
        case .beforeBox: box.minX - 8
        case .box: box.midX
        case .edgeOfBox: box.minX + 0.5
        case .name, .upperEdge, .lowerEdge: box.maxX + 8
        // Where the number ends.
        case .end: row.maxX - 20
        }
        let y = switch place {
        case .upperEdge: row.maxY - 0.5
        case .lowerEdge: row.minY + 0.5
        default: box.midY
        }
        return NSPoint(x: x, y: y)
    }

    func keywordMouseEvent(
        _ type: NSEvent.EventType, at point: NSPoint, clickCount: Int = 1, modifiers: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clickCount,
            pressure: type == .leftMouseUp ? 0 : 1))
    }
}

struct NoKeywordBox: Error {
    let path: String
}

extension HostedApp {
    func keywordBox(_ path: String) throws -> KeywordBox {
        let boxes = try panelElements().compactMap { KeywordBox($0, of: path) }
        // The list keeps views of rows that are gone for a while.
        let list = try panelList()
        let visible = list.convert(list.visibleRect, to: nil)
        guard let box = boxes.first(where: { visible.intersects(window.convertFromScreen($0.frame)) }) ?? boxes.first else {
            // Not with `#require`, which fails the test also where it waits for the box.
            throw NoKeywordBox(path: path)
        }
        return box
    }

    /// Whether the Keyword List has a row for this keyword.
    func hasKeywordBox(_ path: String) -> Bool { (try? keywordBox(path)) != nil }

    var keywordField: NSTextField? { keywordFieldNamed("Add Keywords") }

    func keywordFieldNamed(_ name: String) -> NSTextField? {
        views(NSTextField.self).first { $0.accessibilityLabel() == name }
    }

    var isInKeywordField: Bool {
        keywordField?.currentEditor().map { $0 === window.firstResponder } ?? false
    }

    /// Presses a key as macOS handles it: the menus first, then what has the keyboard.
    func pressAnywhere(
        _ characters: String, _ modifiers: NSEvent.ModifierFlags = [], in window: NSWindow? = nil,
        isRepeat: Bool = false
    ) throws {
        let window = window ?? self.window
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            // A real event says "K" here, but macOS compares its key too, which this one lacks.
            charactersIgnoringModifiers: characters.lowercased(), isARepeat: isRepeat, keyCode: 0))
        NSApplication.shared.setValue(event, forKey: "currentEvent")
        defer { NSApplication.shared.setValue(nil, forKey: "currentEvent") }
        for menu in [
            NSHostingMenu(rootView: SelectionMenuItems(model: model)),
            NSHostingMenu(rootView: RepeatMenuItem(model: model)),
            NSHostingMenu(rootView: GridMenuItems(model: model)),
            NSHostingMenu(rootView: KeywordMenuItems(model: model)),
        ] {
            menu.update()
            // For the same reason, macOS would take this event for ⌘K if it is ⇧⌘K. It doesn't
            // with one from the keyboard.
            for item in menu.items
            where item.keyEquivalent == characters.lowercased() && item.keyEquivalentModifierMask != modifiers {
                item.keyEquivalent = ""
            }
            if menu.performKeyEquivalent(with: event) {
                return
            }
        }
        window.firstResponder?.keyDown(with: event)
    }

    /// Presses ⌘⌫ with a menu that was made before, and can be out of date like the menu bar.
    func pressCommandDelete(with menu: NSMenu, in window: NSWindow? = nil) throws {
        let window = window ?? self.window
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\u{7f}",
            charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: Key.delete.code))
        NSApplication.shared.setValue(event, forKey: "currentEvent")
        defer { NSApplication.shared.setValue(nil, forKey: "currentEvent") }
        // By hand, because this kind of menu brings itself up to date when it is asked for a key.
        // The menu bar uses an item that still has the key as it is.
        if let index = menu.items.firstIndex(where: {
            $0.isEnabled && $0.keyEquivalent == "\u{8}" && $0.keyEquivalentModifierMask == .command
        }) {
            menu.performActionForItem(at: index)
        } else {
            window.firstResponder?.keyDown(with: event)
        }
    }

    /// Chooses an item of the Keywords menu as the mouse does, or the keys for the menu bar.
    func chooseInKeywordMenu(_ title: String) throws {
        let menu = NSHostingMenu(rootView: KeywordMenuItems(model: model))
        menu.update()
        let index = menu.indexOfItem(withTitle: title)
        try #require(index >= 0 && menu.items[index].isEnabled, "\(title)")
        menu.performActionForItem(at: index)
    }

    /// The buttons of the panel with this name, or the box of this keyword.
    func panelButton(_ name: String) throws -> (isOn: Bool, help: String?) {
        let button = try #require(panelElements().first {
            KeywordBox($0, of: name) != nil || $0.value(forKey: "accessibilityLabel") as? String == name
                && $0.value(forKey: "accessibilityRole") as? String == "AXButton"
        }, "\(name)")
        return (button.value(forKey: "accessibilityEnabled") as? Bool == true,
                button.value(forKey: "accessibilityHelp") as? String)
    }

    func pressPanelButton(_ name: String) throws {
        let button = try #require(panelElements().first {
            $0.value(forKey: "accessibilityLabel") as? String == name
        }, "\(name)")
        _ = button.perform(NSSelectorFromString("accessibilityPerformPress"))
    }

    /// Opens or closes a keyword of the Keyword List.
    func pressTriangle(of path: String) throws {
        let list = try panelList()
        let box = list.convert(window.convertFromScreen(try keywordBox(path).frame), from: nil)
        let row = list.row(at: box.origin)
        let triangle = try #require(list.rowView(atRow: row, makeIfNecessary: false)?.subviews.first {
            $0.identifier == NSOutlineView.disclosureButtonIdentifier
        })
        try #require(!triangle.isHidden)
        // What AppKit does then. In an open window, `performClick` ends the main run loop, and with it the tests.
        let item = list.item(atRow: row)
        if list.isItemExpanded(item) { list.collapseItem(item) } else { list.expandItem(item) }
    }

    /// The lists of the panel, from top to bottom.
    func panelLists() throws -> [NSOutlineView] {
        // The other ones are in the sidebar.
        let lists = views(NSOutlineView.self).filter { !["Folders", "Collections"].contains($0.accessibilityLabel()) }
        try #require(!lists.isEmpty)
        func top(_ list: NSOutlineView) -> CGFloat {
            list.enclosingScrollView.map { $0.convert($0.bounds, to: nil).maxY } ?? 0
        }
        return lists.sorted { top($0) > top($1) }
    }

    /// The one with all keywords.
    func panelList() throws -> NSOutlineView { try #require(try panelLists().last) }

    /// Whether all of something in the panel can be seen.
    ///
    /// - Parameter list: Only there, because a keyword can be in both.
    func isInView(_ name: String, in list: NSOutlineView? = nil) throws -> Bool {
        try (list.map { [$0] } ?? panelLists()).contains { list in
            // The window's toolbar lies over the upper end of the panel.
            // What is above the rows of the Keyword List is beside the list, in the same clip view.
            let clip: NSView = list.enclosingScrollView?.contentView ?? list
            let visible = clip.convert(clip.visibleRect, to: nil).intersection(window.contentLayoutRect)
            return panelElements(in: list).contains { element in
                guard element.value(forKey: "accessibilityLabel") as? String == name || KeywordBox(element, of: name) != nil,
                      let frame = element.value(forKey: "accessibilityFrame") as? NSRect, !frame.isEmpty else {
                    return false
                }
                return visible.insetBy(dx: -1, dy: -1).contains(window.convertFromScreen(frame))
            }
        }
    }

    /// What VoiceOver finds in the panel. The rows of its first list and the heading of the second one are
    /// views of SwiftUI inside of AppKit's.
    func panelElements() throws -> [NSObject] { try panelLists().flatMap(panelElements) }

    private func panelElements(in list: NSOutlineView) -> [NSObject] {
        func collect(_ element: NSObject) -> [NSObject] {
            guard element.responds(to: NSSelectorFromString("accessibilityRole")) else { return [] }
            return [element]
                + (element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).flatMap(collect)
        }
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        // The heading and the field above the Keyword List are beside its rows.
        return ((list.enclosingScrollView?.contentView.subviews ?? []).filter { $0 !== list }.flatMap(all)
            + all(list).dropFirst()).flatMap(collect)
    }

    /// The headings of the panel's sections as VoiceOver finds them, from top to bottom.
    func panelHeadings() throws -> [(name: String, top: CGFloat)] {
        var tops: [String: CGFloat] = [:]
        for element in try panelElements() where element.value(forKey: "accessibilityRole") as? String == "AXHeading" {
            if let name = element.value(forKey: "accessibilityLabel") as? String,
               let frame = element.value(forKey: "accessibilityFrame") as? NSRect {
                tops[name] = frame.maxY
            }
        }
        return tops.map { (name: $0.key, top: $0.value) }.sorted { $0.top > $1.top }
    }

    /// Opens or closes a section of the panel, counted from the top, as a click on its heading does.
    func pressPanelTriangle(_ number: Int) throws {
        let name = ["Keywording", "Recent Keywords", "Keyword List"][number]
        let button = try #require(panelElements().first {
            ["Hide \(name)", "Show \(name)"].contains($0.value(forKey: "accessibilityLabel") as? String)
        })
        _ = button.perform(NSSelectorFromString("accessibilityPerformPress"))
    }

    func panelTexts() throws -> Set<String> {
        Set(try panelElements().flatMap { element in
            ["accessibilityLabel", "accessibilityValue"].compactMap { element.value(forKey: $0) as? String }
        })
    }
}
#endif
