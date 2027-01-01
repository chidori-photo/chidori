// Scenarios: features/collections/edit-smart-collections.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let red = CollectionRule.label(.red)

@MainActor
private extension AppModel {
    var catalog: any CatalogWriter & SmartCollectionCatalog {
        get throws { try #require(environment?.catalogStore as? any CatalogWriter & SmartCollectionCatalog) }
    }

    @discardableResult
    func create(_ name: String, _ rule: CollectionRule = red) async throws -> CollectionReference {
        let saved = try catalog.createSmartCollection(named: CollectionName(name), rules: RuleTree(rule))
        await readCollections()
        return try #require(collections.collection(saved.id))
    }

    /// Opens the sheet for a smart collection, or for a new one.
    @discardableResult
    func edit(_ collection: CollectionReference?) async throws -> CollectionEditor {
        if let collection { await editRules(of: collection) } else { await newSmartCollection() }
        return try #require(collections.editor)
    }

    func save() async {
        saveEditedCollection()
        await newestChange?.value
    }

    func rules(_ name: String) throws -> CollectionRule {
        let id = try #require(try catalog.smartCollections().first { $0.name?.text == name }).id
        return try catalog.smartCollection(id: id).rules.root
    }

    var savedNames: [String] {
        get throws { try catalog.smartCollections().map { CollectionText.name($0.name) } }
    }
}

@MainActor
private extension CollectionEditor {
    var texts: [String] { lines.map { EditorText.spoken($0, isClosed: closed.contains($0.id), in: context, labels: .colors) } }
}

/// The sheet's view in a window that is never shown, with its AppKit controls. macOS opens a
/// question as a sheet over it all the same, and only a `PretendWindow` keeps that invisible.
@MainActor
private final class EditorWindow {
    private let window: PretendWindow

    init(_ model: AppModel, _ editor: CollectionEditor, width: CGFloat = 700) {
        describeScrolledContent()
        window = PretendWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 500), styleMask: .borderless, backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: CollectionEditorView(model: model, editor: editor))
    }

    /// What VoiceOver finds.
    func texts() async throws -> [String] {
        await layOut()
        return ExposedElement(try #require(window.contentView)).all.map(\.text)
    }

    func allControls() async throws -> [NSControl] {
        await layOut()
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        return all(try #require(window.contentView)).compactMap { $0 as? NSControl }
    }

    /// The controls by their labels. VoiceOver reads the same ones, as buttons and menus.
    func controls() async throws -> [String: NSControl] {
        Dictionary(try await allControls().map { ($0.accessibilityLabel() ?? "", $0) }, uniquingKeysWith: { $1 })
    }

    /// The rows behind which `RuleListView` is.
    func list() async throws -> RuleListView {
        await layOut()
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        let content = try #require(window.contentView)
        return try #require(all(content).lazy.compactMap { $0 as? RuleListView }.first)
    }

    /// The question that is open over it.
    var question: NSWindow? { window.question }

    var focused: NSResponder? {
        get { window.firstResponder }
        set { window.makeFirstResponder(newValue) }
    }

    /// Presses a key in the view that has the keyboard.
    func press(_ key: NSEvent.SpecialKey?, characters: String? = nil, isRepeat: Bool = false) async throws {
        try send(try #require(characters ?? key.map { String($0.unicodeScalar) }), isRepeat: isRepeat)
        await layOut()
    }

    func send(_ characters: String, isRepeat: Bool = false) throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: isRepeat, keyCode: 0))
        try #require(window.firstResponder).keyDown(with: event)
    }

    private func layOut() async {
        await waitUntilMainThreadIsIdle()
        window.layoutIfNeeded()
        await waitUntilMainThreadIsIdle()
    }

    func close() {
        window.contentView = nil
        window.close()
    }
}

/// The folder tree for a rule in a window that is never shown.
@MainActor
private final class FolderWindow {
    private(set) var chosen: [Int64?] = []
    private let window = PretendWindow(
        contentRect: NSRect(x: 0, y: 0, width: 320, height: 320), styleMask: .titled, backing: .buffered, defer: false)

    init(_ list: FolderList, chosen: Int64?) {
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: FolderChoiceTree(list: list, labels: .colors, chosen: chosen) { [weak self] in
            self?.chosen.append($0?.id)
        })
    }

    /// It has the keyboard by itself.
    func tree() async throws -> NSOutlineView {
        window.layoutIfNeeded()
        await waitUntilMainThreadIsIdle()
        window.layoutIfNeeded()
        return try #require(window.firstResponder as? NSOutlineView)
    }

    func texts() -> [String] { window.contentView.map { ExposedElement($0).all.map(\.text) } ?? [] }

    func key(_ character: String) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false,
            keyCode: character == "\r" ? 36 : 53))
    }

    func close() {
        window.contentView = nil
        window.close()
    }
}

/// Does what a click on a button does. AppKit's `performClick` also waits for events in the middle
/// of the test, and that can end the whole run.
@MainActor
private func click(_ button: NSControl?) {
    #expect(button?.isEnabled == true)
    button?.sendAction(button?.action, to: button?.target)
}

// MARK: - Making and changing one

@MainActor
@Test func aNewSmartCollectionIsSaved() async throws {
    let model = PreviewFixtures.makeModel()
    await model.readCollections()
    let shown = model.folderContents?.snapshot
    let editor = try await model.edit(nil)
    #expect(editor.texts == ["All of these fit, 1 rule", "Color Label is Red. Rule 1 of 1 in All of"])
    #expect(editor.whyNotSaved(in: model.collections.tree) == "Enter a name.")
    await model.save()
    #expect(try model.savedNames == [])

    editor.name = "Best"
    let rule = editor.lines[1].id
    editor.setRule(DraftRule(.label(.blue), isNegated: true), of: rule)
    editor.add(group: true, to: 0)
    #expect(editor.texts[editor.lines.firstIndex { $0.id == editor.selectedRow } ?? 0].hasPrefix("Any of these fit"))
    #expect(editor.whyNotSaved(in: model.collections.tree) == nil)
    await model.save()
    #expect(model.collections.editor == nil)
    #expect(try model.rules("Best") == .all([.not(.label(.blue)), .any([red])]))
    #expect(model.collections.highlighted == nil)
    #expect(model.spokenText?.text == "Saved the smart collection “Best” at the top level")
    #expect(model.folderContents?.snapshot == shown && model.openName == "Photos")
}

@MainActor
@Test func theRulesAndTheNameOfAnOldOneChange() async throws {
    let model = PreviewFixtures.makeModel()
    let rules = CollectionRule.all([.folder(1, includesSubfolders: true), .not(.any([red, .noKeyword])), .rejected])
    let italy = try await model.create("Italy", rules)
    try await model.create("Best")
    var editor = try await model.edit(italy)
    #expect(editor.name == "Italy" && !editor.hasChanges)
    #expect(editor.texts == [
        "All of these fit, 3 rules", "Folder is in Library and its subfolders. Rule 1 of 3 in All of",
        "None of these fit, 2 rules. Rule 2 of 3 in All of", "Color Label is Red. Rule 1 of 2 in None of",
        "Keyword has none. Rule 2 of 2 in None of", "Rating is Rejected. Rule 3 of 3 in All of",
    ])
    // Its own name, also in another spelling, is free.
    editor.name = "ITALY"
    #expect(editor.whyNotSaved(in: model.collections.tree) == nil)
    editor.name = "best"
    #expect(editor.shownNameProblem(in: model.collections.tree) == "There is already a smart collection named “Best”.")
    #expect(editor.whyNotSaved(in: model.collections.tree) == "Choose another name.")
    editor.name = "Rome"
    await model.save()
    #expect(try model.rules("Rome") == rules)
    #expect(try model.savedNames == ["Rome", "Best"])

    editor = try await model.edit(model.collections.collection(italy.id))
    editor.remove(try #require(editor.lines.last).id)
    #expect(editor.hasChanges)
    await model.save()
    #expect(try model.rules("Rome") == .all([.folder(1, includesSubfolders: true), .not(.any([red, .noKeyword]))]))
}

@MainActor
@Test func cancelingSavesNothing() async throws {
    let model = PreviewFixtures.makeModel()
    let italy = try await model.create("Italy")
    let editor = try await model.edit(italy)
    let sheet = OffscreenWindow(CollectionEditorView(model: model, editor: editor))
    defer { sheet.close() }
    editor.name = "Rome"
    #expect(sheet.pressButton("Cancel"))
    #expect(editor.isAskingToDiscard && model.collections.editor != nil)
    editor.isAskingToDiscard = false
    editor.name = "Italy"
    #expect(sheet.pressButton("Cancel"))
    #expect(model.collections.editor == nil)
    #expect(try model.savedNames == ["Italy"])
}

