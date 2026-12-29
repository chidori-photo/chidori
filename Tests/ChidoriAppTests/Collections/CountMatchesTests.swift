// Scenarios: features/collections/count-while-editing.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// The real catalog, but a test can hold up counting or make it fail, and see what was counted.
private final class CountedCatalog: SmartCollectionCatalog, @unchecked Sendable {
    let base: any SmartCollectionCatalog
    private let lock = NSLock()
    private var counted: [CollectionRule] = []
    private var canceled: [Bool] = []
    private var running = 0
    private var mostAtOnce = 0
    private var gate: AppTestGate?
    private var error: CatalogError?

    init(_ base: any SmartCollectionCatalog) { self.base = base }

    var rules: [CollectionRule] { lock.withLock { counted } }
    /// Whether each search that is over by now was canceled.
    var wereCanceled: [Bool] { lock.withLock { canceled } }
    var mostSearchesAtOnce: Int { lock.withLock { mostAtOnce } }
    func fail(_ error: CatalogError?) { lock.withLock { self.error = error } }

    /// The next searches end only once this is open.
    func hold() -> AppTestGate {
        let gate = AppTestGate()
        lock.withLock { self.gate = gate }
        return gate
    }

    func matchCount(of rules: RuleTree, editing id: Int64?) async throws -> RuleMatchCount {
        let (gate, error) = lock.withLock {
            counted.append(rules.root)
            running += 1
            mostAtOnce = max(mostAtOnce, running)
            return (self.gate, self.error)
        }
        defer {
            lock.withLock {
                canceled.append(Task.isCancelled)
                running -= 1
            }
        }
        await gate?.wait()
        try Task.checkCancellation()
        if let error { throw error }
        return try await base.matchCount(of: rules, editing: id)
    }

    func itemIDs(inSmartCollection id: Int64) async throws -> [Int64] { try await base.itemIDs(inSmartCollection: id) }
    func collectionTree() throws -> CollectionTree { try base.collectionTree() }
    func smartCollections() throws -> [CollectionReference] { try base.smartCollections() }
    func collectionUses() throws -> CollectionUses { try base.collectionUses() }
    func smartCollection(id: Int64) throws -> SmartCollection { try base.smartCollection(id: id) }
}

/// Collects how long the app wanted to wait before each search. The waits go on when the test says so.
private final class Pauses: @unchecked Sendable {
    private let lock = NSLock()
    private var pauses: [Duration] = []
    private var isOpen = false

    var all: [Duration] { lock.withLock { pauses } }
    func open() { lock.withLock { isOpen = true } }

    func wait(_ pause: Duration) async throws {
        lock.withLock { pauses.append(pause) }
        while !lock.withLock({ isOpen }) { try await Task.sleep(for: .milliseconds(1)) }
    }
}

/// The open sheet for "Italy", which has the only red photo. Its first number is there.
@MainActor
private struct Sheet {
    let model: AppModel
    let editor: CollectionEditor
    let catalog: CountedCatalog

    var matches: MatchCounter { editor.matches }
    /// What the sheet says below the rules.
    var text: String { model.matchText(for: editor, above: editor.whyNotSaved(in: model.collections.tree)) }
    var rule: Int { editor.lines[1].id }

