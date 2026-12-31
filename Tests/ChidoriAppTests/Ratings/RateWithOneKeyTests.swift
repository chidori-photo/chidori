// Scenarios: features/labeling/rate-with-one-key.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let names = (0..<12).map { String(format: "%02d.jpg", $0) }

@MainActor
private func openApp(_ size: NSSize = NSSize(width: 1_200, height: 850)) async throws -> HostedApp {
    let model = try makeLoupeModel(NumberedPhotoLoader())
    try model.removeRatings()
    let app = await HostedApp(model, size: size)
    app.window.isInFront = true
    return app
}

/// Two photos of the previews have a rating. The tests here only look at those that they give.
@MainActor
private func makeUnratedModel() throws -> AppModel {
    let (model, _) = try makeKeywordModel()
    try model.removeRatings()
    return model
}

// MARK: - The keys

@MainActor
@Test func theKeysAreThoseOfLightroom() throws {
    let expected: [(TypedKey, Rating)] = [
        (.zero, .unrated), (.one, .stars(.one)), (.two, .stars(.two)), (.three, .stars(.three)),
        (.four, .stars(.four)), (.five, .stars(.five)), (.x, .rejected),
    ]
    for (key, rating) in expected {
        for (modifiers, goesOn) in [
            ([], false), (.shift, true), (.capsLock, false), ([.capsLock, .shift], true), (.numericPad, false),
        ] as [(NSEvent.ModifierFlags, Bool)] {
            let found = AnnotationKey(try key.event(modifiers))
            #expect(found?.choice == .rating(rating) && found?.goesOn == goesOn, "\(key), \(modifiers.rawValue)")
        }
        for modifiers in [NSEvent.ModifierFlags.command, .option, .control, [.command, .shift]] {
            #expect(AnnotationKey(try key.event(modifiers)) == nil, "\(key), \(modifiers.rawValue)")
        }
    }
    #expect(AnnotationKey(try TypedKey.c.event(.shift)) == nil)
}