@MainActor
@Test func rulesOfTheOpenOneShowTheirPhotosAtOnce() async throws {
    let browser = try await ShuffledBrowser(order: .random)
    defer { browser.remove() }
    let model = browser.model
    let id = try await browser.createItaly().id
    let used = try await browser.create("Uses Italy", .collection(id))
    await model.openCollection(id)
    try browser.requireOpen("Italy")
    let shown = browser.shown
    let new = try browser.ids(in: browser.other)
    model.selectItem(shown[2])
    let editor = try await model.edit(model.collections.collection(id))
    editor.name = "Rome"
    editor.setGroupKind(.any, of: 0)
    let rule = try #require(editor.draft.lines().last).id
    editor.add(group: false, to: 0)
    editor.setRule(DraftRule(.path("/Other/")), of: editor.selectedRow)
    try #require(rule != editor.selectedRow)
    await model.save()
    await waitUntil { browser.shown != shown || model.openName != "Rome" }
    #expect(model.openName == "Rome")
    #expect(browser.shown.prefix(4) == shown[...], "the others keep their order")
    #expect(Set(browser.shown) == Set(shown + new))
    #expect(model.selectedItemID == shown[2])

    // Of one that others use, only what they find is compared.
    browser.comparison.wait = { _ in }
    await model.openCollection(used)
    let before = browser.shown
    let again = try await model.edit(model.collections.collection(id))
    again.remove(try #require(again.lines.last).id)
    await model.save()
    await browser.finishComparing()
    #expect(browser.shown == before)
    #expect(browser.comparison.changes?.leavingCount == 5)
}

// MARK: - What can't be saved

@MainActor
@Test func aDeletedKeywordHasToBeReplaced() async throws {
    let model = PreviewFixtures.makeModel()
    let rome = try model.keywordID("Italy > Rome")
    let collection = try await model.create("Rome", .all([red, .keyword(rome, includesNested: true)]))
    _ = try #require(model.environment).photoKeywords.delete(rome)
    let editor = try await model.edit(collection)
    #expect(editor.texts[2] == "Keyword has Deleted keyword. Rule 2 of 2 in All of")
    #expect(editor.whyNotSaved(in: model.collections.tree) == "A keyword was deleted. Choose another.")
    let window = OffscreenWindow(CollectionEditorView(model: model, editor: editor))
    defer { window.close() }
    #expect(window.isButtonEnabled("Save") == false)
    #expect(window.spokenNames(.staticText).contains("Deleted keyword"))
    let sheet = EditorWindow(model, editor)
    defer { sheet.close() }
    #expect((try await sheet.controls()["Choose a Keyword"] as? NSButton)?.isEnabled == true)
    let family = try model.keywordID("Family")
    editor.setRule(DraftRule(.keyword(family, includesNested: false)), of: editor.lines[2].id)
    await model.save()
    #expect(try model.rules("Rome") == .all([red, .keyword(family, includesNested: false)]))
}

/// Something changed after the sheet was opened.
@MainActor
@Test(arguments: ["keyword", "used", "name", "collection"])
func theSheetStaysIfSavingIsRefused(gone: String) async throws {
    let model = PreviewFixtures.makeModel()
    let collection = try await model.create("Italy")
    let rome = try model.keywordID("Italy > Rome")
    let editor = try await model.edit(collection)
    editor.name = "Rome"
    editor.setRule(DraftRule(.keyword(rome, includesNested: true)), of: editor.lines[1].id)
    let used = try await model.create("Used")
    if gone == "used" {
        editor.show(RuleContext(keywords: editor.context.keywords, collections: model.collections.tree))
        editor.setRule(DraftRule(.collection(used.id)), of: editor.lines[1].id)
    }
    switch gone {
    case "used": try model.catalog.deleteSmartCollection(used.id)
    case "keyword": _ = try #require(model.environment).photoKeywords.delete(rome)
    case "name":
        _ = try model.catalog.createSmartCollection(named: CollectionName("rome"), rules: RuleTree(red))
    default: try model.catalog.deleteSmartCollection(collection.id)
    }
    await model.save()
    #expect(model.collections.editor === editor && !editor.isSaving)
    #expect(editor.name == "Rome")
    switch gone {
    case "keyword":
        #expect(editor.failure == "The smart collection wasn't saved, because a keyword was deleted.")
        #expect(editor.whyNotSaved(in: model.collections.tree) == "A keyword was deleted. Choose another.")
        #expect(try model.rules("Italy") == red)
    case "used":
        #expect(editor.failure == "The smart collection wasn't saved, because another smart collection was deleted.")
        #expect(editor.whyNotSaved(in: model.collections.tree) == "A smart collection was deleted. Choose another.")
        #expect(editor.texts[1] == "Collection is in Deleted smart collection. Rule 1 of 1 in All of")
        #expect(try model.rules("Italy") == red)
    case "name":
        #expect(editor.shownNameProblem(in: model.collections.tree) == "There is already a smart collection named “rome”.")
        #expect(try model.rules("Italy") == red)
        editor.name = "Roma"
        await model.save()
        #expect(model.collections.editor == nil)
    default:
        #expect(editor.failure == "The smart collection wasn't saved, because it was deleted.")
        #expect(try model.savedNames == ["Used"])
    }
}

/// The folder is no longer in the catalog when the rules are saved.
@MainActor
@Test func aChosenFolderIsKnownUntilTheCatalogRefusesIt() async throws {
    let model = PreviewFixtures.makeModel()
    let editor = try await model.edit(try await model.create("Italy"))
    let rule = editor.lines[1].id
    let gone = try Folder(id: 999, volumeID: 1, parentID: 1, path: RelativePath("Library/New"), indexState: .notIndexed)
    editor.choose(gone, includesSubfolders: false, isNegated: true, for: rule)
    #expect(editor.texts[1] == "Folder is not in Library/New. Rule 1 of 1 in All of")
    #expect(editor.whyNotSaved(in: model.collections.tree) == nil)
    await model.save()
    #expect(editor.failure == "The smart collection wasn't saved, because a folder is no longer in the catalog.")
    #expect(editor.texts[1] == "Folder is not in Deleted folder. Rule 1 of 1 in All of")
    #expect(try model.rules("Italy") == red)
}

/// The catalog. It counts how often the editor looks up what the rules name, and can hold up the
/// next time or not know which smart collections use which.
private final class WatchedUses: SmartCollectionCatalog, @unchecked Sendable {
    private let base: any SmartCollectionCatalog
    private let lock = NSLock()
    private var count = 0
    private var nextGate: ReadGate?
    private var isFailing = false

    init(_ base: any SmartCollectionCatalog) { self.base = base }

    var lookUpCount: Int { lock.withLock { count } }
    var fails: Bool {
        get { lock.withLock { isFailing } }
        set { lock.withLock { isFailing = newValue } }
    }

    /// The next look-up knows what the catalog has when it begins, and ends when this is released.
    func holdNext() -> ReadGate {
        let gate = ReadGate()
        lock.withLock { nextGate = gate }
        return gate
    }

    func collectionUses() throws -> CollectionUses {
        let gate = lock.withLock {
            count += 1
            defer { nextGate = nil }
            return nextGate
        }
        if fails { throw CatalogError.storageFailure }
        let uses = try base.collectionUses()
        gate?.pass()
        return uses
    }

    func smartCollection(id: Int64) throws -> SmartCollection { try base.smartCollection(id: id) }
    func collectionTree() throws -> CollectionTree { try base.collectionTree() }
    func smartCollections() throws -> [CollectionReference] { try base.smartCollections() }
    func itemIDs(inSmartCollection id: Int64) async throws -> [Int64] { try await base.itemIDs(inSmartCollection: id) }
    func matchCount(of rules: RuleTree, editing id: Int64?) async throws -> RuleMatchCount {
        try await base.matchCount(of: rules, editing: id)
    }
}

@MainActor
private extension AppModel {
    /// - Parameter writer: Nil for the catalog of the previews.
    func watchUses(of writer: (any CatalogWriter)? = nil) throws -> WatchedUses {
        let writer = try writer ?? catalog
        let watched = WatchedUses(try #require(writer as? any SmartCollectionCatalog))
        environment?.smartCollections = SmartCollections(catalog: watched, writer: writer)
        return watched
    }
}

@MainActor
@Test func aFolderChosenWhileTheRulesAreLookedUpStaysKnown() async throws {
    let model = PreviewFixtures.makeModel()
    let editor = try await model.edit(try await model.create("Italy"))
    let gate = try model.watchUses().holdNext()
    defer { gate.release() }
    let looking = Task { await model.updateRuleContext(of: editor) }
    await waitUntil { gate.didEnter }
    let root = try #require(model.folderList.rows.first).folder
    editor.choose(root, includesSubfolders: true, isNegated: false, for: editor.lines[1].id)
    gate.release()
    await looking.value
    #expect(editor.texts[1] == "Folder is in Library and its subfolders. Rule 1 of 1 in All of")
}

/// Winter uses Italy only since the sheet was opened.
@MainActor
@Test func aLoopIsRefusedAndMarked() async throws {
    let model = PreviewFixtures.makeModel()
    let italy = try await model.create("Italy")
    let winter = try await model.create("Winter")
    let editor = try await model.edit(italy)
    let rule = editor.lines[1].id
    editor.setRule(DraftRule(.collection(winter.id)), of: rule)
    #expect(editor.whyNotSaved(in: model.collections.tree) == nil)
    try model.catalog.setRules(RuleTree(.collection(italy.id)), ofSmartCollection: winter.id)
    await model.save()
    #expect(model.collections.editor === editor)
    #expect(editor.failure == "“Italy” would use itself: it uses “Winter”, which uses “Italy”.")
    #expect(editor.ruleProblem == RuleProblem(rowID: rule, reason: .makesLoop))
    #expect(try model.rules("Italy") == red)
}

/// It began before the other smart collection changed, and ends after the refusal.
@MainActor
@Test func anOlderLookUpTakesNoMarkBack() async throws {
    let model = PreviewFixtures.makeModel()
    let italy = try await model.create("Italy")
    let winter = try await model.create("Winter")
    let editor = try await model.edit(italy)
    let rule = DraftRule(.collection(winter.id))
    editor.setRule(rule, of: editor.lines[1].id)
    let watched = try model.watchUses()
    let gate = watched.holdNext()
    defer { gate.release() }
    let older = Task { await model.updateRuleContext(of: editor) }
    await waitUntil { gate.didEnter }
    try model.catalog.setRules(RuleTree(.collection(italy.id)), ofSmartCollection: winter.id)
    await model.save()
    try #require(editor.failure != nil && editor.context.marks(rule))
    gate.release()
    await older.value
    #expect(editor.context.marks(rule))
    #expect(editor.ruleProblem?.reason == .makesLoop)
}

/// The catalog decides then, when the rules are saved.
@MainActor
@Test func rulesCanBeEditedIfNobodyKnowsWhatUsesWhat() async throws {
    let model = PreviewFixtures.makeModel()
    let italy = try await model.create("Italy")
    let winter = try await model.create("Winter", .collection(italy.id))
    try model.watchUses().fails = true
    let new = try await model.edit(nil)
    new.name = "New"
    await model.save()
    #expect(try model.rules("New") == .all([red]))

    let editor = try await model.edit(italy)
    #expect(model.collections.error == nil)
    editor.setRule(DraftRule(.kind(.video)), of: editor.lines[1].id)
    await model.save()
    #expect(try model.rules("Italy") == .all([.kind(.video)]))

    let again = try await model.edit(model.collections.collection(italy.id))
    #expect(!again.context.canOffer(italy.id) && again.context.canOffer(winter.id))
    again.setRule(DraftRule(.collection(winter.id)), of: again.lines[1].id)
    await model.save()
    #expect(again.failure == "“Italy” would use itself: it uses “Winter”, which uses “Italy”.")
    #expect(try model.rules("Italy") == .all([.kind(.video)]))
}

/// The editor looks up which smart collections use the edited one.
@MainActor
@Test func whatUsesTheEditedOneIsNotOffered() async throws {
    let model = PreviewFixtures.makeModel()
    let italy = try await model.create("Italy")
    let winter = try await model.create("Winter", .collection(italy.id))
    try await model.create("Europe", .not(.collection(winter.id)))
    let printed = try await model.create("Printed")
    let editor = try await model.edit(italy)
    #expect(CollectionChoice.choices(in: model.collections.nodes, context: editor.context)
        == [.collection(printed.id, "Printed")])
}

/// As if they had been deleted, renamed or moved behind the sheet.
@MainActor
@Test func rulesSayWhatHappenedToWhatTheyName() async throws {
    let model = PreviewFixtures.makeModel()
    let used = try await model.create("Used")
    let missing = try #require(PreviewFixtures.folderID(for: .missingFolder, in: model.folderList.rows))
    let rules = CollectionRule.all([.collection(used.id), .folder(missing, includesSubfolders: false)])
    let editor = try await model.edit(try await model.create("Italy", rules))
    try #require(editor.texts[1...] == [
        "Collection is in Used. Rule 1 of 2 in All of",
        "Folder is in Library/Old Trips, missing. Rule 2 of 2 in All of",
    ])
    let sheet = OffscreenWindow(CollectionEditorView(model: model, editor: editor))
    defer { sheet.close() }
    try model.catalog.renameSmartCollection(used.id, to: CollectionName("Printed"))
    await model.readCollections()
    await waitUntil { editor.texts[1].hasPrefix("Collection is in Printed.") }
    try model.catalog.setRules(RuleTree(red), ofSmartCollection: #require(editor.collection).id)
    try model.catalog.deleteSmartCollection(used.id)
    await model.readCollections()
    await waitUntil { editor.texts[1].hasPrefix("Collection is in Deleted smart collection.") }
    #expect(editor.lines.count == 3 && !editor.hasChanges, "nothing was dropped")
}

