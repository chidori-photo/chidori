// Scenarios: features/collections/open-a-smart-collection.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Smart collections of the made-up library, whose folders have the IDs 1 to 4.
@MainActor
private extension ShuffledBrowser {
    var writer: any CatalogWriter {
        get throws { try #require(store.base as? any CatalogWriter) }
    }

    @discardableResult
    func create(_ name: String, _ rule: CollectionRule, in folderID: Int64? = nil) async throws -> Int64 {
        let id = try writer.createSmartCollection(
            named: CollectionName(name), rules: RuleTree(rule), inFolder: folderID).id
        await model.readCollections()
        return id
    }

    func label(_ label: ChidoriDomain.Label?, _ ids: [Int64]) throws {
        _ = try writer.setMediaItemColorLabels(ids.map { try item($0) }, label: label)
    }

    /// "Italy" has these photos of all three folders, which have a red label.
    @discardableResult
    func createItaly() async throws -> (id: Int64, photos: [Int64]) {
        let photos = try [ids(in: trip)[3], ids(in: trip)[7], ids(in: day)[1], ids(in: other)[2]]
        try label(.red, photos)
        return (try await create("Italy", .label(.red)), photos)
    }

    func deleteKeyword(_ typed: String, using action: (Int64) async throws -> Void) async throws {
        let choices = try KeywordPath.list(in: typed).map { KeywordChoice.new($0, inside: nil) }
        _ = try environment.photoKeywords.add(choices, to: [try item(ids(in: trip)[0])])
        let id = try #require(try environment.photoKeywords.all().keywords.first).id
        try await action(id)
        _ = try environment.photoKeywords.delete(id)
    }

    /// What VoiceOver reads for each row of the list.
    var rows: [String] { model.collections.nodes.map(\.accessibilityLabel) }

    func requireOpen(_ name: String) throws {
        try #require(model.openContents != nil && model.openName == name)
    }

    func expectTrip(selecting photo: Int64, sourceLocation: SourceLocation = #_sourceLocation) throws {
        #expect(model.selectedFolderIDs == [trip.id], sourceLocation: sourceLocation)
        #expect(model.openContents != nil, sourceLocation: sourceLocation)
        #expect(model.openName == "Trip", sourceLocation: sourceLocation)
        #expect(try shown == ids(in: trip), sourceLocation: sourceLocation)
        #expect(model.selectedItemID == photo, sourceLocation: sourceLocation)
        #expect(model.collections.highlighted == nil, sourceLocation: sourceLocation)
    }
}

private extension Set {
    /// These elements in the order of an array.
    func inOrder(of all: [Element]) -> [Element] { all.filter(contains) }
}

extension WindowTests {
    // MARK: - It opens like a folder

    @Test(arguments: FolderSortOrder.allCases, [false, true])
    func aSmartCollectionShowsItsPhotosInTheChosenOrder(order: FolderSortOrder, showsSubfolders: Bool) async throws {
        let browser = try await ShuffledBrowser(order: order, showsSubfolders: showsSubfolders)
        defer { browser.remove() }
        let model = browser.model
        // Photos of Day whose names and dates belong between those of Trip.
        try browser.save(50, as: "t03 b.jpg", in: browser.day)
        try browser.save(200, as: "t07 b.jpg", in: browser.day)
        let (id, photos) = try await browser.createItaly()
        let more = try browser.ids(in: browser.day).suffix(2)
        try browser.label(.red, Array(more))
        let all = Set(photos + more)

        await model.openCollection(id)
        try browser.requireOpen("Italy")
        #expect(Set(browser.shown) == all && browser.shown.count == all.count)
        if let stored = order.stored {
            let library = try #require(model.currentSnapshot?.rootFolder).id
            let expected = try await browser.catalog.base.sortedItemIDs(
                of: Population(folderID: library, includesSubfolders: true), by: stored).itemIDs
            #expect(browser.shown == all.inOrder(of: expected))
        }
        let shown = browser.shown
        await model.selectFolder(browser.trip.id)
        await model.openCollection(id)
        #expect(browser.shown == shown)
        // The choice for folders stays.
        #expect((model.showsSubfolders, model.folderSortOrder) == (showsSubfolders, order))
        try await browser.relaunch()
        await browser.model.readCollections()
        await browser.model.openCollection(id)
        #expect(browser.shown == shown)
    }

    @Test func theWindowSaysWhichSmartCollectionIsOpen() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let trips = try browser.writer.createCollectionFolder(named: CollectionName("Trips"), inFolder: nil)
        let europe = try browser.writer.createCollectionFolder(named: CollectionName("Europe"), inFolder: trips.id)
        try browser.label(.red, Array(browser.ids(in: browser.other).prefix(3)))
        let id = try await browser.create("Italy", .label(.red), in: europe.id)
        try await browser.create("Best", .label(.blue))
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        let tree = try app.folderTree()
        let rows = tree.numberOfRows
        let voiceOver = RecordedAnnouncements()
        defer { voiceOver.stop() }