extension WindowTests {
    @Test(arguments: [
        (PhotoPlace.grid, TypedKey.four, Rating.stars(.four)), (.filmstrip, .x, .rejected), (.grid, .zero, .unrated),
        (.loupe, .x, .rejected),
    ])
    func oneKeyRatesAllSelectedPhotos(place: PhotoPlace, key: TypedKey, rating: Rating) async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        let before: [String: Rating] = ["beach.jpg": .stars(.two), "clip.mkv": .rejected, "forest.jpg": .stars(.five)]
        try model.seed(before)
        let selected = ["beach.jpg", "sunset.jpg", "clip.mkv"]
        try model.select(selected)
        if place == .loupe { model.openLoupe() }
        await app.settle()
        try app.focusPhotos(in: place)
        try app.press(key)
        await model.newestChange?.value
        var expected = before
        for name in selected { expected[name] = rating == .unrated ? nil : rating }
        #expect(try model.savedRatings() == expected)
        #expect(model.folderContents?.items.filter { selected.contains($0.displayName) }.allSatisfy { $0.rating == rating } == true)
        #expect(model.selection.count == 3)
        await model.takeBack(.undo).value
        #expect(try model.savedRatings() == before)
        #expect(model.folderContents?.items.first { $0.displayName == "clip.mkv" }?.rating == .rejected, "the cells show it")
        await model.takeBack(.redo).value
        #expect(try model.savedRatings() == expected)
    }

    @Test func starsAndRejectedReplaceEachOther() async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        try await app.select("beach.jpg")
        try app.focusPhotos()
        for (key, rating) in [
            (TypedKey.x, Rating.rejected), (.three, .stars(.three)), (.x, .rejected), (.zero, nil), (.one, .stars(.one)),
            (.five, .stars(.five)),
        ] as [(TypedKey, Rating?)] {
            try app.press(key)
            await model.newestChange?.value
            #expect(try model.savedRatings()["beach.jpg"] == rating, "\(key)")
        }
        #expect(model.ratingError == nil && model.undoReport == nil)
    }

    /// As quickly as I like: none waits until the one before is saved.
    @Test(arguments: [(PhotoPlace.grid, TypedKey.x, Rating.rejected), (.loupe, .two, .stars(.two))])
    func withShiftTheNextPhotoFollows(place: PhotoPlace, key: TypedKey, rating: Rating) async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        try await app.select("beach.jpg")
        if place == .loupe {
            model.openLoupe()
            await app.settle()
        }
        try app.focusPhotos(in: place)
        for _ in 1...3 { try app.press(key, .shift) }
        await model.newestChange?.value
        let order = try #require(model.folderContents).items.map(\.displayName)
        let start = try #require(order.firstIndex(of: "beach.jpg"))
        #expect(try model.savedRatings() == Dictionary(uniqueKeysWithValues: order[start..<start + 3].map { ($0, rating) }))
        #expect(model.selectedItem?.displayName == order[start + 3])
        #expect(model.selection.count == 1)
    }

    /// The next key must not replace what all of them have just got.
    @Test(arguments: [PhotoPlace.grid, .loupe])
    func withShiftOnlyTheNextPhotoIsSelectedAfterSeveral(place: PhotoPlace) async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        let selected = ["beach.jpg", "forest.jpg", "sunset.jpg"]
        try model.select(selected)
        model.chooseItem(try model.itemID("beach.jpg"))
        if place == .loupe { model.openLoupe() }
        await app.settle()
        try app.focusPhotos(in: place)
        try app.press(.x, .shift)
        #expect(model.selection == MediaSelection(try model.itemID("clip.mkv")))
        try app.press(.two, .shift)
        await model.newestChange?.value
        #expect(try model.savedRatings() == [
            "beach.jpg": .rejected, "forest.jpg": .rejected, "sunset.jpg": .rejected, "clip.mkv": .stars(.two),
        ])
    }

    /// Where no photo follows, the next key must not replace it either.
    @Test(arguments: [PhotoPlace.grid, .loupe])
    func withShiftAtTheEndOnlyTheLastPhotoStaysSelected(place: PhotoPlace) async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        let shown = try #require(model.openContents?.snapshot.itemIDs)
        let last = shown[shown.count - 1]
        let chosen = [shown[0], shown[shown.count - 2], last]
        try model.select(chosen.map { id in try #require(model.folderContents?.items.first { $0.id == id }).displayName })
        model.chooseItem(last)
        if place == .loupe { model.openLoupe() }
        await app.settle()
        try app.focusPhotos(in: place)
        try app.press(.x, .shift)
        #expect(model.selection == MediaSelection(last))
        try app.press(.two, .shift)
        await model.newestChange?.value
        let ratings = try model.savedRatings()
        let names = try chosen.map { id in try #require(model.folderContents?.items.first { $0.id == id }).displayName }
        #expect(ratings == [names[0]: .rejected, names[1]: .rejected, names[2]: .stars(.two)])
    }

    @Test func holdingAKeyDownRatesOnce() async throws {
        let app = try await openApp()
        defer { app.close() }
        try await app.select("beach.jpg")
        try app.focusPhotos()
        try app.press(.x, .shift)
        for _ in 1...3 { try app.press(.x, .shift, isRepeat: true) }
        await app.model.newestChange?.value
        #expect(try app.model.savedRatings() == ["beach.jpg": .rejected])
        #expect(app.model.selectedItem?.displayName == "clip.mkv")
    }

    @Test func whileITypeTheKeysAreText() async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        try await app.select("beach.jpg")
        model.goToKeywordField()
        await waitUntil { app.isInKeywordField }
        try app.press(.x)
        try app.press(.three)
        try app.press(.x, .shift)
        try app.press(.one, .shift)
        await model.newestChange?.value
        #expect(model.keywordEntry.text == "x3X!")
        #expect(try model.savedRatings().isEmpty)
        #expect(model.selectedItem?.displayName == "beach.jpg")
    }

    /// The folder tree finds folders by the letters and digits I type, such as 2024.
    @Test func theKeysDoNothingElsewhere() async throws {
        let app = try await openApp()
        defer { app.close() }
        try await app.select("beach.jpg")
        let tree = try #require(app.views(NSOutlineView.self).first { $0.accessibilityLabel() == "Folders" })
        try #require(app.window.makeFirstResponder(tree))
        // The settings, or a sheet.
        let other = PretendWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: .titled, backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        for window in [app.window, other] {
            try app.press(.x, in: window)
            try app.press(.three, in: window)
            try app.press(.x, .shift, in: window)
        }
        await app.model.newestChange?.value
        #expect(try app.model.savedRatings().isEmpty)
        #expect(app.model.selectedItem?.displayName == "beach.jpg")
        #expect(app.model.ratingError == nil)
    }

    @Test func voiceOverSaysWhatWasRated() async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        try await app.select("beach.jpg")
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        await model.rate(.stars(.one))
        #expect(await announcements.said(in: app) == ["1 star given to 1 photo or video"])
        await model.rate(.rejected)
        #expect(await announcements.said(in: app) == ["Rejected 1 photo or video"])
        await model.rate(.unrated)
        #expect(await announcements.said(in: app) == ["Rating removed from 1 photo or video"])
        await model.rate(.unrated)
        #expect(await announcements.said(in: app) == ["Note: Nothing changed, because it has no rating"])
        try model.select(["beach.jpg", "sunset.jpg"])
        _ = await announcements.said(in: app)
        await model.rate(.stars(.four))
        #expect(await announcements.said(in: app) == ["4 stars given to 2 photos and videos"])
    }
}