/// Indexing finds out that the folder of a rule is missing, and later that it is there again.
@MainActor
@Test func aFolderThatGoesMissingBehindTheSheetIsShownSoUntilItIsBack() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let id = try await browser.create("Italy", .folder(browser.day.id, includesSubfolders: true))
    let editor = try await model.edit(model.collections.collection(id))
    let sheet = OffscreenWindow(CollectionEditorView(model: model, editor: editor))
    defer { sheet.close() }
    let before = editor.texts[1]
    let rule = DraftRule(.folder(browser.day.id, includesSubfolders: true))
    try #require(before.hasPrefix("Folder is in ") && !before.contains("missing") && !editor.context.marks(rule))
    _ = try browser.writer.markFolderMissing(folderID: browser.day.id, limit: .max)
    try browser.showFoldersNow()
    await waitUntil { editor.texts[1].contains(", missing.") }
    #expect(editor.context.marks(rule))
    #expect(editor.whyNotSaved(in: model.collections.tree) == nil)

    let day = browser.day
    _ = try browser.writer.upsertFolder(
        volumeID: day.volumeID, parentID: day.parentID, path: day.path, otherName: nil, foundBy: .indexJob)
    try browser.showFoldersNow()
    await waitUntil { editor.texts[1] == before }
    #expect(!editor.context.marks(rule), "no triangle anymore")
}

@MainActor
private extension ShuffledBrowser {
    /// What indexing does after it has changed a folder.
    func showFoldersNow() throws {
        model.folderList = FolderList(rows: try environment.getLibraryFolders.execute(), previous: model.folderList)
    }
}

/// Indexing changes the list of folders several times a second for hours.
@MainActor
@Test func onlyAChangeOfWhatTheRulesNameIsLookedUp() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let keywords = try #require(model.environment).photoKeywords
    _ = try keywords.add(
        KeywordPath.list(in: "Rome, Family").map { KeywordChoice.new($0, inside: nil) },
        to: [try browser.item(browser.shown[0])])
    await model.readKeywordTree()
    let rome = try model.keywordID("Rome")
    let used = try await browser.create("Used", .label(.red))
    let id = try await browser.create("Italy", .all([
        .folder(browser.day.id, includesSubfolders: true), .collection(used), .keyword(rome, includesNested: true),
    ]))
    let editor = try await model.edit(model.collections.collection(id))
    try #require(editor.texts[1].hasPrefix("Folder is in "))
    let watched = try model.watchUses(of: browser.writer)
    let sheet = OffscreenWindow(CollectionEditorView(model: model, editor: editor))
    defer { sheet.close() }
    await waitUntil { watched.lookUpCount == 1 }

    // Another folder, another smart collection and another keyword.
    _ = try browser.writer.markFolderMissing(folderID: browser.other.id, limit: .max)
    try browser.showFoldersNow()
    await waitUntilMainThreadIsIdle()
    let new = try await browser.create("New", .label(.red))
    await waitUntil { editor.context.canOffer(new) }
    _ = try keywords.rename(try model.keywordID("Family"), to: "Friends")
    await model.readKeywordTree()
    await waitUntilMainThreadIsIdle()
    #expect(watched.lookUpCount == 1)

    _ = try browser.writer.markFolderMissing(folderID: browser.day.id, limit: .max)
    try browser.showFoldersNow()
    await waitUntil { editor.texts[1].contains(", missing.") }
    #expect(watched.lookUpCount == 2)
    _ = try keywords.rename(rome, to: "Roma")
    await model.readKeywordTree()
    await waitUntil { editor.texts[3].hasPrefix("Keyword has Roma,") }
    #expect(watched.lookUpCount == 3)
    _ = try browser.writer.renameSmartCollection(used, to: CollectionName("Printed"))
    await model.readCollections()
    await waitUntil { watched.lookUpCount == 4 }
    #expect(editor.texts[2].hasPrefix("Collection is in Printed."))
}

@MainActor
@Test func quittingWaitsForTheRules() async throws {
    let model = PreviewFixtures.makeModel()
    let editor = try await model.edit(nil)
    editor.name = "Red"
    model.saveEditedCollection()
    var answers: [Bool] = []
    #expect(!model.canQuit { answers.append($0) })
    await waitUntil { !answers.isEmpty }
    #expect(answers == [true])
    #expect(try model.savedNames == ["Red"])
}

/// As a rule of a newer version would be.
private struct NewerRules: SmartCollectionCatalog {
    let base: any SmartCollectionCatalog
    let reference: CollectionReference

    func smartCollection(id: Int64) throws -> SmartCollection { throw CatalogError.unreadableSmartCollection(reference) }
    func collectionTree() throws -> CollectionTree { try base.collectionTree() }
    func smartCollections() throws -> [CollectionReference] { try base.smartCollections() }
    func collectionUses() throws -> CollectionUses { try base.collectionUses() }
    func itemIDs(inSmartCollection id: Int64) async throws -> [Int64] { try await base.itemIDs(inSmartCollection: id) }
    func matchCount(of rules: RuleTree, editing id: Int64?) async throws -> RuleMatchCount {
        try await base.matchCount(of: rules, editing: id)
    }
}

@MainActor
@Test func rulesThatCannotBeReadAreReplacedOnlyAfterAQuestion() async throws {
    let model = PreviewFixtures.makeModel()
    let italy = try await model.create("Italy")
    model.environment?.smartCollections = SmartCollections(
        catalog: NewerRules(base: try model.catalog, reference: italy), writer: try model.catalog)
    await model.editRules(of: italy)
    #expect(model.collections.editor == nil)
    #expect(model.collections.toReplaceRules == italy)
    #expect(try model.rules("Italy") == red)

    // The question goes away only after its button has done this.
    await model.replaceRules(of: italy)
    #expect(model.collections.toReplaceRules == nil)
    let editor = try #require(model.collections.editor)
    #expect(editor.replacesRules && editor.name == "Italy")
    // Also if the user takes the new rules as they are.
    await model.save()
    #expect(try model.rules("Italy") == .all([red]))

    // Without a name nobody knows whether its rules are good, so they aren't replaced.
    let unnamed = CollectionReference(id: italy.id, name: nil)
    model.environment?.smartCollections = SmartCollections(
        catalog: NewerRules(base: try model.catalog, reference: unnamed), writer: try model.catalog)
    await model.editRules(of: unnamed)
    #expect(model.collections.toReplaceRules == nil && model.collections.editor == nil)
    #expect(model.collections.error?.userMessage
        == "The rules of “Italy” can't be edited, because this version of chidori can't read its name or rules.")
}

// MARK: - The keys in the list

@MainActor
@Test func theArrowKeysGoThroughTheRulesAsInTheFolderTree() async throws {
    let model = PreviewFixtures.makeModel()
    let editor = try await model.edit(try await model.create("Italy", .all([.any([red, .noKeyword]), .kind(.photo)])))
    let ids = editor.lines.map(\.id)
    #expect(editor.selectedRow == ids[1], "the first rule")
    #expect(editor.step(.into) && editor.selectedRow == ids[2])
    #expect(editor.step(.down) && editor.selectedRow == ids[3])
    #expect(!editor.step(.into))
    #expect(editor.step(.out) && editor.selectedRow == ids[1])
    #expect(editor.step(.out) && editor.closed == [ids[1]])
    #expect(editor.texts[1] == "Any of these fit, 2 rules, closed. Rule 1 of 2 in All of")
    #expect(editor.step(.down) && editor.selectedRow == ids[4])
    #expect(!editor.step(.down))
    #expect(editor.step(.up) && editor.step(.into) && editor.closed.isEmpty)
    #expect(editor.selectedRow == ids[1])
    #expect(editor.step(.up) && editor.selectedRow == ids[0])
    #expect(!editor.step(.up) && !editor.step(.out))

    editor.selectedRow = ids[2]
    editor.remove(ids[2])
    #expect(editor.selectedRow == ids[3])
    editor.remove(ids[3])
    #expect(editor.selectedRow == ids[4], "the group is gone too")
    editor.remove(ids[4])
    #expect(editor.lines.map(\.id) == [ids[0], ids[4]])
}

// MARK: - Cancel while saving, and quitting

/// Holds up reading the list of smart collections, which follows right after saving, or the rules
/// of one.
private struct HeldCatalog: SmartCollectionCatalog {
    let base: any SmartCollectionCatalog
    let gate = ReadGate()
    var holdsRules = false
    /// What reading the rules gives.
    var error: CatalogError?