    init(isPartlyIndexed: Bool = false) async throws {
        model = PreviewFixtures.makeModel(includePartialFolders: isPartlyIndexed)
        let writer = try model.collectionWriter
        catalog = CountedCatalog(writer)
        model.environment?.smartCollections = SmartCollections(catalog: catalog, writer: writer)
        let italy = try model.addCollection("Italy")
        await model.readCollections()
        await model.editRules(of: try #require(model.collections.collection(italy)))
        editor = try #require(model.collections.editor)
        try #require(editor.matches.isCounting, "nothing is counted")
        let editor = editor
        await waitUntil { !editor.matches.isCounting }
        editor.matches.wait = { _ in }
    }

    func set(_ value: DraftRule.Value, isNegated: Bool = false) {
        editor.setRule(DraftRule(value, isNegated: isNegated), of: rule)
    }

    /// Returns once there is a number for the newest rules, or none can be found.
    func finishCounting() async { await waitUntil { !matches.isCounting } }

    /// Lets the next searches wait until the test opens this.
    func holdBack() -> Pauses {
        let pauses = Pauses()
        matches.wait = { try await pauses.wait($0) }
        return pauses
    }
}

@MainActor
@Test func theSheetSaysHowManyPhotosFit() async throws {
    let sheet = try await Sheet()
    #expect(sheet.text == "1 photo or video fits")
    let family = try #require(sheet.editor.context.keywords.keywords.first { $0.name.text == "Family" }).id
    let cases: [(DraftRule, String)] = [
        // One of them is missing.
        (DraftRule(.kind(.photo)), "9 photos and videos fit"),
        // The missing one, and a file that is neither.
        (DraftRule(.label(nil)), "6 files fit"),
        (DraftRule(.kind(.unsupported)), "1 file fits"),
        (DraftRule(.rating(.atLeast(.five))), "No photos or videos fit"),
        (DraftRule(.keyword(family, includesNested: true)), "3 photos and videos fit"),
        (DraftRule(.keyword(family, includesNested: true), isNegated: true), "8 files fit"),
    ]
    for (rule, text) in cases {
        sheet.editor.setRule(rule, of: sheet.rule)
        await sheet.finishCounting()
        #expect(sheet.text == text)
        let window = OffscreenWindow(CollectionEditorView(model: sheet.model, editor: sheet.editor))
        #expect(window.spokenNames(.staticText).contains(text), "\(window.spokenNames(.staticText))")
        window.close()
        // As many as it has once it is saved.
        let id = try sheet.model.addCollection(text, try sheet.editor.draft.rules(in: sheet.editor.context).root)
        let count = try await sheet.catalog.itemIDs(inSmartCollection: id).count
        #expect(count == Int(text.prefix { $0.isNumber }) ?? 0)
    }
}

@MainActor
@Test func aNewSmartCollectionIsCountedToo() async throws {
    let model = PreviewFixtures.makeModel(includePartialFolders: false)
    await model.newSmartCollection()
    let editor = try #require(model.collections.editor)
    try #require(editor.matches.isCounting)
    #expect(model.matchText(for: editor, above: nil) == "Counting…")
    await waitUntil { !editor.matches.isCounting }
    #expect(model.matchText(for: editor, above: "Enter a name.") == "1 photo or video fits")
}

@MainActor
@Test func theSheetSaysThatNotEverythingIsIndexed() async throws {
    let sheet = try await Sheet(isPartlyIndexed: true)
    #expect(sheet.text == "1 photo or video fits · Not everything is indexed")
    let gate = sheet.catalog.hold()
    defer { gate.open() }
    sheet.set(.label(.blue))
    #expect(sheet.text == "1 photo or video fits · Not everything is indexed · Counting…")
}

// MARK: - When it is counted

@MainActor
@Test func onlyTheLastRulesAreCounted() async throws {
    let sheet = try await Sheet()
    let before = sheet.catalog.rules
    let pauses = sheet.holdBack()
    for text in ["b", "be", "bea"] { sheet.set(.path(text)) }
    await waitUntil { !pauses.all.isEmpty }
    #expect(sheet.text == "1 photo or video fits · Counting…")
    #expect(sheet.catalog.rules == before)
    pauses.open()
    await sheet.finishCounting()
    #expect(Set(pauses.all) == [.milliseconds(500)])
    let last = CollectionRule.all([.pathContains(try #require(PathText("bea")))])
    #expect(sheet.catalog.rules == before + [last])
    #expect(sheet.text == "1 photo or video fits")
}

@MainActor
@Test func theNameAndThePlaceCountNothing() async throws {
    let sheet = try await Sheet()
    let trips = try sheet.model.addCollectionFolder("Trips")
    await sheet.model.readCollections()
    let count = sheet.catalog.rules.count
    sheet.editor.name = "Rome"
    sheet.editor.folderID = trips
    #expect(!sheet.matches.isCounting)
    // The next search is the first one since.
    sheet.set(.label(.blue))
    await sheet.finishCounting()
    #expect(sheet.catalog.rules.dropFirst(count) == [.all([.label(.blue)])])
}

/// Never two at once: each takes one of the few connections to the catalog.
@MainActor
@Test func aChangeEndsTheSearchBefore() async throws {
    let sheet = try await Sheet()
    let count = sheet.catalog.rules.count
    let gate = sheet.catalog.hold()
    defer { gate.open() }
    sheet.set(.label(.green))
    await waitUntil { sheet.catalog.rules.count == count + 1 }
    let next = sheet.catalog.hold()
    defer { next.open() }
    for label in [ChidoriDomain.Label.blue, .yellow] { sheet.set(.label(label)) }
    sheet.set(.kind(.photo))
    await sheet.model.leaveTurns()
    #expect(sheet.catalog.rules.count == count + 1, "the first one is still ending")
    gate.open()
    await waitUntil { sheet.catalog.rules.count == count + 2 }
    #expect(sheet.catalog.wereCanceled.last == true)
    #expect(sheet.text == "1 photo or video fits · Counting…", "not the number of the green ones")
    next.open()
    await sheet.finishCounting()
    #expect(sheet.catalog.rules.last == .all([.kind(.photo)]) && sheet.catalog.rules.count == count + 2)
    #expect(sheet.catalog.mostSearchesAtOnce == 1)
    #expect(sheet.text == "9 photos and videos fit")
}

@MainActor
@Test(arguments: ["cancel", "save", "discard"], ["while it waits", "while it searches"])
func nothingIsCountedOnceTheSheetIsClosed(how: String, when: String) async throws {
    let sheet = try await Sheet()
    let count = sheet.catalog.rules.count
    let gate = sheet.catalog.hold()
    defer { gate.open() }
    let isSearching = when == "while it searches"
    let pauses = isSearching ? nil : sheet.holdBack()
    sheet.set(.label(.green))
    if how == "cancel" { sheet.set(.label(.red)) }
    let expected = count + (isSearching ? 1 : 0)
    await waitUntil { isSearching ? sheet.catalog.rules.count == expected : pauses?.all.isEmpty == false }
    switch how {
    case "save":
        sheet.model.saveEditedCollection()
        await sheet.model.newestChange?.value
    case "discard": sheet.model.closeEditor(sheet.editor)
    default: sheet.model.cancelEditing(sheet.editor)
    }
    try #require(sheet.model.collections.editor == nil)
    #expect(!sheet.matches.isCounting && sheet.matches.answer == nil)
    pauses?.open()
    gate.open()
    if isSearching {
        await waitUntil { sheet.catalog.wereCanceled.count == expected }
        #expect(sheet.catalog.wereCanceled.last == true)
    }
    // Neither the rules nor the catalog matter any more.
    sheet.set(.kind(.photo))
    sheet.matches.catalogChanged()
    await sheet.model.leaveTurns()
    #expect(!sheet.matches.isCounting && sheet.matches.answer == nil && sheet.catalog.rules.count == expected)
}

// MARK: - What isn't known

@MainActor
@Test func withoutAValueThereIsNoNumber() async throws {
    let sheet = try await Sheet()
    let count = sheet.catalog.rules.count
    sheet.set(.keyword(nil, includesNested: true))
    #expect(sheet.editor.whyNotSaved(in: sheet.model.collections.tree) == "Choose a keyword.")
    #expect(sheet.text == "Not counted yet.", "what is missing stands beside Save")
    sheet.editor.name = ""
    #expect(sheet.text == "Not counted yet. Choose a keyword.")
    #expect(!sheet.matches.isCounting)
    // The number from before isn't back either.
    let gate = sheet.catalog.hold()
    defer { gate.open() }
    sheet.set(.kind(.photo))
    #expect(sheet.text == "Counting…")
    gate.open()
    await sheet.finishCounting()
    #expect(sheet.text == "9 photos and videos fit" && sheet.catalog.rules.count == count + 1)
}

@MainActor
@Test func aCatalogThatCantBeReadHasNoNumber() async throws {
    let sheet = try await Sheet()
    let printed = CollectionReference(id: 7, name: try CollectionName("Printed"))
    let cases: [(CatalogError, String)] = [
        (.storageFailure, "Couldn't count the photos."),
        (.deletedTargets([.keyword(1)], of: printed),
         "Couldn't count the photos, because the rules of “Printed”, which it uses, name a deleted keyword."),
        (.smartCollectionTooLarge(nil), "Couldn't count the photos, because it uses too many other smart collections."),
        (.smartCollectionLoop([printed]), "“Printed” would use itself."),
    ]
    for (number, (error, text)) in cases.enumerated() {
        sheet.catalog.fail(error)
        sheet.set(.path("some \(number)"))
        await sheet.finishCounting()
        #expect(sheet.text == text)
        sheet.catalog.fail(nil)
        let gate = sheet.catalog.hold()
        sheet.set(.kind(.photo))
        #expect(sheet.text == "Counting…")
        gate.open()
        await sheet.finishCounting()
        #expect(sheet.text == "9 photos and videos fit")
    }
}

// MARK: - Changes behind the sheet

@MainActor
@Test func labelsThatAreSavedBehindTheSheetCount() async throws {
    let sheet = try await Sheet()
    let writer = try sheet.model.collectionWriter
    let italy = try #require(sheet.editor.collection).id
    let store = try #require(sheet.model.environment).catalogStore
    let photos = try store.mediaItems(ids: try await sheet.catalog.itemIDs(inSmartCollection: italy))
    let pauses = sheet.holdBack()
    let count = sheet.catalog.rules.count
    sheet.model.afterEarlierChanges { _ in
        _ = try? writer.setMediaItemColorLabels(photos, label: .blue)
    }
    await sheet.model.newestChange?.value
    #expect(sheet.text == "1 photo or video fits · Counting…")
    await waitUntil { !pauses.all.isEmpty }
    #expect(pauses.all.allSatisfy { $0 >= .seconds(1) && $0 != .milliseconds(500) }, "\(pauses.all)")
    #expect(sheet.catalog.rules.count == count)
    pauses.open()
    await sheet.finishCounting()
    #expect(sheet.text == "No photos or videos fit")
}

@MainActor
@Test func keywordsThatAreSavedBehindTheSheetCount() async throws {
    let sheet = try await Sheet()
    let italy = try #require(sheet.editor.collection).id
    let store = try #require(sheet.model.environment).catalogStore
    let photo = try #require(try store.mediaItems(ids: try await sheet.catalog.itemIDs(inSmartCollection: italy)).first)
    let rules = try RuleTree(.numberOfKeywords(.atLeast(#require(NumberOfKeywords(4)))))
    try #require(try await sheet.catalog.matchCount(of: rules, editing: nil).total == 0)
    sheet.set(.numberOfKeywords(DraftNumbers(form: .atLeast, first: "4", last: "4")))
    await sheet.finishCounting()
    #expect(sheet.text == "No photos or videos fit")
    let keywords = try #require(sheet.model.environment).photoKeywords
    let four = try ["One", "Two", "Three", "Four"].map { KeywordChoice.new(KeywordPath(try KeywordName($0)), inside: nil) }
    sheet.model.afterEarlierChanges { _ in _ = try? keywords.add(four, to: [photo]) }
    await sheet.model.newestChange?.value
    await waitUntil { sheet.text == "1 photo or video fits" }
}

/// Indexing changes the catalog all the time. If that began a search anew, none would ever end.
@MainActor
@Test func indexingNeitherEndsASearchNorHoldsItBack() async throws {
    let sheet = try await Sheet()
    let count = sheet.catalog.rules.count
    let pauses = sheet.holdBack()
    sheet.set(.label(.blue))
    for _ in 1...3 { sheet.model.collectionMayHaveChanged(byUser: false) }
    await waitUntil { !pauses.all.isEmpty }
    let gate = sheet.catalog.hold()
    defer { gate.open() }
    pauses.open()
    await waitUntil { sheet.catalog.rules.count == count + 1 }
    #expect(pauses.all == [.milliseconds(500)])
    for _ in 1...3 { sheet.model.collectionMayHaveChanged(byUser: false) }
    let last = sheet.holdBack()
    gate.open()
    // Its number is there, and one more search follows, for all three together.
    await waitUntil { !last.all.isEmpty }
    #expect(sheet.catalog.wereCanceled.last == false)
    #expect(sheet.text == "1 photo or video fits · Counting…" && sheet.catalog.rules.count == count + 1)
    #expect(last.all.allSatisfy { $0 >= .seconds(1) - .milliseconds(1) })
    last.open()
    await sheet.finishCounting()
    #expect(last.all.count == 1 && sheet.catalog.rules.count == count + 2)
}

// MARK: - VoiceOver

/// What was said about the number. The announcements are those of the whole process, so another
/// test's sheet, which is still closing, can say something of its own meanwhile.
@MainActor
private func saidOfTheNumber(_ announcements: RecordedAnnouncements) -> [String] {
    announcements.said().filter { $0.contains(" fit") || $0.contains("ount the photos") || $0.contains("ounting") }
}

extension WindowTests {
    @Test func openingTheSheetSaysNoNumber() async throws {
        let model = PreviewFixtures.makeCollectionsModel()
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        await model.editRules(of: try #require(model.collections.tree?.collections.first))
        let editor = try #require(model.collections.editor)
        try #require(editor.matches.isCounting)
        let window = OffscreenWindow(CollectionEditorView(model: model, editor: editor))
        defer { window.close() }
        await waitUntil { !editor.matches.isCounting }
        await waitUntilMainThreadIsIdle()
        #expect(saidOfTheNumber(announcements) == [])
    }

    @Test func voiceOverSaysTheNumberAfterAChange() async throws {
        let sheet = try await Sheet(isPartlyIndexed: true)
        let window = OffscreenWindow(CollectionEditorView(model: sheet.model, editor: sheet.editor))
        defer { window.close() }
        await waitUntilMainThreadIsIdle()
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        sheet.matches.catalogChanged()
        await sheet.finishCounting()
        await waitUntilMainThreadIsIdle()
        #expect(saidOfTheNumber(announcements) == [])
        sheet.set(.kind(.photo))
        await sheet.finishCounting()
        await waitUntilMainThreadIsIdle()
        #expect(saidOfTheNumber(announcements) == ["9 photos and videos fit · Not everything is indexed"])
        // The same number is an answer too.
        sheet.catalog.fail(.storageFailure)
        sheet.set(.label(.green))
        await sheet.finishCounting()
        await waitUntilMainThreadIsIdle()
        #expect(saidOfTheNumber(announcements) == ["Couldn't count the photos."])
    }
}
#endif