extension WindowTests {
    /// The photos can't be seen then, and a gray item would still take the key.
    @Test func withoutTheWindowTheKeysRateNothing() async throws {
        let app = try await openApp()
        let model = app.model
        try await app.select("beach.jpg")
        let menu = NSHostingMenu(rootView: PhotoMenuItems(model: model))
        func menuTakes(_ key: TypedKey, _ modifiers: NSEvent.ModifierFlags = []) throws -> Bool {
            menu.update()
            return menu.performKeyEquivalent(with: try key.event(modifiers))
        }
        app.closeForGood()
        await app.settle()
        for key in [TypedKey.zero, .one, .two, .three, .four, .five, .x] {
            #expect(try !menuTakes(key) && !menuTakes(key, .shift), "\(key) belongs to whatever has the keyboard")
        }
        #expect(grayItems(menu)["Rating"] != nil)
        await model.newestChange?.value
        #expect(try model.savedRatings().isEmpty)
        #expect(model.selectedItem?.displayName == "beach.jpg")

        let next = await HostedApp(model)
        defer { next.closeForGood() }
        await next.settle()
        #expect(try menuTakes(.x))
        await model.newestChange?.value
        #expect(try model.savedRatings() == ["beach.jpg": .rejected])
    }
}

// MARK: - What changes and what doesn't

@MainActor
@Test func theSameRatingAgainChangesNothing() async throws {
    let model = try makeUnratedModel()
    try model.select(["beach.jpg"])
    await model.rate(.rejected)
    #expect(model.undoReport == nil)
    await model.rate(.rejected)
    #expect(try model.savedRatings() == ["beach.jpg": .rejected])
    #expect(model.undoReport?.text == "Nothing changed, because it is already rejected.")
    #expect(model.undoReport?.kind == .note)
    #expect(model.undoMenu.undo == "Reject")
    try model.select(["beach.jpg", "sunset.jpg"])
    await model.rate(.stars(.three))
    await model.rate(.stars(.three))
    #expect(model.undoReport?.text == "Nothing changed, because all of them already have 3 stars.")
}

@MainActor
@Test func withoutASelectedPhotoTheKeySaysSo() async throws {
    let model = try makeUnratedModel()
    model.selectItem(nil)
    await model.rate(.rejected)
    #expect(model.ratingError == .nothingSelected)
    #expect(model.spokenText?.text == "Problem: Select a photo or video first.")
    try model.select(["beach.jpg"])
    await model.rate(.rejected)
    #expect(model.ratingError == nil)
}