    func collectionTree() throws -> CollectionTree {
        if !holdsRules { gate.pass() }
        return try base.collectionTree()
    }
    func smartCollection(id: Int64) throws -> SmartCollection {
        if holdsRules { gate.pass() }
        if let error { throw error }
        return try base.smartCollection(id: id)
    }
    func collectionUses() throws -> CollectionUses { try base.collectionUses() }
    func smartCollections() throws -> [CollectionReference] { try base.smartCollections() }
    func itemIDs(inSmartCollection id: Int64) async throws -> [Int64] { try await base.itemIDs(inSmartCollection: id) }
    func matchCount(of rules: RuleTree, editing id: Int64?) async throws -> RuleMatchCount {
        try await base.matchCount(of: rules, editing: id)
    }
}

@MainActor
private extension AppModel {
    /// What saving has to wait for.
    func holdChanges(until gate: AppTestGate) { afterEarlierChanges { _ in await gate.wait() } }

    func hold(rules: Bool = false, error: CatalogError? = nil) throws -> ReadGate {
        let held = HeldCatalog(base: try catalog, holdsRules: rules, error: error)
        environment?.smartCollections = SmartCollections(catalog: held, writer: try catalog)
        return held.gate
    }
}

@MainActor
@Test(arguments: ["Cancel", "Escape"])
func aSaveThatWaitsIsTakenBack(key: String) async throws {
    let model = PreviewFixtures.makeModel()
    await model.readCollections()
    let gate = AppTestGate()
    defer { gate.open() }
    model.holdChanges(until: gate)
    let editor = try await model.edit(nil)
    editor.name = "Rome"
    let sheet = EditorWindow(model, editor)
    defer { sheet.close() }
    #expect(try await sheet.controls()["Add Rule"]?.isEnabled == true)
    model.saveEditedCollection()
    let view = OffscreenWindow(CollectionEditorView(model: model, editor: editor))
    defer { view.close() }
    #expect(view.spokenNames(.staticText).contains("Waiting for earlier changes to be saved. Cancel stops this."))
    #expect(view.isButtonEnabled("Cancel") == true && view.isButtonEnabled("Save") == false)
    #expect(editor.saving == .waiting)
    let isOn = try await sheet.controls().filter { $0.key != "Cancel" && $0.value.isEnabled }.keys.sorted()
    #expect(isOn == [], "no rule can be changed")
    if key == "Escape" {
        sheet.focused = try await sheet.list()
        try await sheet.press(nil, characters: "\u{1b}")
        // Not left to chance: on a slow Mac it is open before the test ends, elsewhere after that.
        await waitUntil { sheet.question != nil && view.question != nil }
        #expect(sheet.question?.alphaValue == 0 && view.question?.alphaValue == 0, "nobody sees them")
    } else {
        #expect(view.pressButton("Cancel"))
    }
    #expect(editor.isAskingToDiscard && !editor.isSaving)
    model.closeEditor(editor)
    let next = try await model.edit(nil)
    next.name = "Florence"
    gate.open()
    await model.newestChange?.value
    #expect(model.collections.editor === next && next.name == "Florence")
    #expect(try model.savedNames == [])
}

@MainActor
@Test func noRuleCanBeChangedWhileASaveWaits() async throws {
    let model = PreviewFixtures.makeModel()
    let gate = AppTestGate()
    defer { gate.open() }
    model.holdChanges(until: gate)
    let editor = try await model.edit(nil)
    editor.name = "Rome"
    let root = try #require(model.folderRows.first).folder.id
    editor.setRule(DraftRule(.folder(root, includesSubfolders: true)), of: editor.lines[1].id)
    let sheet = EditorWindow(model, editor)
    defer { sheet.close() }
    func thoseThatAreOn() async throws -> [String] {
        try await sheet.controls().filter { $0.key != "Cancel" && $0.value.isEnabled }.keys.sorted()
    }
    try #require(try await thoseThatAreOn().contains("Subfolders"))
    model.saveEditedCollection()
    try #require(editor.saving == .waiting)
    #expect(try await thoseThatAreOn() == [])
    // The list gets the keyboard, which draws the rows again.
    sheet.focused = try await sheet.list()
    #expect(try await thoseThatAreOn() == [])
    sheet.focused = nil
    #expect(try await thoseThatAreOn() == [])
}

/// The sheet gets to know the other smart collections while it is open, which draws the rows again.
@MainActor
@Test func noRuleCanBeChangedWhenTheRowsAreDrawnAgainWhileASaveWaits() async throws {
    let model = PreviewFixtures.makeModel()
    let gate = AppTestGate()
    defer { gate.open() }
    model.holdChanges(until: gate)
    let editor = try await model.edit(nil)
    editor.name = "Rome"
    let sheet = EditorWindow(model, editor)
    defer { sheet.close() }
    try #require(try await sheet.controls()["Add Rule"]?.isEnabled == true)
    try #require(try await sheet.controls()["Remove Rule"]?.isEnabled == false, "the only rule stays")
    model.saveEditedCollection()
    try #require(editor.saving == .waiting)
    try await model.create("Florence")
    let isOn = try await sheet.controls().filter { $0.key != "Cancel" && $0.value.isEnabled }.keys.sorted()
    #expect(isOn == [])
    model.cancelEditing(editor)
    try #require(!editor.isSaving)
    #expect(try await sheet.controls()["Add Rule"]?.isEnabled == true)
    #expect(try await sheet.controls()["Remove Rule"]?.isEnabled == false, "still the only rule")
}

/// What was taken back still has its turn among the changes.
@MainActor
@Test func onlyTheLastSaveCounts() async throws {
    let model = PreviewFixtures.makeModel()
    let gate = AppTestGate()
    defer { gate.open() }
    model.holdChanges(until: gate)
    let editor = try await model.edit(nil)
    editor.name = "Rome"
    model.saveEditedCollection()
    model.cancelEditing(editor)
    editor.isAskingToDiscard = false
    editor.name = "Roma"
    model.saveEditedCollection()
    gate.open()
    await model.newestChange?.value
    #expect(try model.savedNames == ["Roma"])
    #expect(model.collections.editor == nil && model.collections.error == nil)
}

@MainActor
@Test func rulesThatAreBeingWrittenCannotBeTakenBack() async throws {
    let model = PreviewFixtures.makeModel()
    await model.readCollections()
    let editor = try await model.edit(nil)
    editor.name = "Rome"
    let gate = try model.hold()
    defer { gate.release() }
    model.saveEditedCollection()
    await waitUntil { gate.didEnter }
    #expect(try model.savedNames == ["Rome"], "it is in the catalog, and only the list isn't read yet")
    let sheet = OffscreenWindow(CollectionEditorView(model: model, editor: editor))
    defer { sheet.close() }
    #expect(sheet.isButtonEnabled("Cancel") == false)
    model.cancelEditing(editor)
    #expect(!editor.isAskingToDiscard && model.collections.editor === editor)
    editor.setRule(DraftRule(.noKeyword), of: editor.lines[1].id)
    editor.add(group: false, to: 0)
    #expect(editor.texts == ["All of these fit, 1 rule", "Color Label is Red. Rule 1 of 1 in All of"], "nothing changes that isn't saved")

    let next = try PreviewFixtures.makeEditor(of: nil)
    model.collections.editor = next
    gate.release()
    await model.newestChange?.value
    #expect(model.collections.editor === next, "only its own sheet closes")
}

@MainActor
@Test func quittingAsksAboutChangedRules() async throws {
    let model = PreviewFixtures.makeModel()
    let italy = try await model.create("Italy")
    let editor = try await model.edit(italy)
    #expect(model.canQuit { _ in }, "nothing has changed")
    editor.name = "Rome"
    let delegate = LibraryAppDelegate()
    delegate.model = model
    var answers: [Bool] = []
    delegate.reply = { answers.append($0) }
    var shownWindowCount = 0
    delegate.showWindow = { shownWindowCount += 1 }
    try #require(delegate.applicationShouldTerminate(.shared) == .terminateLater)
    await waitUntil { editor.isAskingToDiscard }
    #expect(shownWindowCount == 1 && answers.isEmpty, "the question has to be seen")
    // Keep Editing.
    editor.isAskingToDiscard = false
    await waitUntil { !answers.isEmpty }
    #expect(answers == [false])
    #expect(model.collections.editor === editor && editor.name == "Rome")

    // The next time, it asks again.
    try #require(delegate.applicationShouldTerminate(.shared) == .terminateLater)
    await waitUntil { editor.isAskingToDiscard }
    // Something else is still being saved when the user agrees.
    let gate = AppTestGate()
    defer { gate.open() }
    var isSaved = false
    model.afterEarlierChanges { _ in
        await gate.wait()
        isSaved = true
    }
    model.closeEditor(editor)
    await model.leaveTurns()
    #expect(answers == [false])
    gate.open()
    await waitUntil { answers.count == 2 }
    #expect(answers == [false, true] && isSaved)
    #expect(try model.savedNames == ["Italy"])
}

@MainActor
@Test func aSaveThatFailsWhileQuittingKeepsChidoriOpen() async throws {
    let model = PreviewFixtures.makeModel()
    let italy = try await model.create("Italy")
    let gate = AppTestGate()
    defer { gate.open() }
    model.holdChanges(until: gate)
    let editor = try await model.edit(italy)
    editor.name = "Rome"
    model.saveEditedCollection()
    try model.catalog.deleteSmartCollection(italy.id)
    var answers: [Bool] = []
    #expect(!model.canQuit { answers.append($0) })
    gate.open()
    await waitUntil { !answers.isEmpty }
    #expect(answers == [false])
    #expect(!editor.isAskingToDiscard, "first the user has to read this")
    #expect(model.collections.editor === editor)
    #expect(editor.failure == "The smart collection wasn't saved, because it was deleted.")
}

// MARK: - One sheet at a time

@MainActor
@Test(arguments: ["editor", "unreadable"])
func twoSheetsNeverOpenAtOnce(second: String) async throws {
    let model = PreviewFixtures.makeModel()
    let italy = try await model.create("Italy")
    // Without a sheet at all, this fails here and not after the longest wait below.
    try await model.edit(italy)
    model.collections.editor = nil
    let gate = try model.hold(rules: true, error: second == "editor" ? nil : .unreadableSmartCollection(italy))
    defer { gate.release() }
    let slow = Task { await model.editRules(of: italy) }
    await waitUntil { gate.didEnter }
    let editor = try await model.edit(nil)
    gate.release()
    await slow.value
    #expect(model.collections.editor === editor)
    #expect(model.collections.toReplaceRules == nil && model.collections.error == nil)
}

