// "A message offers what I can do about it" and the scenarios after it in features/browsing/library-window.feature.
#if DEBUG
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
private func buttons(_ model: AppModel) throws -> [String] {
    let window = OffscreenWindow(LibraryMessages(model: model, snapshot: try #require(model.currentSnapshot)))
    defer { window.close() }
    return window.spokenNames(.button)
}

private let sortAgain = "Try Again to Sort the Photos"

@MainActor
@Test func anOrderThatFailedIsTriedAgainAsIChoseIt() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let model = browser.model
    let before = browser.shown
    let seed = ShuffleSeed(rawValue: 77)
    browser.catalog.setOrderFailure(CatalogError.storageFailure)
    await model.applyShuffleSettings(ShuffleSettingsChange(settings: ShuffledBrowser.balanced, seed: .given(seed)))
    #expect(try buttons(model).contains(sortAgain))

    // A second failure is a new message, and it can be tried again too.
    let errors = model.sortErrorSequence
    await model.tryOrderAgain()
    #expect(model.sortError == .notChanged(.shuffling) && model.sortErrorSequence == errors + 1)
    #expect(browser.shown == before)

    browser.catalog.setOrderFailure(nil)
    await model.tryOrderAgain()
    #expect(model.sortError == nil && model.orderToTryAgain == nil)
    #expect(model.shuffleSettings == ShuffledBrowser.balanced && model.showsSubfolders)
    #expect(await browser.seedInUse == seed)
}

@MainActor
@Test func aFolderThatWasNotOpenedOpensWithTryAgain() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let model = browser.model
    browser.catalog.setOrderFailure(CatalogError.storageFailure)
    await model.selectFolder(browser.other.id)
    #expect(model.sortError == .notOpened(.shuffling) && model.selectedFolderID == browser.trip.id)
    await model.tryOrderAgain()
    #expect(model.sortError == .notOpened(.shuffling) && model.selectedFolderID == browser.trip.id)
    browser.catalog.setOrderFailure(nil)
    await model.tryOrderAgain()
    #expect(model.sortError == nil && model.folderContents?.folder?.id == browser.other.id)
    #expect(model.selectedFolderIDs == [browser.other.id])
}

@MainActor
@Test func nothingIsSortedAgainInAFolderThatILeft() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    browser.catalog.setOrderFailure(CatalogError.storageFailure)
    await model.setFolderSortOrder(.random)
    try #require(model.orderToTryAgain != nil)
    await model.selectFolder(browser.other.id)
    let requests = model.lastOrderRequest
    #expect(model.orderToTryAgain == nil)
    await model.tryOrderAgain()
    #expect(model.lastOrderRequest == requests && model.folderContents?.folder?.id == browser.other.id)
}

/// Its photos are gone with it, so the same would only fail again.
@MainActor
@Test func aFolderThatIsGoneIsNotTriedAgain() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let model = browser.model
    browser.catalog.setOrderFailure(CatalogError.folderNotFound(browser.trip.id))
    await model.applyShuffleSettings(ShuffleSettingsChange(settings: ShuffledBrowser.balanced, seed: .kept))
    #expect(model.sortError == .folderNotFound)
    #expect(try !buttons(model).contains(sortAgain))
}

private let openAgain = "Try Again to Open the Item"

@MainActor
@Test func aPhotoIsShownInFinderWithTryAgainUntilIGoOnToAnother() async throws {
    let performer = FakeMediaItemActionPerformer()
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    model.environment?.mediaItemActionPerformer = performer
    let (first, second) = (browser.shown[0], browser.shown[1])
    model.selectItem(first)
    performer.error = .actionFailed
    await model.performMediaItemAction(.revealInFinder)
    #expect(try buttons(model).contains(openAgain))
    let errors = model.mediaActionErrorSequence
    await model.tryMediaActionAgain()
    #expect(model.mediaActionError == .actionFailed && model.mediaActionErrorSequence == errors + 1)
    #expect(performer.performed.map(\.item.id) == [first, first])

    // The message stays, but nothing is repeated for a photo that I left.
    model.selectItem(second)
    #expect(model.mediaActionError == .actionFailed)
    #expect(try !buttons(model).contains(openAgain))
    performer.error = nil
    await model.tryMediaActionAgain()
    #expect(performer.performed.count == 2)

    performer.error = .actionFailed
    await model.performMediaItemAction(.revealInFinder)
    performer.error = nil
    await model.tryMediaActionAgain()
    #expect(model.mediaActionError == nil && performer.performed.last?.item.id == second)

    // Trying again doesn't help if the file is gone.
    performer.error = .fileNotFound
    await model.performMediaItemAction(.revealInFinder)
    #expect(try !buttons(model).contains(openAgain))
}

@MainActor
@Test func theRulesAreReadAgain() async throws {
    let model = PreviewFixtures.makeModel()
    let italy = try model.addCollection("Italy")
    await model.readCollections()
    let good = model.environment?.smartCollections
    let collection = try #require(model.collections.collection(italy))
    model.environment?.smartCollections = SmartCollections(
        catalog: BusyRules(base: try model.collectionWriter), writer: try model.collectionWriter)
    await model.editRules(of: collection)
    for _ in 1...2 {
        #expect(model.collections.error == .notEditable(name: "Italy", nil))
        #expect(try buttons(model).contains("Try Again to Read the Rules"))
        let said = try #require(model.spokenText?.number)
        await model.collections.openEditorAgain?()
        #expect(model.spokenText?.number == said + 1)
    }
    model.environment?.smartCollections = good
    await model.collections.openEditorAgain?()
    #expect(model.collections.error == nil && model.collections.openEditorAgain == nil)
    #expect(model.collections.editor?.name == "Italy")
}

/// A catalog whose rules can't be read for a moment.
private struct BusyRules: SmartCollectionCatalog {
    let base: any SmartCollectionCatalog

    func smartCollection(id: Int64) throws -> SmartCollection { throw CatalogError.storageFailure }
    func collectionTree() throws -> CollectionTree { try base.collectionTree() }
    func smartCollections() throws -> [CollectionReference] { try base.smartCollections() }
    func collectionUses() throws -> CollectionUses { try base.collectionUses() }
    func itemIDs(inSmartCollection id: Int64) async throws -> [Int64] { try await base.itemIDs(inSmartCollection: id) }
    func matchCount(of rules: RuleTree, editing id: Int64?) async throws -> RuleMatchCount {
        try await base.matchCount(of: rules, editing: id)
    }
}
#endif