@MainActor
@Test func filesThatChidoriCannotShowAreLeftOut() async throws {
    let model = try makeUnratedModel()
    try model.select(["beach.jpg", "notes.xyz", "sunset.jpg"])
    await model.rate(.stars(.five))
    #expect(try model.savedRatings() == ["beach.jpg": .stars(.five), "sunset.jpg": .stars(.five)])
    let text = "5 stars given to 2 photos and videos. 1 file was left out, because chidori can't show it"
    #expect(model.undoReport == UndoReport(text: "\(text).", isShown: true, kind: .problem))
    #expect(model.spokenText?.text == "Problem: \(text)")

    try model.select(["notes.xyz"])
    await model.rate(.rejected)
    #expect(try model.savedRatings().count == 2)
    #expect(model.undoReport?.text == "Nothing changed. 1 file was left out, because chidori can't show it.")
    #expect(model.undoMenu.undo == "Set Rating")
}

/// One that I saw, and one that I never scrolled to. The window knows both from when I selected them.
@MainActor
@Test(arguments: [0, 7])
func aPhotoThatIsNotTheSameAnymoreRefusesTheRatingForAll(changed: Int) async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    try #require(folder.items.count == 2)
    model.selectAllItems(activating: nil)
    _ = await model.photosToChange.details().items
    folder.fileSystem.setListing(
        names.map { LargeFolder.file($0, modifiedAt: $0 == names[changed] ? 9_000 : 1_000) }, at: LargeFolder.photosPath)
    _ = try await folder.environment.indexer.rescanFolder(folder.photos.id, policy: .folderOpen)

    func rate() async throws {
        await model.rate(.rejected)
        model.confirmRating(try #require(model.ratingToConfirm))
        model.ratingToConfirm = nil
        await model.newestChange?.value
    }
    try await rate()
    #expect(model.ratingError == .itemsMoved)
    #expect(try model.savedRatings(ids).allSatisfy { $0 == .unrated })
    let others = ids.filter { $0 != ids[changed] }
    #expect(model.selection.itemIDs == Set(others))

    try await rate()
    #expect(model.ratingError == nil)
    #expect(try model.savedRatings(others).allSatisfy { $0 == .rejected })
    #expect(try model.savedRatings([ids[changed]]) == [.unrated])
    #expect(folder.items.allSatisfy { $0.rating == ($0.id == ids[changed] ? .unrated : .rejected) })
}

@MainActor
@Test func aRatingStaysWithThePhotoThatWasSelectedWhenIPressedTheKey() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectItem(ids[6])
    try #require(model.selectedItem == nil, "its details aren't there yet")
    model.rateSelectedPhotos(.stars(.four), goesOn: true)
    #expect(model.selectedItemID == ids[7])
    await model.newestChange?.value
    #expect(model.ratingError == nil && model.ratingToConfirm == nil)
    #expect(try model.savedRatings(ids) == ids.indices.map { $0 == 6 ? .stars(.four) : .unrated })
}

/// A read that began before has the old rating.
@MainActor
@Test(arguments: [false, true])
func whatWasReadBeforeDoesNotReplaceTheRating(isUndo: Bool) async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectItem(ids[0])
    if isUndo { await model.rate(.rejected) }
    // Saving the selection reads the paths of its photos with the same probe.
    await waitUntil { model.browserStatePendingKeyFetches.isEmpty }
    let gate = ReadGate()
    folder.pageProbe.afterNextItemsRead { gate.pass() }
    let refresh = Task { await model.refreshLibrary() }
    await waitUntil { gate.didEnter }
    if isUndo {
        await model.takeBack(.undo).value
    } else {
        await model.rate(.rejected)
    }
    gate.release()
    await refresh.value
    #expect(folder.item(ids[0])?.rating == (isUndo ? .unrated : .rejected))
}