// MARK: - Messages and the sidebar

@MainActor
@Test func messagesGoWithWhatTheyWereAbout() async throws {
    let model = PreviewFixtures.makeModel()
    let italy = try await model.create("Italy")
    model.collections.error = .couldNotCompare(name: "Italy")
    let editor = try await model.edit(italy)
    #expect(model.collections.error == nil)
    editor.failure = "It failed."
    editor.nameProblem = "It is taken."
    editor.name = "Rome"
    #expect(editor.failure == nil && editor.nameProblem == nil)
}

@MainActor
@Test func aNameOfOnlySpacesIsNone() async throws {
    let model = PreviewFixtures.makeModel()
    let editor = try await model.edit(nil)
    editor.name = "  "
    #expect(editor.whyNotSaved(in: model.collections.tree) == "Enter a name.")
    #expect(editor.shownNameProblem(in: model.collections.tree) == nil)
    await model.save()
    #expect(try model.savedNames == [] && model.collections.editor === editor)
}

@MainActor
@Test func theSidebarShowsWhatWasSaved() async throws {
    let model = PreviewFixtures.makeModel()
    let italy = try await model.create("Italy")
    model.expandsCollections = false
    model.collections.unopenable = [italy.id]
    let editor = try await model.edit(italy)
    editor.name = "Rome"
    await model.save()
    #expect(model.expandsCollections)
    #expect(model.collections.unopenable.isEmpty, "it can be opened with other rules")
}

/// The update may have read the rules from before.
@MainActor
@Test func newRulesAreShownAfterAnUpdateThatIsRunning() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let id = try await browser.createItaly().id
    browser.comparison.wait = { _ in }
    await model.openCollection(id)
    try browser.requireOpen("Italy")
    let shown = browser.shown
    let editor = try await model.edit(model.collections.collection(id))
    let update = try await browser.startHeld { await $0.showNewRules() }
    editor.setRule(DraftRule(.path("/Other/")), of: editor.lines[1].id)
    await model.save()
    await waitUntilMainThreadIsIdle()
    try #require(browser.shown == shown)
    browser.catalog.release()
    await update.value
    #expect(try Set(browser.shown) == Set(browser.ids(in: browser.other)))
}

// MARK: - The keys in a row

@MainActor
@Test func aHeldDeleteRemovesOneRow() async throws {
    let model = PreviewFixtures.makeModel()
    let editor = try await model.edit(try await model.create("Italy", .all([red, .noKeyword, .kind(.photo)])))
    let sheet = EditorWindow(model, editor)
    defer { sheet.close() }
    sheet.focused = try await sheet.list()
    try await sheet.press(.delete)
    #expect(editor.lines.count == 3)
    for _ in 1...3 { try await sheet.press(.delete, isRepeat: true) }
    #expect(editor.lines.count == 3)
}

@MainActor
@Test func escapeInAControlGoesBackToTheRule() async throws {
    let model = PreviewFixtures.makeModel()
    let editor = try await model.edit(nil)
    editor.name = "Rome"
    editor.setRule(DraftRule(.captured(DraftDates(form: .between, first: editor.today, last: editor.today))), of: editor.lines[1].id)
    let sheet = EditorWindow(model, editor)
    defer { sheet.close() }
    let list = try await sheet.list()
    for name in ["How it is meant", "First day", "Add Rule"] {
        let control = try await sheet.controls()[name]
        let focused: NSControl = try #require(control)
        sheet.focused = focused
        try #require(sheet.focused !== list)
        try await sheet.press(nil, characters: "\u{1b}")
        #expect(sheet.focused === list, "\(name)")
        #expect(!editor.isAskingToDiscard && model.collections.editor === editor)
    }
}

@MainActor
@Test func spacePressesTheControlThatHasTheKeyboard() async throws {
    let model = PreviewFixtures.makeModel()
    let rome = try model.keywordID("Italy > Rome")
    let editor = try await model.edit(try await model.create("Rome", .keyword(rome, includesNested: true)))
    let sheet = EditorWindow(model, editor)
    defer { sheet.close() }
    let nested = try await sheet.controls()["Nested"]
    let focusedNested: NSControl = try #require(nested)
    sheet.focused = focusedNested
    try await sheet.press(nil, characters: " ")
    #expect(editor.texts[1] == "Keyword has Italy, Rome. Rule 1 of 1 in All of")
    #expect((nested as? NSButton)?.state == .off && sheet.focused === nested)
    try await sheet.press(nil, characters: " ", isRepeat: true)
    #expect(editor.texts[1] == "Keyword has Italy, Rome. Rule 1 of 1 in All of", "once, however long it is held")
    let add = try await sheet.controls()["Add Rule"]
    let focusedAdd: NSControl = try #require(add)
    sheet.focused = focusedAdd
    try await sheet.press(nil, characters: " ")
    #expect(editor.lines.count == 3)

    // An open menu would be on the user's screen and wait for a key, so this takes the place of
    // what opens it.
    let menu = try await sheet.controls()["How it is meant"]
    let focusedMenu: NSControl = try #require(menu)
    sheet.focused = focusedMenu
    var openedCount = 0
    let method = try #require(class_getInstanceMethod(NSPopUpButton.self, #selector(NSButton.performClick)))
    let opens: @convention(block) (AnyObject, AnyObject?) -> Void = { button, _ in
        if button === menu { openedCount += 1 }
    }
    let original = method_setImplementation(method, imp_implementationWithBlock(opens))
    defer { method_setImplementation(method, original) }
    try sheet.send(" ")
    #expect(openedCount == 1)
}

@MainActor
@Test func aButtonThatGoesOffGivesTheKeyboardBack() async throws {
    let model = PreviewFixtures.makeModel()
    let editor = try await model.edit(try await model.create("Italy", .all([red, .noKeyword])))
    let sheet = EditorWindow(model, editor)
    defer { sheet.close() }
    let list = try await sheet.list()
    editor.selectedRow = editor.lines[1].id
    // Both rows have such a button, and this finds the one of the last row.
    let found = try await sheet.controls()["Remove Rule"]
    let button = try #require(found)
    sheet.focused = button
    try #require(sheet.focused === button)
    editor.remove(editor.lines[1].id)
    await waitUntil { !button.isEnabled && sheet.focused === list }
}

// MARK: - Deep groups

private extension CollectionRule {
    /// These rules inside so many groups.
    static func nested(_ rules: [CollectionRule], groups: Int) -> CollectionRule {
        (0..<groups).reduce(.all(rules)) { rule, _ in .all([.kind(.photo), rule]) }
    }
}