        await model.openCollection(id)
        await app.settle()
        #expect(app.window.title == "Italy – Development build")
        #expect(app.window.subtitle == "3 items")
        #expect(tree.selectedRowIndexes.isEmpty && tree.numberOfRows == rows)
        let list = try #require(app.views(NSOutlineView.self).first { $0.accessibilityLabel() == "Collections" })
        let names = (0..<list.numberOfRows).compactMap {
            list.view(atColumn: 0, row: $0, makeIfNecessary: true)?.accessibilityLabel()
        }
        #expect(names == [
            "Trips, Collection folder", "Europe, Collection folder", "Italy, Smart collection, open",
            "Best, Smart collection",
        ])
        #expect(list.selectedRowIndexes == [2])
        #expect(app.photosInGrid == 3)
        let details = OffscreenWindow(
            LibraryDetails(model: model, snapshot: try #require(model.currentSnapshot)) { _ in }, width: 560, height: 500)
        defer { details.close() }
        #expect(details.spokenNames(.staticText).contains("Trips / Europe / Italy"))
        #expect(details.spokenNames(.staticText).contains("3 items"))
        #expect(await voiceOver.said(in: app).allSatisfy { !$0.contains("Trip") })

        await model.selectFolder(browser.other.id)
        await app.settle()
        #expect(app.window.title == "Other – Development build")
        #expect(tree.selectedRowIndexes.count == 1)
        #expect(list.selectedRowIndexes.isEmpty)
        #expect(browser.rows == ["Trips, Collection folder", "Best, Smart collection"])
        #expect(model.collections.highlighted == nil)
    }

    @Test func theSubtitleSaysThatNotEverythingIsIndexed() async throws {
        let model = PreviewFixtures.makeCollectionsModel()
        let id = try #require(model.collections.tree?.collections.first).id
        await model.openCollection(id)
        try #require(model.openName == "Italy")
        let count = try #require(model.openContents).snapshot.count
        #expect(model.librarySubtitle == "Not everything is indexed · \(count == 1 ? "1 item" : "\(count) items")")
    }

    /// Folder 2 and smart collection 2 are the same number for whoever doesn't look closely.
    @Test(arguments: [FolderSortOrder.filename, .random])
    func aFolderAndASmartCollectionWithTheSameIDAreTwoViews(order: FolderSortOrder) async throws {
        let browser = try await ShuffledBrowser(order: order)
        defer { browser.remove() }
        let model = browser.model
        for number in 1..<browser.trip.id { try await browser.create("Number \(number)", .kind(.photo)) }
        let id = try await browser.create("Same", .folder(browser.trip.id, includesSubfolders: false))
        try #require(id == browser.trip.id)
        let app = await HostedApp(model, size: NSSize(width: 900, height: 600))
        defer { app.close() }
        let (grid, trip) = (try app.grid(), browser.shown)
        model.selectItem(trip.last)
        await app.settle()

        let opening = try await browser.startHeld { await $0.openCollection(id) }
        #expect(model.openContents == nil && model.isLeavingFolder, "the photos of the folder are about to go")
        browser.catalog.release()
        await opening.value
        await app.settle()
        #expect(model.openName == "Same")
        #expect(Set(browser.shown) == Set(trip))
        #expect(model.selection.isEmpty)
        #expect(try app.grid() !== grid)
        if order == .random { #expect(browser.shown != trip) }
        model.selectItem(browser.shown.last)
        await model.selectFolder(browser.trip.id)
        #expect(browser.shown == trip)
        #expect(model.selection.isEmpty)
        #expect(model.openName == "Trip")
    }

    @Test func aCollectionFolderIsHighlightedAndOpensNothing() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        _ = try browser.writer.createCollectionFolder(named: CollectionName("Trips"), inFolder: nil)
        let italy = try await browser.createItaly()
        try await browser.create("Best", .label(.blue))
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        let list = try #require(app.views(NSOutlineView.self).first { $0.accessibilityLabel() == "Collections" })
        app.window.makeFirstResponder(list)
        list.selectRowIndexes([2], byExtendingSelection: false)
        await waitUntil { model.openName == "Italy" && model.openContents != nil }
        try #require(browser.shown.count == 4)
        list.selectRowIndexes([0], byExtendingSelection: false)
        await app.settle()
        #expect(list.selectedRowIndexes == [0])
        #expect(Set(browser.shown) == Set(italy.photos))
        #expect(model.openName == "Italy")
        // The arrow keys open what they reach.
        try await app.press(.down)
        await waitUntil { model.openName == "Best" }
        #expect(browser.shown.isEmpty)
    }

    @Test func aSmartCollectionWithoutPhotosSaysSo() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let id = try await browser.create("Best", .label(.purple))
        let app = await HostedApp(browser.model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        await browser.model.openCollection(id)
        await app.settle()
        #expect(app.window.subtitle == "0 items")
        #expect(app.readTexts.contains("No photo fits the rules of this collection."))
    }

    /// A click on a highlighted row changes no selection, so AppKit doesn't say anything.
    @Test(arguments: [false, true])
    func theSmartCollectionThatIJustSavedOpens(withReturn: Bool) async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        await model.readCollections()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        let photo = browser.shown[4]
        try browser.label(.red, [photo])
        await model.filter(labels: [.red])
        model.askToSaveFilter()
        model.saveFilter(try #require(model.collections.filterToSave), as: "Red")
        await model.newestChange?.value
        await app.settle()
        #expect(model.openName == "Trip")
        let list = try #require(app.views(NSOutlineView.self).first { $0.accessibilityLabel() == "Collections" })
        try #require(list.selectedRowIndexes == [0])
        if withReturn {
            app.window.makeFirstResponder(list)
            try app.pressAnywhere("\r")
        } else {
            _ = list.sendAction(list.action, to: list.target)
        }
        await waitUntil { model.openName == "Red" && model.openContents != nil }
        #expect(browser.shown == [photo])
    }

    /// AppKit says that the row is selected, and right after that that it was clicked. A test can't
    /// click for real, because AppKit then follows the mouse until the button is up.
    @Test func oneClickOpensItOnce() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        try await browser.createItaly()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        let list = try #require(app.views(NSOutlineView.self).first { $0.accessibilityLabel() == "Collections" })
        let (requests, reads) = (model.lastOrderRequest, browser.catalog.orderReads)
        list.selectRowIndexes([0], byExtendingSelection: false)
        _ = list.sendAction(list.action, to: list.target)
        await waitUntil { model.openName == "Italy" && model.openContents != nil }
        await model.leaveTurns()
        #expect(model.lastOrderRequest == requests + 1)
        #expect(browser.catalog.orderReads == reads + 1)
    }

    // MARK: - A slow one

    @Test(arguments: [FolderSortOrder.filename, .random])
    func aSlowSmartCollectionLeavesThePhotosAndCanBeCanceled(order: FolderSortOrder) async throws {
        let browser = try await ShuffledBrowser(order: order, progressDelay: .milliseconds(1))
        defer { browser.remove() }
        let model = browser.model
        let id = try await browser.createItaly().id
        let (trip, photo) = (browser.shown, browser.shown[2])
        model.selectItem(photo)
        // Not before the test says so.
        model.orderProgressDelay = .seconds(3_600)
        let opening = try await browser.startHeld { await $0.openCollection(id) }
        #expect(browser.shown == trip)
        #expect(model.collections.highlighted == .collection(id))
        #expect(model.selectedFolderIDs.isEmpty)
        #expect(model.openContents == nil && model.shownContents != nil)
        await model.setSelectedItemLabel(.blue)
        #expect(try browser.item(photo).colorLabel != .blue, "nothing changes while it opens")
        await model.cancelOrder()
        await opening.value
        #expect(browser.shown == trip)
        #expect(model.selectedItemID == photo)
        #expect(model.selectedFolderIDs == [browser.trip.id])
        #expect(model.collections.highlighted == nil)
        #expect(model.sortError == nil && model.collections.error == nil && model.browserError == nil)

        model.orderProgressDelay = .milliseconds(1)
        let again = try await browser.startHeld { await $0.openCollection(id) }
        await waitUntil { model.orderProgress != nil }
        #expect(model.orderProgress?.text == "Opening smart collection…")
        #expect(model.shownContents == nil && model.openName == "Italy")
        browser.catalog.release()
        await again.value
        #expect(browser.shown.count == 4 && model.orderProgress == nil)
    }

    @Test(arguments: [FolderSortOrder.filename, .random], [false, true])
    func theNewestClickCounts(order: FolderSortOrder, isFolder: Bool) async throws {
        let browser = try await ShuffledBrowser(order: order)
        defer { browser.remove() }
        let model = browser.model
        let id = try await browser.createItaly().id
        let best = try await browser.create("Best", .folder(browser.day.id, includesSubfolders: false))
        let opening = try await browser.startHeld { await $0.openCollection(id) }
        let next = Task {
            if isFolder { await model.selectFolder(browser.day.id) } else { await model.openCollection(best) }
        }
        await opening.value
        browser.catalog.release()
        await next.value
        #expect(try Set(browser.shown) == Set(browser.ids(in: browser.day)))
        #expect(model.openName == (isFolder ? "Day" : "Best"))
        #expect(model.collections.highlighted == (isFolder ? nil : .collection(best)))
        #expect(model.selectedFolderIDs == (isFolder ? [browser.day.id] : []))
        #expect(model.collections.error == nil && model.sortError == nil)
    }

    // MARK: - What is wrong with it

    @Test(arguments: [FolderSortOrder.filename, .random])
    func aDeletedKeywordIsNamedAndEverythingStays(order: FolderSortOrder) async throws {
        let browser = try await ShuffledBrowser(order: order)
        defer { browser.remove() }
        let model = browser.model
        var id: Int64 = 0
        var user: Int64 = 0
        try await browser.deleteKeyword("Rome") { rome in
            id = try await browser.create("Not Rome", .not(.keyword(rome, includesNested: true)))
            user = try await browser.create("Videos", .collection(id))
        }
        let best = try await browser.create("Best", .kind(.photo))
        let (trip, photo) = (browser.shown, browser.shown[2])
        model.selectItem(photo)
        for (id, message) in [
            (id, "The smart collection “Not Rome” wasn't opened, because its rules name a deleted keyword."),
            (user, "The smart collection “Videos” wasn't opened, because the rules of “Not Rome”, which it uses, name a deleted keyword."),
        ] {
            await model.openCollection(id)
            #expect(model.collections.error?.userMessage == message)
            #expect(model.spokenText?.text == "Problem: \(message)")
            #expect(browser.shown == trip && model.selectedItemID == photo)
            #expect(model.openName == "Trip" && model.openContents != nil)
            #expect(model.collections.highlighted == nil)
            #expect(model.sortError == nil && model.browserError == nil)
        }
        let problem = "Smart collection, couldn't be opened"
        #expect(browser.rows == ["Best, Smart collection", "Not Rome, \(problem)", "Videos, \(problem)"])
        #expect(model.collections.nodes.map(\.mark?.symbolName)
            == [nil, "exclamationmark.triangle", "exclamationmark.triangle"])

        await model.openCollection(best)
        #expect(browser.shown.count == 23 && model.collections.error == nil)
        // The rules can be opened again.
        try browser.writer.setRules(RuleTree(.kind(.video)), ofSmartCollection: id)
        await model.openCollection(user)
        #expect(browser.rows[2] == "Videos, Smart collection, open")
        #expect(browser.shown.isEmpty)
        // So the triangle is gone, but the other one hasn't been opened again.
        await model.selectFolder(browser.trip.id)
        #expect(browser.rows == ["Best, Smart collection", "Not Rome, \(problem)", "Videos, Smart collection"])
    }

    /// There are no photos from before, only the folder that I had asked for.
    @Test(arguments: ["can be read by now", "still can't be read"], [false, true])
    func aFolderThatCouldNotBeReadIsAskedForAgain(folder: String, isCanceled: Bool) async throws {
        let browser = try await ShuffledBrowser(showsSubfolders: true)
        defer { browser.remove() }
        browser.model.selectItem(browser.shown.last)
        try browser.quit(progressDelay: .milliseconds(1))
        let model = browser.model
        let launch = try await browser.startHeld { await $0.start() }
        await waitUntil { model.orderProgress != nil }
        browser.pages.setOrderReadsFail(true)
        await model.cancelOrder()
        await launch.value
        browser.catalog.release()
        try #require(model.browserError == .loadFailed && model.folderContents == nil)
        try #require(model.selectedSource == .folder(browser.trip.id))
        let id = try await browser.createItaly().id

        if folder == "can be read by now" { browser.pages.setOrderReadsFail(false) }
        if isCanceled {
            let opening = try await browser.startHeld { await $0.openCollection(id) }
            await model.cancelOrder()
            await opening.value
            browser.catalog.release()
        } else {
            browser.catalog.setOrderFailure(CatalogError.storageFailure)
            await model.openCollection(id)
            browser.catalog.setOrderFailure(nil)
        }
        #expect(model.selectedFolderIDs == [browser.trip.id])
        #expect(model.openName == "Trip")
        #expect(model.collections.highlighted == nil)
        #expect((model.collections.error == nil) == isCanceled)
        if folder == "can be read by now" {
            #expect(try browser.shown == browser.ids(in: browser.trip))
            #expect(model.browserError == nil, "it is there now")
        } else {
            #expect(model.openContents == nil && model.browserError == .loadFailed)
        }
        // And one that opens still knows the way back to it.
        browser.pages.setOrderReadsFail(false)
        await model.openCollection(id)
        try browser.requireOpen("Italy")
        model.delete(try #require(model.collections.collection(id)))
        await waitUntil { model.openName == "Trip" && model.openContents != nil }
    }

    /// While chidori starts, there are no photos from before yet.
    @Test func aFolderThatWasStillOpeningOpensAfterAll() async throws {
        let browser = try await ShuffledBrowser(order: .random)
        defer { browser.remove() }
        let id = try await browser.createItaly().id
        try browser.quit(progressDelay: .milliseconds(1))
        let model = browser.model
        let launch = try await browser.startHeld { await $0.start() }
        await waitUntil { model.orderProgress != nil }
        await model.readCollections()
        let folder = Task { await model.selectFolder(browser.other.id) }
        await waitUntil { model.selectedSource == .folder(browser.other.id) }
        let opening = Task { await model.openCollection(id) }
        await waitUntil { model.selectedSource == .collection(id) }
        await folder.value
        await waitUntil { browser.catalog.isHolding }
        try #require(model.folderContents == nil)
        await model.cancelOrder()
        browser.catalog.release()
        await opening.value
        await launch.value
        #expect(model.openName == "Other" && model.openContents != nil)
        #expect(model.selectedFolderIDs == [browser.other.id])
    }

    /// Then no folder is selected either.
    @Test(arguments: [false, true])
    func aFolderThatARefreshCouldNotReadIsAskedForAgain(isDismissed: Bool) async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let id = try await browser.createItaly().id
        // An older one to go back to.
        await model.selectFolder(browser.day.id)
        await model.openCollection(id)
        await model.selectFolder(browser.trip.id)
        browser.pages.setOrderReadsFail(true)
        await model.refreshLibrary()
        browser.pages.setOrderReadsFail(false)
        try #require(model.browserError == .loadFailed && model.folderContents == nil)
        try #require(model.selectedSource == nil)
        if isDismissed { model.browserError = nil }

        browser.catalog.setOrderFailure(CatalogError.storageFailure)
        await model.openCollection(id)
        #expect(model.openName == (isDismissed ? "Library" : "Trip") && model.openContents != nil)
        #expect(model.browserError == nil)
        #expect(model.collections.error != nil)
    }

    @Test(arguments: [
        (CatalogError.unreadableSmartCollection(CollectionReference(id: 1, name: nil)),
         "this version of chidori can't read its name or rules."),
        (.unreadableSmartCollection(CollectionReference(id: 9, name: nil)),
         "this version of chidori can't read the rules of “Unreadable name”, which it uses."),
        (.smartCollectionTooLarge(CollectionReference(id: 1, name: nil)),
         "it uses too many other smart collections."),
        (.deletedTargets([.folder(1), .keyword(2)], of: CollectionReference(id: 1, name: nil)),
         "its rules name deleted keywords and folders."),
        (.smartCollectionNotFound(1), "it is no longer in the catalog."),
    ])
    func eachReasonIsSaid(error: CatalogError, reason: String) async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let id = try await browser.create("Italy", .label(.red))
        browser.catalog.setOrderFailure(error)
        await browser.model.openCollection(id)
        #expect(browser.model.collections.error?.userMessage
            == "The smart collection “Italy” wasn't opened, because \(reason)")
        try browser.expectTripWithoutSelection()
    }

    @Test func openingCanBeTriedAgain() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let id = try await browser.createItaly().id
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        browser.catalog.setOrderFailure(CatalogError.storageFailure)
        await model.openCollection(id)
        await app.settle()
        #expect(app.readTexts.contains("Problem: Couldn't open the smart collection “Italy”. Try again."))
        browser.catalog.setOrderFailure(nil)
        try app.pressWindowButton("Try Again to Open the Smart Collection")
        await waitUntil { model.openName == "Italy" && model.openContents != nil }
        #expect(browser.shown.count == 4 && model.collections.error == nil)
    }

    @Test func anotherOrderForOneWhoseKeywordIsGoneChangesNothing() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        try await browser.deleteKeyword("Rome") { rome in
            await model.openCollection(try await browser.create("Not Rome", .not(.keyword(rome, includesNested: true))))
        }
        try browser.requireOpen("Not Rome")
        let shown = browser.shown
        await model.setFolderSortOrder(.captureDate)
        #expect(browser.shown == shown)
        #expect(model.folderSortOrder == .filename)
        #expect(model.openName == "Not Rome" && model.openContents != nil)
        #expect(model.collections.error?.userMessage
            == "The photos of “Not Rome” stay in their order, because its rules name a deleted keyword.")
        #expect(model.sortError == nil)
    }

    // MARK: - Nothing moves

    @Test(arguments: [FolderSortOrder.filename, .random])
    func photosThatNoLongerFitStayWhereTheyAre(order: FolderSortOrder) async throws {
        let browser = try await ShuffledBrowser(order: order)
        defer { browser.remove() }
        let model = browser.model
        let (id, photos) = try await browser.createItaly()
        await model.openCollection(id)
        try browser.requireOpen("Italy")
        let shown = browser.shown
        model.selectItem(shown[1])
        await waitUntil { model.selectedItem != nil }
        await model.setSelectedItemLabel(.blue)
        #expect(model.selectedItem?.colorLabel == .blue)
        // A check finds another photo that fits, and one that is missing now.
        let new = try browser.ids(in: browser.other)[0]
        try browser.label(.red, [new])
        try browser.writer.markMediaItemsMissing(ids: [shown[0]])
        await model.refreshLibrary()
        model.loadItemsIfNeeded(ids: shown)
        await waitUntil { model.folderContents?.loadedItems[shown[0]]?.isMissing == true }
        #expect(model.folderContents?.loadedItems[shown[0]]?.isMissing == true)
        #expect(browser.shown == shown)
        #expect(model.selectedItemID == shown[1])
        #expect(model.openName == "Italy" && model.openContents != nil)
        #expect(model.collections.highlighted == .collection(id))
        // A check that found nothing new in the folder tree.
        try browser.writer.markMediaItemsMissing(ids: [shown[2]])
        await model.loadLibrary(using: browser.environment, refreshing: .contents)
        model.loadItemsIfNeeded(ids: shown)
        await waitUntil { model.folderContents?.loadedItems[shown[2]]?.isMissing == true }
        // Another click on it.
        model.chooseCollectionRow(.collection(id))
        await model.leaveTurns()
        #expect(model.pendingOrder == nil)
        #expect(browser.shown == shown)

        await model.selectFolder(browser.trip.id)
        await model.openCollection(id)
        #expect(Set(browser.shown) == Set(photos).subtracting([shown[1]]).union([new]))
    }

    /// The order of the smart collection is gone by then, and finding it again would move photos.
    @Test(arguments: [FolderSortOrder.filename, .random], [false, true])
    func theSmartCollectionStaysIfIComeBackToIt(order: FolderSortOrder, isCanceled: Bool) async throws {
        let browser = try await ShuffledBrowser(order: order, showsSubfolders: true)
        defer { browser.remove() }
        let model = browser.model
        let id = try await browser.createItaly().id
        await model.openCollection(id)
        try browser.requireOpen("Italy")
        let shown = browser.shown
        model.selectItem(shown[1])
        try browser.label(nil, [shown[0]])
        if isCanceled {
            let opening = try await browser.startHeld { await $0.selectFolder(browser.other.id) }
            await model.cancelOrder()
            await opening.value
            browser.catalog.release()
        } else {
            browser.catalog.setOrderFailure(CatalogError.storageFailure)
            await model.selectFolder(browser.other.id)
            browser.catalog.setOrderFailure(nil)
        }
        #expect(browser.shown == shown && model.selectedItemID == shown[1])
        #expect(model.openName == "Italy" && model.openContents != nil)
        #expect(model.collections.highlighted == .collection(id))
        #expect(model.selectedFolderIDs.isEmpty)
        await model.refreshLibrary()
        #expect(browser.shown == shown)
        await model.setFolderSortOrder(.dateAdded)
        #expect(Set(browser.shown) == Set(shown).subtracting([shown[0]]))
    }

    /// Without a folder, a library load used to open the root folder.
    @Test(arguments: [FolderSortOrder.filename, .random])
    func indexingLeavesTheSmartCollectionOpen(order: FolderSortOrder) async throws {
        let browser = try await ShuffledBrowser(order: order, folderListInterval: .milliseconds(20))
        defer { browser.remove() }
        let model = browser.model
        await model.openCollection(try await browser.create("Photos", .kind(.photo)))
        try browser.requireOpen("Photos")
        let shown = browser.shown
        model.selectItem(shown[3])
        browser.addLateFolder()
        let indexing = Task { await model.indexEverything() }
        await waitUntil { model.isIndexing }
        await waitUntil { model.folderRows.contains { $0.folder.displayName == "Late" } }
        #expect(browser.shown == shown)
        browser.lateGate.open()
        await indexing.value
        await waitUntil { !model.isIndexing }
        #expect(try !browser.environment.catalogStore.mediaItemIDs(
            inFolder: #require(model.folderRows.first { $0.folder.displayName == "Late" }).folder.id).isEmpty)
        #expect(browser.shown == shown)
        #expect(model.selectedItemID == shown[3])
        #expect(model.openName == "Photos" && model.openContents != nil)
        #expect(model.newPhotosAbove == 0)
    }

    // MARK: - What I can do with its photos

    @Test func labelsReachPhotosThatINeverScrolledToAndCanBeUndone() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        await model.openCollection(try await browser.create("Photos", .kind(.photo)))
        try browser.requireOpen("Photos")
        let shown = browser.shown
        try #require(shown.count == 23)
        model.selectAllItems(activating: shown[0])
        // The page that is read with the first photos has two.
        #expect(model.folderContents?.loadedItems[shown[20]] == nil)
        await model.setSelectedItemLabel(.green)
        #expect(try shown.allSatisfy { try browser.item($0).colorLabel == .green })
        #expect(model.labelError == nil)
        await model.takeBack(.undo).value
        #expect(try shown.allSatisfy { try browser.item($0).colorLabel == nil })
        #expect(browser.shown == shown && model.selection.count == 23)

        model.keywordEntry.text = "Rome"
        model.takeKeywordText()
        await model.newestChange?.value
        model.confirmKeywords(try #require(model.keywordsToConfirm))
        await model.newestChange?.value
        let rome = try #require(try browser.environment.photoKeywords.all().keywords.first).id
        #expect(try browser.environment.photoKeywords.counts(ofSelection: Set(shown)).onAll.keys.contains(rome))
    }

    /// In a folder, its place tells that the item stands for another photo. Here only what was
    /// read when it was selected does.
    @Test(arguments: [false, true])
    func noneIsLabeledIfOneStandsForAnotherPhoto(isLoadedLater: Bool) async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        await model.openCollection(try await browser.create("Photos", .kind(.photo)))
        try browser.requireOpen("Photos")
        let shown = browser.shown
        model.selectAllItems(activating: shown[0])
        _ = await model.photosToChange.items()
        let replaced = shown[20]
        let name = try browser.item(replaced).displayName
        let folder = try #require([browser.trip, browser.day, browser.other].first {
            try browser.ids(in: $0).contains(replaced)
        })
        try browser.save(2, as: name, in: folder)
        try browser.prepareMatch(of: replaced, showing: 2).match()
        try #require(model.folderContents?.loadedItems[replaced] == nil)
        if isLoadedLater {
            model.loadItemsIfNeeded(ids: [replaced])
            await waitUntil { model.folderContents?.loadedItems[replaced]?.fileSize == 2 }
            try #require(model.selection.contains(replaced))
        }

        await model.setSelectedItemLabel(.green)
        #expect(model.labelError == .itemsMoved)
        #expect(model.selection.itemIDs == Set(shown).subtracting([replaced]))
        #expect(try shown.allSatisfy { try browser.item($0).colorLabel == nil })
        #expect(browser.shown == shown)
    }

    @Test func theToolbarHasTheFolderAndGoToFolderOpensIt() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let id = try await browser.createItaly().id
        let day = try browser.ids(in: browser.day)
        let app = await HostedApp(model, size: NSSize(width: 1_400, height: 850))
        defer { app.close() }
        for (folder, path) in [(browser.day, "Trip/Day"), (browser.other, "Other")] {
            await model.openCollection(id)
            try browser.requireOpen("Italy")
            // The user can only select what the window shows.
            await app.settle()
            let photo = try #require(Set(browser.shown).intersection(try browser.ids(in: folder)).first)
            model.selectItem(photo)
            await waitUntil { model.selectedItem != nil }
            await app.settle()
            let name = try browser.item(photo).displayName
            #expect(app.readTexts.contains("\(name) is in folder \(path)"))
            await model.goToFolder(of: try #require(model.selectedItem))
            #expect(model.openName == folder.displayName)
            #expect(model.selectedItemID == photo)
        }
        #expect(try browser.ids(in: browser.day) == day)
    }

    // MARK: - What needs a folder

    @Test(arguments: [false, true])
    func theSwitchForSubfoldersIsOffAndStaysAsItWas(isOn: Bool) async throws {
        let browser = try await ShuffledBrowser(order: .random, showsSubfolders: isOn)
        defer { browser.remove() }
        let model = browser.model
        await model.openCollection(try await browser.createItaly().id)
        try browser.requireOpen("Italy")
        let shown = browser.shown
        let title = "Show Photos in Subfolders"
        #expect(grayItems(NSHostingMenu(rootView: GridMenuItems(model: model)))[title] != nil)
        let toolbar = OffscreenWindow(GridToolbar(model: model), width: 900, height: 80)
        defer { toolbar.close() }
        #expect(!toolbar.pressCheckBox(title) || model.pendingOrder == nil)
        await model.setShowsSubfolders(!isOn)
        #expect(browser.shown == shown && model.showsSubfolders == isOn)
        // Balancing folders turns the switch on in a folder.
        await model.applyShuffleSettings(ShuffleSettingsChange(settings: ShuffledBrowser.balanced, seed: .kept))
        #expect(model.shuffleSettings == ShuffledBrowser.balanced)
        #expect(Set(browser.shown) == Set(shown) && model.openName == "Italy")
        #expect(model.showsSubfolders == isOn)
        #expect(await model.makeShuffleSettingsDraft()?.turnsOnSubfolders == false)
        await model.selectFolder(browser.trip.id)
        #expect(browser.shown.count == (isOn ? 17 : 12))
    }

    @Test func theFilterIsOffUntilAFolderOpens() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let id = try await browser.createItaly().id
        model.toggleFilterBar()
        await model.filter(labels: [.red])
        try #require(browser.shown.count == 2 && model.showsFilterRow)
        await model.openCollection(id)
        try browser.requireOpen("Italy")
        #expect(!model.showsFilterRow)
        #expect(browser.shown.count == 4)
        let gray = grayItems(NSHostingMenu(rootView: FilterMenuItems(model: model)))
        for title in [
            "Filter by Keyword…", "Filter by Color Label", "Filter by Rating", "Clear Filter",
            "Save Filter as Smart Collection…",
        ] {
            #expect(gray[title] != nil, "\(title)")
        }
        model.toggleFilterLabel(.blue)
        model.chooseFilterKeywords()
        await model.waitForFilter()
        #expect(browser.shown.count == 4)
        #expect(model.filtering.chosen.isEmpty && !model.filtering.isChoosingKeywords)

        await model.selectFolder(browser.trip.id)
        #expect(model.showsFilterRow && browser.shown.count == 12)
    }

    @Test func theKeywordListOffersNoFilter() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        model.selectItem(browser.shown[0])
        await model.addKeywords("Rome")
        let id = try await browser.createItaly().id
        model.showsRightPanel = true
        model.expandsKeywordList = true
        let app = await HostedApp(model, size: NSSize(width: 1_300, height: 1_000))
        defer { app.close() }
        let rome = try #require(try browser.environment.photoKeywords.all().keywords.first).id
        let menu = OffscreenWindow(KeywordContextMenu(model: model, keywordID: rome))
        defer { menu.close() }
        let item = "Show Only Photos with “Rome”"
        func help() -> String? { app.keywordFieldNamed(KeywordText.listFieldName)?.accessibilityHelp() }
        await waitUntil { (try? app.panelButton("Filter by Rome").isOn) == true }
        #expect(menu.isButtonEnabled(item) == true)
        #expect(help()?.contains("Option-Return") == true)

        await model.openCollection(id)
        try browser.requireOpen("Italy")
        await app.settle()
        #expect(try app.panelButton("Filter by Rome").isOn == false)
        #expect(menu.isButtonEnabled(item) == false)
        #expect(help()?.contains("Option-Return") == false)

        await model.selectFolder(browser.trip.id)
        await app.settle()
        #expect(try app.panelButton("Filter by Rome").isOn)
        #expect(menu.isButtonEnabled(item) == true)
    }

    @Test func whatIsAboutAFolderIsGray() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let id = try await browser.createItaly().id
        _ = try browser.writer.markFolderStale(folderID: browser.trip.id)
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        let listings = browser.fileSystem.listedPaths.count
        await model.openCollection(id)
        try browser.requireOpen("Italy")
        await app.settle()
        #expect(browser.fileSystem.listedPaths.count == listings, "no folder is checked")
        #expect(!app.readTexts.contains { $0.contains("this folder") || $0.contains("This folder") })
        let gray = grayItems(NSHostingMenu(rootView: LibraryMenuItems(model: model)))
        for title in ["Index Folder", "Reveal Folder in Finder", "Folder Color Label"] {
            #expect(gray[title] != nil, "\(title): \(gray.keys)")
        }
        #expect(gray["Delete Smart Collection…"] == nil)
    }

    // MARK: - The way back

    @Test func deletingTheOpenOneOpensTheFolderFromBefore() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let id = try await browser.createItaly().id
        let best = try await browser.create("Best", .label(.red))
        await model.selectFolder(browser.day.id)
        await model.openCollection(best)
        await model.openCollection(id)
        try browser.requireOpen("Italy")
        model.delete(try #require(model.collections.collection(best)))
        await model.newestChange?.value
        await model.leaveTurns()
        #expect(model.openName == "Italy" && model.pendingOrder == nil, "another one was deleted")
        model.delete(try #require(model.collections.collection(id)))
        await model.newestChange?.value
        await waitUntil { model.openName == "Day" && model.openContents != nil }
        #expect(try browser.shown == browser.ids(in: browser.day))
        #expect(model.selectedFolderIDs == [browser.day.id])
    }

    @Test func theNextLaunchOpensTheFolderFromBefore() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let id = try await browser.createItaly().id
        let photo = browser.shown[5]
        model.selectItem(photo)
        await waitUntil { browser.stateStore.load()?.selectedItemID == photo }
        let saved = try #require(browser.stateStore.load())
        await model.openCollection(id)
        try browser.requireOpen("Italy")
        model.selectItem(browser.shown[3])
        model.recordBrowserStateChange()
        // On the way to another folder, the selection is still that of the smart collection.
        let gate = ReadGate()
        browser.pages.afterNextItemIDsRead { gate.pass() }
        let opening = Task { await model.selectFolder(browser.other.id) }
        await waitUntil { gate.didEnter }
        model.recordBrowserStateChange()
        model.flushBrowserStateSave()
        #expect(browser.stateStore.load() == saved)
        await model.openCollection(id)
        gate.release()
        await opening.value
        try browser.requireOpen("Italy")

        try await browser.relaunch()
        await browser.model.readCollections()
        try browser.expectTrip(selecting: photo)
    }

    /// The folder from the last session is still being read.
    @Test func aSmartCollectionThatIOpenWhileChidoriStartsStaysOpen() async throws {
        let browser = try await ShuffledBrowser(order: .random)
        defer { browser.remove() }
        let id = try await browser.createItaly().id
        try browser.quit(progressDelay: .milliseconds(1))
        let model = browser.model
        browser.catalog.hold(orders: true)
        let start = Task { await model.start() }
        await waitUntil { browser.catalog.isHolding && model.orderProgress != nil }
        await model.readCollections()
        let opening = Task { await model.openCollection(id) }
        await waitUntil { model.collections.highlighted == .collection(id) }
        browser.catalog.release()
        await opening.value
        await start.value
        #expect(model.openName == "Italy" && model.openContents != nil)
        #expect(browser.shown.count == 4)
        #expect(!model.isRestoringBrowserState)
    }
}

@MainActor
private extension ShuffledBrowser {
    func expectTripWithoutSelection() throws {
        #expect(model.openName == "Trip" && model.openContents != nil)
        #expect(model.selectedFolderIDs == [trip.id])
        #expect(try shown == ids(in: trip))
    }
}

@MainActor
private extension HostedApp {
    var photosInGrid: Int { (try? grid().numberOfItems(inSection: 0)) ?? 0 }

    /// What VoiceOver can read in the window.
    var readTexts: [String] {
        (try? namesInVoiceOverOrder()) ?? []
    }

    func pressWindowButton(_ name: String) throws {
        let button = try #require(try element("AXButton", name))
        _ = button.perform(Selector(("accessibilityPerformPress")))
    }
}
#endif