@MainActor
@Test func ratingManyPhotosIsConfirmedFirst() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectItem(ids[0])
    model.extendSelection(to: ids[7])
    await model.rate(.rejected, goesOn: true)
    let question = try #require(model.ratingToConfirm)
    #expect(question.title == "Reject 8 photos and videos?" && question.button == "Reject")
    #expect(question.message == "This replaces the ratings they have now. chidori deletes no files.")
    #expect(try model.savedRatings(ids).allSatisfy { $0 == .unrated })
    #expect(model.selection.count == 8, "it goes on only once I confirm")
    // A key pressed right before the question opened doesn't change what its button does.
    await model.rate(.stars(.two))
    #expect(model.ratingToConfirm?.rating == .rejected)
    model.ratingToConfirm = nil

    model.confirmRating(question)
    await model.newestChange?.value
    #expect(try model.savedRatings(ids) == ids.indices.map { $0 < 8 ? .rejected : .unrated })
    #expect(model.selection.count == 1)

    // One without a rating, which would show a rejection that slips through.
    model.selectItem(ids[8])
    model.confirmRating(question)
    await model.newestChange?.value
    #expect(model.ratingError == .selectionChanged)
    #expect(try model.savedRatings(ids).count { $0 == .rejected } == 8)
}

@MainActor
@Test func theQuestionCountsOnlyWhatIsRated() async throws {
    let folder = try await LargeFolder(names: ["1.jpg", "2.jpg", "3.jpg", "4.xyz"])
    defer { folder.remove() }
    let model = folder.model
    model.selectAllItems(activating: nil)
    await model.rate(.stars(.three))
    let question = try #require(model.ratingToConfirm)
    #expect(question.title == "Give 3 stars to 3 photos and videos?")
    #expect(question.message
        == "This replaces the ratings they have now. 1 file is left out, because chidori can't show it.")
    model.ratingToConfirm = nil
    await model.rate(.unrated)
    #expect(model.ratingToConfirm?.title == "Remove the ratings of 4 files?")
}

@MainActor
@Test func tooManyPhotosForOneRatingAreRefused() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let others = (1...Int64(AppModel.labelLimit)).map { $0 + 1_000_000 }
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selection = MediaSelection(Set(others), activeID: ids[0])
    await model.rate(.rejected)
    #expect(model.ratingError == .tooManyItems(AppModel.labelLimit + 1))
    let message = try #require(model.ratingError?.userMessage)
    #expect(message.contains(100_001.formatted()) && message.contains(100_000.formatted()))
    #expect(try model.savedRatings(ids).allSatisfy { $0 == .unrated })
}

/// While another folder opens, the photos in view are about to go.
@MainActor
@Test func whileAnotherFolderOpensNothingIsRated() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectItem(ids[0])
    model.selectedSource = .folder(folder.travel.id)
    try #require(model.isLeavingFolder)
    await model.rate(.rejected)
    #expect(try model.savedRatings(ids).allSatisfy { $0 == .unrated })
    #expect(model.ratingError == nil)
}

/// Nobody knows what the photo was that can't be read anymore.
@MainActor
@Test func aSelectedPhotoThatIsGoneRefusesTheRatingForAll() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selection = MediaSelection([ids[0], 999_999], activeID: ids[0])
    await model.rate(.rejected)
    let failedBefore = model.failedChangeCount
    model.confirmRating(try #require(model.ratingToConfirm))
    await model.newestChange?.value
    #expect(model.ratingError == .itemsMoved)
    #expect(model.failedChangeCount == failedBefore + 1, "a ⌘Z right after it would undo nothing")
    #expect(try model.savedRatings(ids).allSatisfy { $0 == .unrated })
}

/// The message is about the photos in view, as they were.
@MainActor
@Test(arguments: [false, true])
func aRatingMessageIsOverWithAnotherFolderOrARefresh(isRefresh: Bool) async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    folder.model.selectItem(nil)
    await folder.model.rate(.rejected)
    try #require(folder.model.ratingError != nil)
    if isRefresh {
        await folder.model.refreshLibrary()
    } else {
        await folder.model.selectFolder(folder.travel.id)
    }
    #expect(folder.model.ratingError == nil)
}

