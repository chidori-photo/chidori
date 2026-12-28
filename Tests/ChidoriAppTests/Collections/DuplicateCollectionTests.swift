// Scenarios: features/collections/duplicate-smart-collections.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
@Test(arguments: [false, true])
func aCopyIsBesideTheOldOne(fromMenuBar: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .random)
    defer { browser.remove() }
    let model = browser.model
    let trips = try browser.writer.createCollectionFolder(named: CollectionName("Trips"), inFolder: nil).id
    let rule = CollectionRule.all([.kind(.photo), .not(.label(.red))])
    let id = try await browser.create("Italy", rule, in: trips)
    await model.openCollection(id)
    try browser.requireOpen("Italy")
    let shown = browser.shown
    model.selectItem(shown[3])
    model.sidebar.showsCollections = false
    let changes = browser.comparison.changeCount
    if fromMenuBar {
        chooseItem("Duplicate Smart Collection", in: LibraryMenuItems(model: model))
    } else {
        try model.collectionMenu(for: [.collection(id)]).choose("Duplicate")
    }
    await model.newestChange?.value
    #expect(model.collectionRows == ["Trips(Italy, Italy copy)"])
    let copy = try #require(model.collections.tree?.collections.first { $0.name?.text == "Italy copy" })
    #expect(model.collections.revealed?.id == .collection(copy.id))
    #expect(model.collections.highlighted == .collection(id), "the open one")
    #expect(model.sidebar.showsCollections)
    let service = try #require(model.environment?.smartCollections)
    #expect(try service.collection(copy.id).rules.root == rule)
    #expect(model.spokenText?.text == "Duplicated “Italy” as “Italy copy” in “Trips”")
    #expect(model.openName == "Italy" && browser.shown == shown && model.selectedItemID == shown[3])
    #expect(browser.comparison.changeCount == changes, "its photos aren't compared again")
}

@MainActor
@Test func aCollectionFolderCannotBeDuplicated() async throws {
    let model = PreviewFixtures.makeModel()
    let trips = try model.addCollectionFolder("Trips")
    let italy = try model.addCollection("Italy")
    await model.readCollections()
    func library() -> NSMenu { NSHostingMenu(rootView: LibraryMenuItems(model: model)) }
    let title = "Duplicate Smart Collection"
    model.collections.highlighted = .folder(trips)
    #expect(grayItems(library())[title] != nil)
    #expect(!model.collectionMenu(for: [.folder(trips)]).map(\.title).contains("Duplicate"))
    model.collections.highlighted = .collection(italy)
    #expect(menuTitles(library()).contains(title) && grayItems(library())[title] == nil)
}

@MainActor
@Test(arguments: ["keyword", "gone", "unreadable"])
func oneThatCannotBeDuplicatedSaysWhy(reason: String) async throws {
    let model = PreviewFixtures.makeModel()
    let rome = try model.keywordID("Italy > Rome")
    let italy = try model.addCollection("Italy", .keyword(rome, includesNested: true))
    await model.readCollections()
    let collection = try #require(model.collections.collection(italy))
    let why: String
    switch reason {
    case "keyword":
        _ = try #require(model.environment).photoKeywords.delete(rome)
        why = "its rules name a deleted keyword"
    case "gone":
        try model.collectionWriter.deleteSmartCollection(italy)
        why = "it is no longer in the catalog"
    default:
        model.environment?.smartCollections = SmartCollections(
            catalog: UnreadableRules(base: try model.collectionWriter), writer: try model.collectionWriter)
        why = "this version of chidori can't read its name or rules"
    }
    model.duplicate(collection)
    await model.newestChange?.value
    let message = "The smart collection “Italy” wasn't duplicated, because \(why)."
    #expect(model.collections.error?.userMessage == message)
    #expect(model.spokenText?.text == "Problem: \(message)")
    #expect(model.collectionRows == (reason == "gone" ? [] : ["Italy"]))
    #expect(model.collections.highlighted == nil)
}

/// As if a newer version of chidori had written the rules.
private struct UnreadableRules: SmartCollectionCatalog {
    let base: any SmartCollectionCatalog

    func collectionTree() throws -> CollectionTree { try base.collectionTree() }
    func smartCollections() throws -> [CollectionReference] { try base.smartCollections() }
    func collectionUses() throws -> CollectionUses { try base.collectionUses() }
    func smartCollection(id: Int64) throws -> SmartCollection {
        throw CatalogError.unreadableSmartCollection(try base.collectionTree().collection(id: id))
    }
    func itemIDs(inSmartCollection id: Int64) async throws -> [Int64] { try await base.itemIDs(inSmartCollection: id) }
    func matchCount(of rules: RuleTree, editing id: Int64?) async throws -> RuleMatchCount {
        try await base.matchCount(of: rules, editing: id)
    }
}
#endif