/// The widest rows there are: two days, and something that was deleted.
private func wideRules() throws -> [CollectionRule] {
    let days = CollectionRule.captured(try #require(CaptureDateRange(from: 1_735_603_200_000, before: 1_767_225_600_000)))
    return [
        days, .not(days), .not(.numberOfKeywords(.between(try #require(NumberOfKeywords(0)), and: try #require(NumberOfKeywords(9_999))))),
        .keyword(99, includesNested: true), .folder(99, includesSubfolders: true), .collection(99),
        .captured(try #require(CaptureDateRange(from: 5, before: 9))),
    ]
}

/// In `WindowTests`, because the scroll bars count for the whole process.
extension WindowTests {
    @Test(arguments: [0, 1, 4, 7], PreferredScrollBars.all)
    func theButtonsOfDeepRulesStayInTheSheet(groups: Int, scrollBars: NSScroller.Style) async throws {
        PreferredScrollBars.style = scrollBars
        defer { PreferredScrollBars.style = nil }
        let model = PreviewFixtures.makeModel()
        let editor = try PreviewFixtures.makeEditor(of: .nested(try wideRules(), groups: groups))
        let sheet = EditorWindow(model, editor, width: CollectionEditorView.minWidth)
        defer { sheet.close() }
        let list = try await sheet.list()
        let area = list.convert(list.bounds, to: nil)
        #expect(area.minX == 16 && area.maxX == CollectionEditorView.minWidth - 16, "the rows don't make the sheet wider")
        let controls = try await sheet.allControls().filter { $0.enclosingScrollView != nil && !($0 is NSScroller) }
        try #require(controls.count > 10)
        for control in controls {
            let frame = control.convert(control.bounds, to: nil)
            #expect(frame.minX >= area.minX + 8 && frame.maxX <= area.maxX - 8, "\(control.accessibilityLabel() ?? "")")
        }
        let removing = controls.filter { $0.accessibilityLabel()?.hasPrefix("Remove") == true }
        #expect(Set(removing.map { $0.convert($0.bounds, to: nil).maxX }).count == 1, "they stand in a column")
        // Each group is still further in than the one around it.
        let menus = controls.filter { ["What the rule is about", "How the rules count together"].contains($0.accessibilityLabel()) }
        let left = Set(menus.map { $0.convert($0.bounds, to: nil).minX }).sorted()
        #expect(left.count == groups + 2)
        #expect(zip(left, left.dropFirst()).allSatisfy { $1 - $0 >= 8 })
    }
}

// MARK: - In the window

@MainActor
private extension HostedApp {
    /// The sheet with the rules.
    func editorSheet() async throws -> NSWindow {
        try #require(model.collections.editor != nil)
        window.openForSheets()
        await waitUntil { self.window.attachedSheet.map { self.views(RuleListView.self, in: $0.contentView).count == 1 } == true }
        await settle()
        let sheet = try #require(window.attachedSheet)
        try #require(sheet.alphaValue == 0, "nobody sees it")
        return sheet
    }

    func ruleList(in sheet: NSWindow) throws -> RuleListView {
        try #require(views(RuleListView.self, in: sheet.contentView).first)
    }

    /// Presses a key as macOS does: its first view gets it, and then those around it.
    func press(_ key: Key, _ modifiers: NSEvent.ModifierFlags = [], in sheet: NSWindow) async throws {
        try #require(sheet.firstResponder).keyDown(with: try keyEvent(key, modifiers))
        await settle()
    }

    func tab(in sheet: NSWindow, back: Bool = false) async throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: back ? .shift : [], timestamp: 0,
            windowNumber: sheet.windowNumber, context: nil, characters: back ? "\u{19}" : "\t",
            charactersIgnoringModifiers: back ? "\u{19}" : "\t", isARepeat: false, keyCode: 48))
        try #require(sheet.firstResponder).keyDown(with: event)
        await settle()
    }

    /// The label of the control that has the keyboard.
    func focused(in sheet: NSWindow) -> String? {
        let view = (sheet.firstResponder as? NSText)?.delegate as? NSView ?? sheet.firstResponder as? NSView
        return view?.accessibilityLabel()
    }
}

extension WindowTests {
    @Test func theEditorOpensWhereTheSmartCollectionsAre() async throws {
        let model = PreviewFixtures.makeCollectionsModel()
        let italy = try #require(model.collections.tree?.collections.first)
        // The menu bar.
        func library() -> NSMenu { NSHostingMenu(rootView: LibraryMenuItems(model: model)) }
        #expect(grayItems(library())["Edit Rules…"] != nil && grayItems(library())["New Smart Collection…"] == nil)
        let menu = library()
        menu.update()
        let new = try #require(menu.items.first { $0.title == "New Smart Collection…" })
        #expect(new.keyEquivalent == "n" && new.keyEquivalentModifierMask == .command)
        model.collections.highlighted = .collection(italy.id)
        #expect(grayItems(library())["Edit Rules…"] == nil)

        let add = OffscreenWindow(CollectionAddItems(model: model))
        defer { add.close() }
        try #require(add.pressButton("New Smart Collection…"))
        await waitUntil { model.collections.editor != nil }
        #expect(model.collections.editor?.collection == nil)
        #expect(grayItems(library())["New Smart Collection…"] != nil, "one at a time")
        model.collections.editor = nil

        let items = model.collectionMenu(for: [.collection(italy.id)])
        items.first { $0.title == "Edit Rules…" }?.action()
        await waitUntil { model.collections.editor?.collection == italy }
    }

    @Test func withoutSmartCollectionsTheSidebarOffersANewOne() async throws {
        let model = PreviewFixtures.makeModel()
        await model.readCollections()
        let sidebar = OffscreenWindow(LibrarySidebar(model: model), width: 260, height: 500)
        defer { sidebar.close() }
        try #require(sidebar.spokenNames(.staticText).contains("No collections yet."))
        try #require(sidebar.pressButton("New Smart Collection…"))
        await waitUntil { model.collections.editor != nil }
        await model.save()
        try await model.create("Italy")
        await waitUntil { !sidebar.spokenNames(.staticText).contains("No collections yet.") }
    }

    /// Return opens one, and edits it once it is open.
    @Test func returnAndADoubleClickEdit() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let id = try await browser.createItaly().id
        try await model.edit(model.collections.collection(id))
        model.collections.editor = nil
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        let list = try #require(app.views(NSOutlineView.self).first { $0.accessibilityLabel() == "Collections" })
        model.collections.highlighted = .collection(id)
        await app.settle()
        app.window.makeFirstResponder(list)
        try app.pressAnywhere("\r")
        await waitUntil { model.openName == "Italy" && model.openContents != nil }
        #expect(model.collections.editor == nil)
        try app.pressAnywhere("\r")
        await waitUntil { model.collections.editor != nil }
        model.collections.editor = nil

        // AppKit knows the clicked row only while it handles a click, and would then wait for the
        // mouse button. So this answers for it while the action runs.
        let row = try #require((0..<list.numberOfRows).first { list.rowView(atRow: $0, makeIfNecessary: true) != nil })
        let method = try #require(class_getInstanceMethod(NSTableView.self, #selector(getter: NSTableView.clickedRow)))
        let clickedRow: @convention(block) (AnyObject) -> Int = { _ in row }
        let original = method_setImplementation(method, imp_implementationWithBlock(clickedRow))
        list.sendAction(list.doubleAction, to: list.target)
        method_setImplementation(method, original)
        // The rules are read on another thread first.
        await waitUntil { model.collections.editor != nil }
        #expect(model.collections.editor?.collection?.id == id)
    }

    @Test func iMakeASmartCollectionWithTheKeysAlone() async throws {
        let model = PreviewFixtures.makeModel()
        await model.readCollections()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        await model.newSmartCollection()
        let sheet = try await app.editorSheet()
        let editor = try #require(model.collections.editor)
        // What VoiceOver says about the number of photos would come at any time.
        editor.matches.wait = { _ in try await Task.sleep(for: .seconds(86_400)) }
        try #require(sheet.firstResponder is NSText, "the name")
        for letter in "Rome" { try app.pressAnywhere(String(letter), in: sheet) }
        await app.settle()
        #expect(editor.name == "Rome")
        let list = try app.ruleList(in: sheet)
        // The Tab key, whatever Keyboard Navigation is set to.
        (sheet.firstResponder as? NSText)?.doCommand(by: #selector(NSResponder.insertTab(_:)))
        await app.settle()
        #expect(sheet.firstResponder === list)
        #expect(list.accessibilityRole() == .list && list.accessibilityLabel() == "Rules")
        #expect(list.accessibilityValue() as? String == "Color Label is Red. Rule 1 of 1 in All of")

        try await app.press(.returnKey, in: sheet)
        #expect(app.focused(in: sheet) == "What the rule is about")
        let menu = try #require(sheet.firstResponder as? NSPopUpButton)
        #expect(menu.itemTitles == [
            "Rating and Label", "Rating", "Color Label", "Keywords", "Keyword", "Number of Keywords",
            "File", "Capture Date", "Kind", "Source", "Folder", "Path", "Collection",
        ])
        menu.menu?.performActionForItem(at: menu.indexOfItem(withTitle: "Path"))
        await app.settle()
        #expect(editor.texts[1] == "Path contains no text. Rule 1 of 1 in All of")
        #expect(app.focused(in: sheet) == "What the rule is about", "the menu keeps the keyboard")
        try await app.tab(in: sheet)
        #expect(app.focused(in: sheet) == "How it is meant")
        #expect((sheet.firstResponder as? NSPopUpButton)?.itemTitles == ["contains", "doesn't contain"])
        try await app.tab(in: sheet)
        #expect(app.focused(in: sheet) == "Text in the path")
        for letter in "/Rome/" { try app.pressAnywhere(String(letter), in: sheet) }
        await app.settle()
        try await app.press(.escape, in: sheet)
        #expect(sheet.firstResponder === list, "back to the rule, and the sheet stays")
        #expect(model.collections.editor === editor && !editor.isAskingToDiscard)

        _ = await announcements.said(in: app)
        try await app.press(.up, in: sheet)
        #expect(editor.selectedRow == 0)
        #expect(await announcements.said(in: app) == ["All of these fit, 1 rule"])
        try await app.press(.returnKey, in: sheet)
        try await app.tab(in: sheet)
        #expect(app.focused(in: sheet) == "Add Rule")
        click(sheet.firstResponder as? NSButton)
        await app.settle()
        #expect(sheet.firstResponder === list && editor.lines.count == 3 && editor.selectedRow == editor.lines[2].id)
        try await app.press(.delete, in: sheet)
        #expect(editor.lines.count == 2)
        let save = try app.keyEvent(.returnKey, .command)
        #expect(sheet.performKeyEquivalent(with: save))
        await waitUntil { app.window.attachedSheet == nil }
        #expect(model.collections.editor == nil)
        #expect(try model.rules("Rome") == .all([.pathContains(try #require(PathText("/Rome/")))]))
    }

    /// With changes it would ask, which `cancelingSavesNothing` tests: here the question would be a
    /// window on the user's screen.
    @Test func escapeInTheListClosesTheSheet() async throws {
        let model = PreviewFixtures.makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        _ = try await model.edit(nil)
        let sheet = try await app.editorSheet()
        sheet.makeFirstResponder(try app.ruleList(in: sheet))
        try await app.press(.escape, in: sheet)
        #expect(model.collections.editor == nil)
        await waitUntil { app.window.attachedSheet == nil }
    }

    /// macOS closes sheets before it asks chidori to quit, unless they forbid quitting.
    @Test(arguments: [true, false])
    func macOSCanQuitWhileTheSheetIsOpen(hasChanges: Bool) async throws {
        let model = PreviewFixtures.makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        let editor = try await model.edit(nil)
        let sheet = try await app.editorSheet()
        #expect(!sheet.preventsApplicationTerminationWhenModal)
        // SwiftUI's answer to macOS, which has no public name.
        let dismiss = NSSelectorFromString("_dismissModalForTerminate")
        try #require(sheet.responds(to: dismiss))
        guard hasChanges else {
            _ = sheet.perform(dismiss)
            await waitUntil { app.window.attachedSheet == nil }
            #expect(model.collections.editor == nil)
            return
        }
        editor.name = "Rome"
        _ = sheet.perform(dismiss)
        await app.settle()
        #expect(model.collections.editor === editor && app.window.attachedSheet === sheet, "chidori asks first")

        // Nor does a window that goes away take the changes with it.
        app.closeForGood()
        await app.settle()
        #expect(model.collections.editor === editor && editor.name == "Rome")
    }

    /// New rules that take the place of unreadable ones can be saved as they are. So nothing has
    /// changed in the sheet, but it says how saving goes.
    @Test(arguments: ["closes", "quits"])
    func theSheetStaysWhileASaveWaits(window: String) async throws {
        let model = PreviewFixtures.makeModel()
        let italy = try await model.create("Italy", .noKeyword)
        await model.replaceRules(of: italy)
        let editor = try #require(model.collections.editor)
        try #require(!editor.hasChanges)
        let gate = AppTestGate()
        defer { gate.open() }
        model.holdChanges(until: gate)
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        let sheet = try await app.editorSheet()
        model.saveEditedCollection()
        try #require(editor.saving == .waiting)
        if window == "closes" {
            app.closeForGood()
        } else {
            // As in `macOSCanQuitWhileTheSheetIsOpen`.
            _ = sheet.perform(NSSelectorFromString("_dismissModalForTerminate"))
        }
        await app.settle()
        #expect(model.collections.editor === editor && editor.saving == .waiting)
        #expect(model.spokenText == nil)
        if window == "quits" { #expect(app.window.attachedSheet === sheet) }

        gate.open()
        await model.newestChange?.value
        #expect(model.collections.editor == nil)
        #expect(model.spokenText?.text == "Saved the smart collection “Italy”")
        #expect(try model.rules("Italy") == .all([red]))
    }

    @Test(arguments: ["editor", "filter", "delete", "replace", "name", "delete folder"])
    func whatOpensASheetIsOffWhileOneIsOpen(open: String) async throws {
        let model = PreviewFixtures.makeCollectionsModel()
        await model.readKeywordTree()
        await model.filter(keywords: [], labels: [.red])
        let italy = try #require(model.collections.tree?.collections.first)
        model.collections.highlighted = .collection(italy.id)
        let trips = try #require(model.collections.tree?.folders.first)
        let sidebar = OffscreenWindow(LibrarySidebar(model: model), width: 260, height: 500)
        defer { sidebar.close() }
        // Somewhere to move Trips to.
        try model.addCollectionFolder("Work")
        await model.readCollections()
        let items = ["New Smart Collection…", "New Collection Folder…", "Edit Rules…", "Rename Smart Collection…",
            "New One Like This…", "Duplicate Smart Collection", "Move Smart Collection to", "Delete Smart Collection…"]
        func areOff() -> [Bool] {
            let gray = grayItems(NSHostingMenu(rootView: LibraryMenuItems(model: model)))
            return items.map { gray[$0] != nil } + model.collectionMenu(for: [.collection(italy.id)]).map { !$0.isEnabled }
                + model.collectionMenu(for: [.folder(trips.id)]).map { !$0.isEnabled }
                + [!model.canSaveFilter, sidebar.isButtonEnabled("New Smart Collection or Collection Folder") == false]
        }
        #expect(areOff() == Array(repeating: false, count: 23))
        #expect(sidebar.tooltips().contains("New Smart Collection (⌘N) or Collection Folder"))
        switch open {
        case "editor": try await model.edit(italy)
        case "filter": model.askToSaveFilter()
        case "delete": model.askToDelete(italy)
        case "name": model.newCollectionFolder()
        case "delete folder": model.askToDelete(trips)
        default: model.collections.toReplaceRules = italy
        }
        await waitUntilMainThreadIsIdle()
        #expect(areOff() == Array(repeating: true, count: 23))
        // A key or a double-click can still ask for one.
        let (editor, naming) = (model.collections.editor, model.collections.naming)
        await model.editRules(of: italy)
        model.newCollectionFolder()
        model.askToDelete(trips)
        model.askToRename(.collection(italy))
        model.duplicate(italy)
        model.move(.collection(italy.id), to: nil)
        await model.newestChange?.value
        #expect(model.collectionRows == ["Trips(Italy)", "Work", "To Print"])
        await model.newSmartCollection()
        model.askToSaveFilter()
        model.askToDelete(italy)
        #expect(model.collections.editor === editor)
        #expect(model.collections.naming === naming)
        #expect((model.collections.folderToDelete != nil) == (open == "delete folder"))
        #expect((model.collections.filterToSave != nil) == (open == "filter"))
        #expect((model.collections.toDelete != nil) == (open == "delete"))
    }

    /// The frame is blue only while the list has the keyboard.
    @Test(.enabled(if: PretendWindow.canBePictured, "The display is asleep"), arguments: [NSAppearance.Name.aqua, .darkAqua])
    func theChosenRowCanAlwaysBeSeen(appearance: NSAppearance.Name) async throws {
        let model = PreviewFixtures.makeModel()
        let window = PretendWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 440), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        let editor = try await model.edit(nil)
        window.contentView = NSHostingView(rootView: CollectionEditorView(model: model, editor: editor))
        defer {
            window.contentView = nil
            window.close()
        }
        await waitUntilMainThreadIsIdle()
        window.layoutIfNeeded()
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        let content = try #require(window.contentView)
        let list = try #require(all(content).lazy.compactMap { $0 as? RuleListView }.first)
        try #require(window.firstResponder !== list && !window.isKeyWindow, "the name has it")
        let area = list.convert(list.bounds, to: nil)
        // Where the left edge of the second row's frame is, far from its corners. A row has 30
        // points and there are 2 between them, beside a margin of 8.
        let edge = NSRect(x: area.minX + 4, y: area.maxY - 8 - 32 - 20, width: 8, height: 10)
        let without = try await window.picture(showing: [edge])
        #expect(without.contrast(in: edge) >= 3)
        window.makeFirstResponder(list)
        await waitUntilMainThreadIsIdle()
        let behind = try await window.picture(showing: [edge])
        #expect(behind.largestDifference(from: without, in: edge) < 20, "another app is in front")
        window.isInFront = true
        await waitUntilMainThreadIsIdle()
        let with = try await window.picture(showing: [edge])
        #expect(with.contrast(in: edge) >= 3)
        #expect(with.largestDifference(from: without, in: edge) > 100, "it is blue now")
    }

    /// Scenario: Naming a label, in features/labeling/own-label-names.feature. Settings can be open
    /// beside the sheet.
    @Test func aRuleSaysTheUsersNameOfALabelAtOnce() async throws {
        let model = PreviewFixtures.makeModel()
        let editor = try await model.edit(nil)
        let window = EditorWindow(model, editor)
        defer { window.close() }
        let id = editor.lines[1].id
        editor.setRule(DraftRule(.label(.blue)), of: id)
        #expect((try await window.controls()["Color label"] as? NSPopUpButton)?.titleOfSelectedItem == "Blue")
        model.labelNaming.type("To print", for: .blue)
        model.saveLabelName(.blue)
        await model.newestChange?.value
        let menu = try #require(try await window.controls()["Color label"] as? NSPopUpButton)
        #expect(menu.titleOfSelectedItem == "To print (blue label)")
        #expect(menu.itemTitles == ["No label", "Red", "Yellow", "Green", "To print (blue label)", "Purple"])
        #expect(menu.selectedItem?.image?.accessibilityDescription == "To print (blue label)")
        let line = try #require(editor.lines.first { $0.id == id })
        #expect(EditorText.spoken(line, isClosed: false, in: editor.context, labels: model.labelText)
            .contains("is To print (blue label)"))
    }

    @Test func eachKindHasItsControls() async throws {
        let model = PreviewFixtures.makeModel()
        let rome = try model.keywordID("Italy > Rome")
        let day = CaptureDay(containing: 1_704_067_200_000)
        let editor = try await model.edit(nil)
        let window = EditorWindow(model, editor)
        defer { window.close() }
        let id = editor.lines[1].id
        var found = try await window.controls()
        #expect((found["Color label"] as? NSPopUpButton)?.itemTitles == ["No label", "Red", "Yellow", "Green", "Blue", "Purple"])
        let kinds = try #require(found["What the rule is about"] as? NSPopUpButton)
        func choose(_ title: String, in menu: NSControl?) throws {
            let menu = try #require(menu as? NSPopUpButton)
            menu.menu?.performActionForItem(at: menu.indexOfItem(withTitle: title))
        }
        try choose("Kind", in: kinds)
        found = try await window.controls()
        #expect((found["Kind of file"] as? NSPopUpButton)?.itemTitles == ["Photo", "Video", "Other file"])
        try choose("is not", in: found["How it is meant"])
        found = try await window.controls()
        try choose("Video", in: found["Kind of file"])
        #expect(editor.draft[id]?.content == .rule(DraftRule(.kind(.video), isNegated: true)))

        try choose("Rating", in: kinds)
        #expect(editor.draft[id]?.content == .rule(DraftRule(.rating(.atLeast(.one)))))
        found = try await window.controls()
        let ratings = try #require(found["Rating"] as? NSPopUpButton)
        #expect(ratings.itemTitles == [
            "1 star or more", "2 stars or more", "3 stars or more", "4 stars or more", "5 stars", "No rating", "Rejected",
        ], "the words and the order of the filter")
        for title in ratings.itemTitles {
            try choose(title, in: ratings)
            _ = try await window.controls()
            #expect(ratings.titleOfSelectedItem == title)
            #expect(ratings.sizeThatFits(.zero).width <= ratings.frame.width, "\(title) needs \(ratings.sizeThatFits(.zero).width)")
        }
        #expect(editor.draft[id]?.content == .rule(DraftRule(.rating(.rejected))))
        let starsHint = "Also finds rejected photos and those without a rating."
        try choose("4 stars or more", in: ratings)
        #expect(try await !window.texts().contains(starsHint))
        found = try await window.controls()
        try #require((found["How it is meant"] as? NSPopUpButton)?.itemTitles == ["is", "is not"])
        try choose("is not", in: found["How it is meant"])
        #expect(editor.draft[id]?.content == .rule(DraftRule(.rating(.atLeast(.four)), isNegated: true)))
        #expect(try await window.texts().contains(starsHint))

        try choose("Capture Date", in: kinds)
        found = try await window.controls()
        #expect((found["How it is meant"] as? NSPopUpButton)?.itemTitles == [
            "is between", "is from", "is before", "is not between", "is not from", "is not before",
        ])
        let first = try #require(found["First day"] as? NSDatePicker)
        first.dateValue = day.date
        first.sendAction(first.action, to: first.target)
        let dates = DraftDates(form: .between, first: day, last: editor.today)
        #expect(editor.draft[id]?.content == .rule(DraftRule(.captured(dates))))
        found = try await window.controls()
        try choose("is not before", in: found["How it is meant"])
        found = try await window.controls()
        #expect(found["Last day"] == nil && found["Day"] is NSDatePicker)
        #expect((found["Day"] as? NSDatePicker)?.dateValue == day.date)
        #expect(try await window.texts().contains("Also finds photos without a capture date."))

        try choose("Keyword", in: kinds)
        found = try await window.controls()
        #expect((found["Nested"] as? NSButton)?.state == .on)
        #expect(editor.whyNotSaved(in: nil) == "Enter a name.")
        editor.name = "Rome"
        #expect(editor.whyNotSaved(in: nil) == "Choose a keyword.")
        editor.setRule(DraftRule(.keyword(rome, includesNested: true)), of: id)
        found = try await window.controls()
        #expect((found["Keyword: Italy > Rome"] as? NSButton)?.title == "Italy > Rome")
        click(found["Nested"])
        #expect(editor.draft[id]?.content == .rule(DraftRule(.keyword(rome, includesNested: false))))
        #expect((found["Remove Rule"] as? NSButton)?.isEnabled == false, "the last rule")
    }

    @Test func theNumberOfKeywordsIsTyped() async throws {
        let model = PreviewFixtures.makeModel()
        let editor = try await model.edit(nil)
        editor.name = "Few"
        let window = EditorWindow(model, editor)
        defer { window.close() }
        let id = editor.lines[1].id
        func menu(_ label: String) async throws -> NSPopUpButton {
            let menu = try #require(try await window.controls()[label] as? NSPopUpButton)
            #expect(menu.sizeThatFits(.zero).width <= menu.frame.width, "\(menu.titleOfSelectedItem ?? "") is cut off")
            return menu
        }
        func choose(_ title: String, in label: String) async throws {
            let menu = try await menu(label)
            // Without such an item, macOS would end the tests.
            let item = try #require(menu.itemTitles.firstIndex(of: title), "\(title) isn't in the menu")
            menu.menu?.performActionForItem(at: item)
        }
        func type(_ text: String, in label: String) async throws {
            let field = try #require(try await window.controls()[label] as? NSTextField)
            field.stringValue = text
            NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
        }
        let comparing = "How it is meant", what = "What the rule is about"
        #expect(try await !window.texts().contains(EditorText.countsAsOneSpoken))
        try await choose("Number of Keywords", in: what)
        #expect(try await window.texts().contains(EditorText.countsAsOneSpoken))
        #expect(try await menu(what).titleOfSelectedItem == "Number of Keywords")
        #expect(editor.texts[1] == "Number of Keywords is 1. Rule 1 of 1 in All of")
        #expect(editor.whyNotSaved(in: nil) == nil, "a new rule can be saved")

        try await type("", in: "Number")
        #expect(editor.whyNotSaved(in: nil) == "Enter a whole number from 0 to 9,999.")
        try await type("5", in: "Number")
        for name in try await menu(comparing).itemTitles {
            try await choose(name, in: comparing)
            #expect(try await menu(comparing).titleOfSelectedItem == name)
        }
        #expect(editor.texts[1] == "Number of Keywords is between 5 and 5. Rule 1 of 1 in All of")
        #expect(try await window.controls()["Number"] == nil)
        try await type("7", in: "First number")
        try await type("3", in: "Second number")
        #expect(editor.draft[id]?.content == .rule(DraftRule(.numberOfKeywords(DraftNumbers(form: .between, first: "7", last: "3")))))
        await model.save()
        let (three, seven) = (try #require(NumberOfKeywords(3)), try #require(NumberOfKeywords(7)))
        #expect(try model.rules("Few") == .all([.numberOfKeywords(.between(three...seven))]))
    }

    @Test func anotherSmartCollectionIsInTheMenuOfItsFolder() async throws {
        let model = PreviewFixtures.makeCollectionsModel()
        let collections = try #require(model.collections.tree).collections
        let (italy, toPrint) = (try #require(collections.first), try #require(collections.last))
        let editor = try await model.edit(toPrint)
        let id = editor.lines[1].id
        editor.setRule(DraftRule(.collection(nil), isNegated: true), of: id)
        let window = EditorWindow(model, editor)
        defer { window.close() }
        func button() async throws -> NSPopUpButton {
            try #require(try await window.controls()["Smart collection"] as? NSPopUpButton)
        }
        #expect(try await button().itemTitles == ["Choose…", "Trips"], "To Print can't use itself")
        #expect(try await button().acceptsFirstResponder)
        let submenu = try #require(try await button().menu?.items.last?.submenu)
        try #require(submenu.items.map(\.title) == ["Italy"])
        submenu.performActionForItem(at: 0)
        #expect(editor.draft[id]?.content == .rule(DraftRule(.collection(italy.id), isNegated: true)))
        #expect(try await button().itemTitles.first == "Trips/Italy")
        #expect(try await button().accessibilityValue() as? String == "Trips/Italy")
        #expect(try await button().menu?.items.last?.submenu?.items.first?.state == .on)
        await model.save()
        #expect(try model.rules("To Print") == .all([.not(.collection(italy.id))]))
        #expect(model.collections.editor == nil)
    }

    @Test func withoutOthersTheMenuSaysSo() async throws {
        let model = PreviewFixtures.makeModel()
        let editor = try await model.edit(try await model.create("Italy"))
        editor.setRule(DraftRule(.collection(nil)), of: editor.lines[1].id)
        let window = EditorWindow(model, editor)
        defer { window.close() }
        let button = try #require(try await window.controls()["Smart collection"] as? NSPopUpButton)
        button.menu?.update()
        #expect(button.itemTitles == ["Choose…", "There are no others that it can use."])
        #expect(button.lastItem?.isEnabled == false)
    }

    @Test func aFolderIsChosenInTheTree() async throws {
        let model = PreviewFixtures.makeModel()
        let root = try #require(model.folderList.rows.first).folder
        let window = FolderWindow(model.folderList, chosen: root.id)
        defer { window.close() }
        let tree = try await window.tree()
        #expect(tree.accessibilityLabel() == "Folder for the rule")
        #expect(tree.selectedRow == 0)
        tree.selectRowIndexes([1], byExtendingSelection: false)
        #expect(window.chosen.isEmpty, "the arrow keys only go there")
        tree.keyDown(with: try window.key("\r"))
        let second = try #require(model.folderNodes.first?.children.first).id
        #expect(window.chosen == [second])
        tree.keyDown(with: try window.key("\u{1b}"))
        #expect(window.chosen == [second, nil])
        // AppKit sends the action after a click on a row.
        _ = tree.sendAction(tree.action, to: tree.target)
        #expect(window.chosen == [second, nil, second])
    }

    /// From the button in the row to the folder in the rule. The keyboard is enough for it.
    @Test(arguments: ["click", "Space"])
    func theFolderTreeOpensFromItsButton(how: String) async throws {
        let model = PreviewFixtures.makeModel()
        model.labelNaming.type("To print", for: .red)
        model.saveLabelName(.red, isAgain: true)
        await model.newestChange?.value
        let editor = try await model.edit(nil)
        let rule = editor.lines[1].id
        editor.setRule(DraftRule(.folder(nil, includesSubfolders: true), isNegated: true), of: rule)
        let window = PretendWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 440), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: CollectionEditorView(model: model, editor: editor))
        defer {
            window.contentView = nil
            window.close()
        }
        window.openForSheets()
        await waitUntilMainThreadIsIdle()
        func all(_ view: NSView?) -> [NSView] { view.map { [$0] + $0.subviews.flatMap(all) } ?? [] }
        func tree() -> NSOutlineView? {
            (window.childWindows ?? []).flatMap { all($0.contentView) }.lazy.compactMap { $0 as? NSOutlineView }.first
        }
        let button = try #require(all(window.contentView).lazy.compactMap { $0 as? NSButton }
            .first { $0.accessibilityLabel() == "Choose a Folder" })
        if how == "Space" {
            window.makeFirstResponder(button)
            try #require(window.firstResponder === button)
            button.keyDown(with: try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)))
        } else {
            click(button)
        }
        await waitUntil { window.childWindows?.isEmpty == false }
        await waitUntilMainThreadIsIdle()
        let folders = try #require(tree())
        #expect(folders.accessibilityLabel() == "Folder for the rule")
        #expect(folders.window?.firstResponder === folders, "the arrow keys go through it at once")
        let tooltips = (0..<folders.numberOfRows).map {
            folders.view(atColumn: 0, row: $0, makeIfNecessary: true)?.toolTip ?? ""
        }
        #expect(tooltips.contains { $0.hasSuffix("\nTo print (red label)") }, "\(tooltips)")
        folders.selectRowIndexes([0], byExtendingSelection: false)
        _ = folders.sendAction(folders.action, to: folders.target)
        await waitUntil { tree() == nil }
        #expect(editor.texts[1] == "Folder is not in Library and its subfolders. Rule 1 of 1 in All of")
    }

    /// A folder in the sidebar would be looked into on the NAS. Here it has no triangle.
    @Test func choosingAFolderNeverAsksTheNAS() async throws {
        let rows = try [("Library", nil), ("Library/A", 1), ("Library/B", 1)].enumerated().map { index, row in
            LibraryFolderRow(folder: try Folder(
                id: Int64(index + 1), volumeID: 1, parentID: row.1, path: RelativePath(row.0), indexState: .notIndexed,
                subfoldersKnown: false), depth: index == 0 ? 0 : 1)
        }
        let list = FolderList(rows: rows)
        try #require(list.nodes.first?.children.map(\.mayHaveChildren) == [true, true])
        let window = FolderWindow(list, chosen: nil)
        defer { window.close() }
        let tree = try await window.tree()
        try #require(tree.numberOfRows == 3)
        #expect((0..<3).map { tree.isExpandable(tree.item(atRow: $0)) } == [true, false, false])
        #expect(window.texts().contains(EditorText.foldersNotRead))
    }

    /// The chosen one is in view, however many there are, and only the rows in view get views.
    @Test func thousandsOfFoldersOpenAtTheChosenOne() async throws {
        var rows = [LibraryFolderRow(folder: try Folder(
            id: 1, volumeID: 1, parentID: nil, path: RelativePath("Library"), indexState: .notIndexed), depth: 0)]
        for year in 1...40 {
            let parent = Int64(year * 1_000)
            let name = "Library/\(1_000 + year)"
            rows.append(LibraryFolderRow(folder: try Folder(
                id: parent, volumeID: 1, parentID: 1, path: RelativePath(name), indexState: .notIndexed), depth: 1))
            for number in 1...500 {
                rows.append(LibraryFolderRow(folder: try Folder(
                    id: parent + Int64(number), volumeID: 1, parentID: parent, path: RelativePath("\(name)/\(1_000 + number)"),
                    indexState: .notIndexed), depth: 2))
            }
        }
        let window = FolderWindow(FolderList(rows: rows), chosen: 30_400)
        defer { window.close() }
        let tree = try await window.tree()
        #expect(tree.numberOfRows == 541, "only the folder around it is open")
        #expect(tree.selectedRow >= 0)
        let shown = tree.rows(in: tree.visibleRect)
        #expect(shown.contains(tree.selectedRow))
        #expect(shown.length < 30)
    }

    @Test func aKeywordIsFoundByTyping() async throws {
        let model = PreviewFixtures.makeModel()
        let rome = try model.keywordID("Italy > Rome")
        let keywords = try #require(model.environment).photoKeywords.all()
        var chosen: [Int64?] = []
        let window = PretendWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: KeywordFinder(
            keywords: keywords, fieldName: "Keyword for the rule", onChoose: { chosen.append($0) }, onClose: { chosen.append(nil) }))
        defer {
            window.contentView = nil
            window.close()
        }
        await waitUntil { window.firstResponder is NSText }
        let editor = try #require(window.firstResponder as? NSTextView)
        for letter in "rom" { editor.insertText(String(letter), replacementRange: NSRange(location: NSNotFound, length: 0)) }
        await waitUntilMainThreadIsIdle()
        window.layoutIfNeeded()
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(chosen == [rome])
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(chosen == [rome, nil])
    }
}
#endif