/// As after a label (`photosThatNoLongerFitStayWhereTheyAre`).
@MainActor
@Test(arguments: [FolderSortOrder.filename, .random])
func aPhotoThatNoLongerFitsTheOpenSmartCollectionStays(order: FolderSortOrder) async throws {
    let browser = try await ShuffledBrowser(order: order)
    defer { browser.remove() }
    let model = browser.model
    let writer = try #require(browser.store.base as? any CatalogWriter)
    let id = try writer.createSmartCollection(
        named: CollectionName("Not rejected"), rules: RuleTree(.not(.rejected)), inFolder: nil).id
    await model.readCollections()
    await model.openCollection(id)
    try #require(model.openName == "Not rejected" && model.openContents != nil)
    let shown = browser.shown
    model.selectItem(shown[1])
    await waitUntil { model.selectedItem != nil }
    await model.rate(.rejected)
    #expect(try browser.item(shown[1]).rating == .rejected)
    await model.refreshLibrary()
    await waitUntil { model.selectedItem != nil }
    #expect(browser.shown == shown)
    #expect(model.selectedItemID == shown[1] && model.selectedItem?.rating == .rejected)

    await model.selectFolder(browser.trip.id)
    await model.openCollection(id)
    #expect(Set(browser.shown) == Set(shown).subtracting([shown[1]]))
}

// MARK: - The menus

private let choices = ["No rating", "1 star", "2 stars", "3 stars", "4 stars", "5 stars", "Rejected"]

@MainActor
private func submenu(_ title: String, of menu: NSMenu) throws -> NSMenu {
    menu.update()
    let submenu = try #require(menu.items.first { $0.title == title }?.submenu, "\(title) in \(menuTitles(menu))")
    submenu.update()
    return submenu
}

/// Without `performActionForItem`, which does nothing before a test has opened a window.
@MainActor
private func choose(_ title: String, in menu: NSMenu) throws {
    let item = try #require(menu.items.first { $0.title == title }, "\(title)")
    #expect(NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item))
}

@MainActor
@Test func onlyTheMenuBarHasTheKeysAndTheNextPhoto() throws {
    let model = try makeUnratedModel()
    try model.select(["beach.jpg"])
    let photo = try #require(model.selectedItem)
    // Without its parent, a submenu of SwiftUI stops working.
    let photoMenu = model.makePhotoMenu(for: photo.id, photo)
    let context = try submenu("Rating", of: photoMenu)
    #expect(menuTitles(context) == choices)
    #expect(context.items.allSatisfy { $0.keyEquivalent.isEmpty })

    let menuBar = NSHostingMenu(rootView: PhotoMenuItems(model: model))
    let bar = try submenu("Rating", of: menuBar)
    #expect(menuTitles(bar) == choices + ["-"] + choices.map { "\($0), then next photo" })
    let keys = ["0", "1", "2", "3", "4", "5", "x"]
    #expect(bar.items.prefix(7).map(\.keyEquivalent) == keys)
    #expect(bar.items.prefix(7).allSatisfy { $0.keyEquivalentModifierMask == [] })
    #expect(bar.items.suffix(7).map(\.keyEquivalent) == keys)
    #expect(bar.items.suffix(7).allSatisfy { $0.keyEquivalentModifierMask == .shift })
    // A gray item would still take the letter that I type into a text.
    model.selectItem(nil)
    #expect(try submenu("Rating", of: NSHostingMenu(rootView: PhotoMenuItems(model: model))).items
        .allSatisfy { $0.isEnabled || $0.isSeparatorItem })
}

@MainActor
private func checked(_ model: AppModel, _ title: String) throws -> [String] {
    let photo = try #require(model.selectedItem)
    return try submenu(title, of: model.makePhotoMenu(for: photo.id, photo)).items.filter { $0.state == .on }.map(\.title)
}

@MainActor
@Test func theRatingThatAllHaveIsChecked() throws {
    let model = try makeUnratedModel()
    try model.seed(["beach.jpg": .rejected, "sunset.jpg": .rejected, "harbor.jpg": .stars(.one)])
    try model.select(["beach.jpg", "sunset.jpg"])
    #expect(try checked(model, "Rating for 2 Photos") == ["Rejected"])
    try model.select(["beach.jpg", "harbor.jpg"])
    #expect(try checked(model, "Rating for 2 Photos") == [])
    try model.select(["forest.jpg"])
    #expect(try checked(model, "Rating") == ["No rating"])
    // An unsupported file can't have one, so it doesn't count.
    try model.select(["notes.xyz", "harbor.jpg", "beach.jpg", "sunset.jpg"])
    model.toggleItem(try model.itemID("harbor.jpg"))
    #expect(try checked(model, "Rating for 2 Photos") == ["Rejected"])
}

/// Most of them aren't loaded, so the catalog knows it.
@MainActor
@Test(arguments: [true, false])
func theMenuBarKnowsTheRatingOfPhotosThatINeverSaw(haveSame: Bool) async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let store = folder.environment.catalogStore
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    let writer = try #require(store as? any CatalogWriter)
    _ = try writer.setMediaItemRatings(store.mediaItems(ids: haveSame ? ids : Array(ids.dropLast())), rating: .stars(.two))
    await model.refreshLibrary()
    model.selectAllItems(activating: nil)
    model.menuBarDidOpen()
    let menu = NSHostingMenu(rootView: PhotoMenuItems(model: model))
    func checked() throws -> [String] {
        try submenu("Rating", of: menu).items.filter { $0.state == .on }.map(\.title)
    }
    await model.openedMenu.inMenuBar?.catalogRead?.value
    await waitUntilMainThreadIsIdle()
    #expect(try checked() == (haveSame ? ["2 stars"] : []))
}

@MainActor
@Test func theRatingOfAFileFromBeforeCanOnlyBeRemoved() async throws {
    let folder = try await LargeFolder(names: ["1.jpg", "2.xyz"])
    defer { folder.remove() }
    let model = folder.model
    let writer = try #require(folder.environment.catalogStore as? any CatalogWriter)
    let file = try #require(folder.item(named: "2.xyz"))
    model.selectItem(file.id)
    #expect(!menuTitles(model.makePhotoMenu(for: file.id, file)).contains("Rating"))

    // As if chidori could show it for a while.
    func save(as kind: MediaKind, _ metadata: TechnicalMetadata) throws {
        try writer.upsertMediaItems([MediaItemDraft(
            volumeID: file.volumeID, folderID: file.folderID, kind: kind, path: file.path, metadata: metadata,
            fileSize: file.fileSize, modifiedAt: file.modifiedAt, dateAdded: file.dateAdded)])
    }
    try save(as: .photo, .photo(PhotoMetadata(width: 10, height: 10)))
    _ = try writer.setMediaItemRatings(folder.environment.catalogStore.mediaItems(ids: [file.id]), rating: .rejected)
    try save(as: .unsupported, .unsupported)
    await model.refreshLibrary()
    await waitUntil { model.selectedItem?.rating == .rejected }
    let now = try #require(model.selectedItem)
    let menu = model.makePhotoMenu(for: now.id, now)
    let ratings = try submenu("Rating", of: menu)
    #expect(menuTitles(ratings) == ["No rating"])
    try choose("No rating", in: ratings)
    withExtendedLifetime(menu) {}
    await model.newestChange?.value
    #expect(try model.savedRatings([file.id]) == [.unrated])
    #expect(model.ratingError == nil && model.undoReport == nil)
}

@MainActor
@Test func aRatingInTheMenuOfAnotherPhotoIsOnlyForThatOne() async throws {
    let model = try makeUnratedModel()
    try model.select(["beach.jpg", "sunset.jpg"])
    let selection = model.selection
    let harbor = try #require(model.folderContents?.items.first { $0.displayName == "harbor.jpg" })
    let menu = model.makePhotoMenu(for: harbor.id, harbor)
    try choose("Rejected", in: submenu("Rating", of: menu))
    withExtendedLifetime(menu) {}
    await model.newestChange?.value
    #expect(try model.savedRatings() == ["harbor.jpg": .rejected])
    #expect(model.selection == selection)
    await model.takeBack(.undo).value
    #expect(try model.savedRatings().isEmpty)
}

/// As with a label.
@MainActor
@Test func theMenuOfAnUnselectedPhotoThatIsStillLoadingRatesIt() async throws {
    // Without it, an item of a menu does nothing.
    _ = NSApplication.shared
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectItem(ids[0])
    let selection = model.selection
    try #require(model.folderContents?.loadedItems[ids[8]] == nil)
    let menu = model.makePhotoMenu(for: ids[8], nil)
    #expect(grayItems(menu)["Rating"] == nil)
    let ratings = try submenu("Rating", of: menu)
    ratings.performActionForItem(at: ratings.indexOfItem(withTitle: "Rejected"))
    withExtendedLifetime(menu) {}
    await model.newestChange?.value
    #expect(model.ratingError == nil && model.ratingToConfirm == nil)
    #expect(try model.savedRatings(ids) == ids.indices.map { $0 == 8 ? .rejected : .unrated })
    #expect(model.selection == selection)
}

@MainActor
@Test(arguments: [false, true])
func theMenusRateOnlyThePhotosTheyNamed(isMenuBar: Bool) async throws {
    let model = try makeUnratedModel()
    try model.select(["beach.jpg", "sunset.jpg"])
    let photo = try #require(model.selectedItem)
    model.menuBarDidOpen()
    let menu = isMenuBar ? NSHostingMenu(rootView: PhotoMenuItems(model: model)) : model.makePhotoMenu(for: photo.id, photo)
    let ratings = try submenu("Rating for 2 Photos", of: menu)
    model.selectItem(try model.itemID("harbor.jpg"))
    try choose("Rejected", in: ratings)
    withExtendedLifetime(menu) {}
    await model.newestChange?.value
    #expect(model.ratingError == .itemsMoved)
    #expect(try model.savedRatings().isEmpty)
}

@MainActor
@Test func theMenuBarGoesToTheNextPhotoToo() async throws {
    let model = try makeUnratedModel()
    try model.select(["beach.jpg"])
    model.menuBarDidOpen()
    let menu = NSHostingMenu(rootView: PhotoMenuItems(model: model))
    let ratings = try submenu("Rating", of: menu)
    try choose("Rejected, then next photo", in: ratings)
    withExtendedLifetime(menu) {}
    await model.newestChange?.value
    #expect(try model.savedRatings() == ["beach.jpg": .rejected])
    #expect(model.selectedItem?.displayName == "clip.mkv")
}

// MARK: - Loupe view

extension WindowTests {
    @Test(arguments: [HostedApp.smallest, NSSize(width: 1_440, height: 850)])
    func loupeViewShowsTheRatingInItsMenuBelowThePhoto(size: NSSize) async throws {
        let app = try await openApp(size)
        defer { app.close() }
        let model = app.model
        model.showsRightPanel = size == HostedApp.smallest
        try await app.select("beach.jpg")
        model.openLoupe()
        await app.settle()
        let menuName = "Rating for beach.jpg"
        func shown() throws -> String? {
            try app.element("AXMenuButton", menuName)?.value(forKey: "accessibilityValue") as? String
        }
        func others() throws -> [String: NSRect] { try app.photoToolbar().filter { $0.key != menuName } }
        #expect(try shown() == "No rating")
        let toolbar = try others()
        for (rating, name) in [(Rating.stars(.five), "5 stars"), (.stars(.one), "1 star"), (.rejected, "Rejected")] {
            await model.rate(rating)
            await app.settle()
            #expect(try shown() == name)
            #expect(try others() == toolbar, "no other control moves")
            #expect(app.largePhoto?.accessibilityLabel()?.contains(", \(name), Red label") == true)
        }
    }
}
#endif
