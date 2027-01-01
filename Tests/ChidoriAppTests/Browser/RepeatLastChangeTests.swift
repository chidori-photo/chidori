// Scenarios: features/labeling/repeat-last-change.feature. Which photos it reaches is in
// OnlyChosenPhotosChangeTests.
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
private func makeModel() async throws -> (AppModel, KeywordCatalogProbe) {
    let (model, probe) = try makeKeywordModel()
    try model.removeRatings()
    await model.readKeywordTree()
    return (model, probe)
}

@MainActor
private extension AppModel {
    /// The item in the Edit menu: its title, and whether it can be chosen.
    var repeatItem: (title: String, isOn: Bool) {
        let menu = NSHostingMenu(rootView: RepeatMenuItem(model: self))
        menu.update()
        return (menu.items.first?.title ?? "", menu.items.first?.isEnabled == true)
    }

    /// Selects these photos and repeats, as the key does.
    func repeatFor(_ names: String...) async throws {
        try select(names)
        repeatLastChange()
        await newestChange?.value
    }

    func delete(_ path: String) async throws {
        askToDeleteKeyword(try keywordID(path))
        await newestChange?.value
        let deletion = try #require(keywordList.deletion)
        keywordList.deletion = nil
        deleteKeyword(deletion)
        await newestChange?.value
    }

    func rename(_ path: String, to name: String) async throws {
        startRenamingKeyword(try keywordID(path))
        keywordList.newName = name
        renameKeyword()
        await newestChange?.value
    }

    func move(_ path: String, into parent: String?) async throws {
        moveKeyword(try keywordID(path), into: try parent.map(keywordID))
        await newestChange?.value
    }

    var allPaths: [String] {
        get throws {
            let tree = try #require(environment).photoKeywords.all()
            return tree.keywords.map { tree.path(of: $0.id).map(\.name.text).joined(separator: " > ") }.sorted()
        }
    }
}

// MARK: - What is repeated

@MainActor
@Test func aLabelAndARatingAreRepeated() async throws {
    let (model, _) = try await makeModel()
    try model.select(["beach.jpg"])
    await model.chooseSelectedItemLabel(.red)
    #expect(model.repeatItem == ("Repeat “Set Red Label”", true))
    try await model.repeatFor("harbor.jpg", "sunset.jpg")
    #expect(model.selectedItem?.colorLabel == .red)
    await model.takeBack(.undo).value
    #expect(model.undoReport?.text == "Undid “Set Red Label” for 2 photos and videos.")

    try model.select(["beach.jpg"])
    await model.rate(.stars(.three))
    #expect(model.repeatItem.title == "Repeat “Set 3 Stars”")
    try await model.repeatFor("harbor.jpg", "sunset.jpg")
    let three = Rating.stars(.three)
    #expect(try model.savedRatings() == ["beach.jpg": three, "harbor.jpg": three, "sunset.jpg": three])
    await model.rate(.stars(.one))
    #expect(model.repeatItem.title == "Repeat “Set 1 Star”")
    await model.rate(.rejected)
    #expect(model.repeatItem.title == "Repeat “Reject”")
}

@MainActor
@Test func allKeywordsThatIAddedAtOnceAreRepeated() async throws {
    let (model, _) = try await makeModel()
    try model.select(["beach.jpg"])
    // Beach has Rome already, which makes no difference, and neither does typing one twice.
    await model.addKeywords("Rome, Harbor, 2019, Harbor")
    #expect(model.repeatItem == ("Repeat “Add Rome, Harbor, 2019”", true))
    try await model.repeatFor("harbor.jpg", "sunset.jpg")
    #expect(try model.savedKeywords(of: ["harbor.jpg", "sunset.jpg", "forest.jpg"])
        == [["2019", "Harbor", "Italy > Rome"], ["2019", "Family", "Harbor", "Italy > Rome"], ["Family"]])
    await model.takeBack(.undo).value
    #expect(try model.savedKeywords(of: ["harbor.jpg", "sunset.jpg"]) == [[], ["Family"]])
    #expect(model.repeatItem.title == "Repeat “Add Rome, Harbor, 2019”")
}

@MainActor
@Test func whatIAskedForCountsAlsoIfNothingChanged() async throws {
    let (model, _) = try await makeModel()
    try model.select(["beach.jpg"])
    await model.setSelectedItemLabel(.red)
    await model.rate(.rejected)
    await model.setSelectedItemLabel(.red)
    try #require(model.undoState.isAfterEmptyChange)
    #expect(model.repeatItem.title == "Repeat “Set Red Label”")
    await model.addKeywords("Rome")
    try #require(model.undoState.isAfterEmptyChange)
    #expect(model.repeatItem.title == "Repeat “Add Rome”")
}

/// I asked for it, so I can give it to the next photo, or try again.
@MainActor
@Test func whatWasRefusedIsRepeated() async throws {
    let folder = try await LargeFolder(names: ["a.jpg", "b.jpg", "c.jpg"])
    defer { folder.remove() }
    let model = folder.model
    await model.readKeywordTree()
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectItem(ids[0])
    await model.setSelectedItemLabel(.red)
    model.selectItem(ids[1])
    // Another photo takes its place, and the window doesn't know it yet.
    folder.fileSystem.setListing(
        ["a.jpg", "b.jpg", "c.jpg"].map { LargeFolder.file($0, modifiedAt: $0 == "b.jpg" ? 9_000 : 1_000) },
        at: LargeFolder.photosPath)
    _ = try await folder.environment.indexer.rescanFolder(folder.photos.id, policy: .folderOpen)
    await model.addKeywords("Boats")
    try #require(model.keywordError == .notAdded(["Boats"], .itemMoved))
    #expect(model.repeatItem.title == "Repeat “Add Boats”")
    model.selectItem(ids[2])
    model.repeatLastChange()
    await model.newestChange?.value
    #expect(try model.savedKeywords(ofItem: ids[2]) == ["Boats"])
}

/// Each of these ways adds Rome to Harbor.
@MainActor
@Test(arguments: ["field", "answer", "recent", "Shift-K", "box", "active photo"])
func keywordsAreRepeatedHoweverIAddedThem(way: String) async throws {
    let (model, _) = try await makeModel()
    try model.select(["harbor.jpg"])
    let rome = try model.keywordID("Italy > Rome")
    switch way {
    case "field": await model.addKeywords("Rome")
    case "answer":
        try model.createKeywords("Rome")
        await model.addKeywords("Rome")
        let question = try #require(model.keywordQuestions?.current)
        #expect(!model.repeatItem.isOn, "nothing is added yet")
        model.pickKeyword(question.options[0], for: question.id)
    case "recent": model.addRecentKeyword(KeywordOption(.existing(rome), in: try #require(model.keywordTree)))
    case "Shift-K":
        model.chooseKeyword(.existing(rome))
        #expect(!model.repeatItem.isOn, "choosing adds nothing")
        model.toggleChosenKeyword()
    case "box":
        await model.readKeywords(of: model.itemsForKeywords)
        model.pressBox(of: rome)
    default:
        try model.select(["forest.jpg"])
        await model.addKeywords("Rome")
        await model.setSelectedItemLabel(.red)
        try model.select(["harbor.jpg", "forest.jpg"])
        model.chooseItem(try model.itemID("forest.jpg"))
        model.addKeywordsOfActivePhoto(to: model.photosNow)
    }
    await model.newestChange?.value
    try model.select(["forest.jpg"])
    let numbers = model.recentKeywordIDs
    try await model.repeatFor("sunset.jpg")
    #expect(try model.savedKeywords(of: ["sunset.jpg"]) == [["Family", "Italy > Rome"]])
    #expect(model.recentKeywordIDs == numbers)
}

@MainActor
@Test func whatTakesSomethingAwayIsNotRepeated() async throws {
    let (model, _) = try await makeModel()
    #expect(model.repeatItem == ("Repeat", false))
    try model.select(["beach.jpg"])
    await model.setSelectedItemLabel(nil)
    await model.rate(.unrated)
    model.changeSelectedKeyword(.remove(try model.keywordID("Italy > Rome")))
    await model.newestChange?.value
    #expect(model.repeatItem == ("Repeat", false))

    await model.setSelectedItemLabel(.red)
    let red = "Repeat “Set Red Label”"
    await model.setSelectedItemLabel(nil)
    await model.rate(.unrated)
    model.chooseKeyword(.existing(try model.keywordID("Family")))
    // All have it, so Shift-K removes it.
    model.toggleChosenKeyword()
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: ["beach.jpg"]) == [[]])
    #expect(model.repeatItem.title == red)
    for direction in [UndoDirection.undo, .undo, .redo] {
        await model.takeBack(direction).value
        #expect(model.repeatItem.title == red)
    }
    // A question about a name that I leave.
    try model.createKeywords("Rome")
    await model.addKeywords("Rome")
    try #require(model.keywordQuestions != nil)
    model.cancelKeywordQuestions()
    #expect(model.repeatItem.title == red)
    // The active photo has no keywords.
    try model.select(["harbor.jpg", "sunset.jpg"])
    model.chooseItem(try model.itemID("harbor.jpg"))
    model.addKeywordsOfActivePhoto(to: model.photosNow)
    await model.newestChange?.value
    try #require(model.keywordError == .activeHasNoKeywords)
    #expect(model.repeatItem.title == red)
}

@MainActor
@Test func aLabelForAFolderIsNotRepeated() async throws {
    let (model, _) = try await makeModel()
    try model.select(["beach.jpg"])
    await model.setSelectedItemLabel(.red)
    await model.setFolderLabel(.green, for: [try #require(model.selectedFolderID)])
    #expect(model.repeatItem.title == "Repeat “Set Red Label”")
    try await model.repeatFor("harbor.jpg")
    #expect(model.selectedItem?.colorLabel == .red)
    #expect(model.repeatItem.title == "Repeat “Set Red Label”")
}

@MainActor
@Test func afterOpeningChidoriThereIsNothingToRepeat() async throws {
    let name = "RepeatLastChangeTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let (model, _) = try await makeModel()
    try model.select(["beach.jpg"])
    await model.addKeywords("Rome")
    let next = AppModel(loupeDefaults: defaults)
    next.environment = model.environment
    await next.readKeywordTree()
    #expect(next.repeatItem == ("Repeat", false))
}

// MARK: - The title

@MainActor
@Test func theTitleSaysWhichKeywordAndIsCutOff() async throws {
    let (model, _) = try await makeModel()
    try model.createKeywords("Travel > Rome")
    try model.select(["harbor.jpg"])
    await model.addKeywords("Italy > Rome, Harbor “Blue”")
    #expect(model.repeatItem.title == "Repeat “Add Italy > Rome, Harbor ‘Blue’”")
    let names = (1...20).map { "Trip \($0)" }
    await model.addKeywords(names.joined(separator: ", "))
    #expect(model.repeatItem.title == "Repeat “Add Trip 1, Trip 2, Trip 3, Trip 4, Trip 5, Trip 6…”")
    try await model.repeatFor("beach.jpg")
    #expect(try Set(model.savedKeywords(of: ["beach.jpg"])[0]).isSuperset(of: names))
}

// MARK: - Undo, and keywords that are others by now

@MainActor
@Test func aNewKeywordIsCreatedAgainAfterAnUndo() async throws {
    let (model, _) = try await makeModel()
    try model.select(["beach.jpg"])
    await model.addKeywords("Harbor")
    for _ in 1...2 {
        await model.takeBack(.undo).value
        await model.readKeywordTree()
        try #require(try !model.allPaths.contains("Harbor"))
        #expect(model.repeatItem == ("Repeat “Add Harbor”", true))
        try await model.repeatFor("harbor.jpg")
        #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Harbor"]])
    }
    // It is the same one, so it is still found under another name.
    try await model.rename("Harbor", to: "Port")
    await model.readKeywordTree()
    #expect(model.repeatItem.title == "Repeat “Add Port”")
}

@MainActor
@Test func aRenamedAndMovedKeywordIsStillTheSame() async throws {
    let (model, _) = try await makeModel()
    try model.select(["beach.jpg"])
    await model.addKeywords("Harbor")
    try await model.rename("Harbor", to: "Port")
    try await model.move("Port", into: "Italy")
    await model.readKeywordTree()
    let before = try model.allPaths
    #expect(model.repeatItem.title == "Repeat “Add Port”")
    try await model.repeatFor("harbor.jpg")
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Italy > Port"]])
    #expect(try model.allPaths == before)
}

@MainActor
@Test func aDeletedKeywordIsLeftOutAndNotCreatedAgain() async throws {
    let (model, _) = try await makeModel()
    try model.select(["beach.jpg"])
    await model.addKeywords("Harbor, Ferry")
    try await model.delete("Harbor")
    await model.readKeywordTree()
    #expect(model.repeatItem.title == "Repeat “Add Ferry”")
    try await model.repeatFor("harbor.jpg")
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Ferry"]])
    try #require(try !model.allPaths.contains("Harbor"))
    await model.takeBack(.undo).value

    try await model.delete("Ferry")
    await model.readKeywordTree()
    #expect(model.repeatItem == ("Repeat", false))
    // The menu can be out of date.
    try await model.repeatFor("harbor.jpg")
    #expect(model.keywordError == .keywordNotFound)
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [[]])
    #expect(try Set(model.allPaths).isDisjoint(with: ["Harbor", "Ferry"]))
    await model.takeBack(.undo).value
    await model.takeBack(.undo).value
    await model.readKeywordTree()
    #expect(model.repeatItem.title == "Repeat “Add Harbor, Ferry”")
}

/// After the deletion is undone, the keyword is as new as before.
@MainActor
@Test func aKeywordThatUndoTookAwayIsCreatedAgainAlsoAfterADeletion() async throws {
    let (model, _) = try await makeModel()
    try model.select(["beach.jpg"])
    await model.addKeywords("Harbor")
    try await model.delete("Harbor")
    await model.takeBack(.undo).value
    await model.takeBack(.undo).value
    await model.readKeywordTree()
    try #require(try !model.allPaths.contains("Harbor"))
    #expect(model.repeatItem == ("Repeat “Add Harbor”", true))
    try await model.repeatFor("harbor.jpg")
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Harbor"]])
}

/// The text with the question counted last while the keyword was deleted.
@MainActor
@Test func aDeletedKeywordStaysForgottenBehindATextThatCameToNothing() async throws {
    let (model, _) = try await makeModel()
    try model.createKeywords("Rome")
    try model.select(["beach.jpg"])
    await model.addKeywords("Harbor, Ferry")
    await model.addKeywords("Rome")
    try #require(model.keywordQuestions != nil)
    model.cancelKeywordQuestions()
    try await model.delete("Harbor")
    await model.readKeywordTree()
    #expect(model.repeatItem.title == "Repeat “Add Ferry”")
    try await model.repeatFor("harbor.jpg")
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Ferry"]])
    #expect(try !model.allPaths.contains("Harbor"))
    // Another one with its name isn't what I added.
    try model.createKeywords("Harbor")
    for _ in 1...2 {
        try await model.repeatFor("forest.jpg")
        #expect(try model.savedKeywords(of: ["forest.jpg"]) == [["Family", "Ferry"]])
    }
}

@MainActor
@Test func aRenamedKeywordIsStillTheSameAfterARepeat() async throws {
    let (model, _) = try await makeModel()
    try model.select(["beach.jpg"])
    await model.addKeywords("Travel > Harbor")
    try await model.rename("Travel > Harbor", to: "Port")
    try model.createKeywords("Travel > Harbor")
    await model.readKeywordTree()
    try await model.repeatFor("harbor.jpg")
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Travel > Port"]])
    #expect(model.repeatItem.title == "Repeat “Add Port”")
    try await model.repeatFor("forest.jpg")
    #expect(try model.savedKeywords(of: ["forest.jpg"]) == [["Family", "Travel > Port"]])
}

@MainActor
@Test func noSecondKeywordWithTheSameNameIsCreated() async throws {
    let (model, _) = try await makeModel()
    try model.select(["beach.jpg"])
    await model.addKeywords("Rome, Travel > Harbor")
    await model.takeBack(.undo).value
    try model.createKeywords("Harbor")
    let before = try model.allPaths
    try await model.repeatFor("harbor.jpg")
    #expect(try model.allPaths == before)
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [[]], "all or none")
    #expect(model.keywordError?.userMessage == """
        “Rome, Harbor” wasn't added. A keyword called “Harbor” exists somewhere else by now. \
        Type what you want to add.
        """)
    #expect(model.failedChangeCount == 1, "a ⌘Z pressed together with it undoes nothing")
}

/// A second one that I wanted, after I was asked, is created again without a question.
@MainActor
@Test func aSecondKeywordThatIWantedIsCreatedAgain() async throws {
    let (model, _) = try await makeModel()
    try model.select(["harbor.jpg"])
    await model.addKeywords("Travel > Rome")
    let question = try #require(model.keywordQuestions?.current)
    model.pickKeyword(question.options[1], for: question.id)
    await model.newestChange?.value
    await model.takeBack(.undo).value
    try await model.repeatFor("forest.jpg")
    #expect(model.keywordError == nil)
    #expect(try model.savedKeywords(of: ["forest.jpg"]) == [["Family", "Travel > Rome"]])
}

/// Something can bring back a Harbor after chidori looked whether there is one.
@MainActor
@Test func aKeywordThatComesRightBeforeTheChangeStopsIt() async throws {
    let (model, probe) = try await makeModel()
    try model.select(["harbor.jpg"])
    await model.addKeywords("Travel > Harbor")
    await model.takeBack(.undo).value
    let before = try model.allPaths
    let gate = AppTestGate()
    defer { gate.open() }
    let reads = probe.treeReads.count
    probe.blockNextTreeRead(with: gate)
    model.repeatLastChange()
    await waitUntil { probe.treeReads.count == reads + 1 }
    try model.createKeywords("Harbor")
    gate.open()
    await model.newestChange?.value
    #expect(try model.allPaths == (before + ["Harbor"]).sorted())
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [[]])
    #expect(model.keywordError == .notAdded(["Harbor"], .keywordsChanged))
}

// MARK: - Questions, limits and messages

@MainActor
@Test func manyPhotosAreAskedAboutAsForTheChangeItself() async throws {
    let folder = try await LargeFolder(names: (1...120).map { "\($0).jpg" })
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectItem(ids[0])
    await model.chooseSelectedItemLabel(.red)
    model.selectAllItems(activating: nil)
    // I say no to another one, so it is still red.
    await model.chooseSelectedItemLabel(.blue)
    try #require(model.labelToConfirm != nil)
    model.labelToConfirm = nil
    model.rateSelectedPhotos(.rejected)
    await model.newestChange?.value
    try #require(model.ratingToConfirm != nil)
    model.ratingToConfirm = nil
    #expect(model.repeatItem.title == "Repeat “Set Red Label”")

    model.repeatLastChange()
    let question = try #require(model.labelToConfirm)
    #expect(question.label == .red && question.photos.count == 120)
    model.labelToConfirm = nil
    await model.chooseSelectedItemLabel(.green)
    let green = try #require(model.labelToConfirm)
    model.labelToConfirm = nil
    await model.confirmLabel(green)
    #expect(model.repeatItem.title == "Repeat “Set Green Label”")
    model.rateSelectedPhotos(.stars(.two))
    await model.newestChange?.value
    let stars = try #require(model.ratingToConfirm)
    model.ratingToConfirm = nil
    model.confirmRating(stars)
    await model.newestChange?.value
    #expect(model.repeatItem.title == "Repeat “Set 2 Stars”")

    // Adding keywords asks nothing (#890), but a message has the number.
    model.selectItem(ids[0])
    await model.addKeywords("Rome")
    model.selectAllItems(activating: nil)
    model.repeatLastChange()
    await model.newestChange?.value
    #expect(model.keywordsToConfirm == nil)
    #expect(model.keywordNotice?.text.hasPrefix("119 photos and videos got “Rome”") == true)
    #expect(model.keywordNotice?.undoStep != nil)
}

@MainActor
@Test func theMessagesAreThoseOfTheChangeItself() async throws {
    let (model, _) = try await makeModel()
    model.seePhotos()
    try model.select(["beach.jpg"])
    await model.addKeywords("Rome")
    try await model.repeatFor("harbor.jpg", "notes.xyz")
    #expect(model.keywordNotice?.text
        == "1 photo or video got “Rome”. 1 file was left out, because chidori can't show it.")
    try await model.repeatFor()
    #expect(model.keywordError == .nothingSelected)
    try model.select(["beach.jpg"])
    await model.setSelectedItemLabel(.red)
    try await model.repeatFor()
    #expect(model.labelError == .nothingSelected)
}

@MainActor
@Test func ifTheCatalogCannotBeReadIReadWhatWasNotAdded() async throws {
    let (model, probe) = try await makeModel()
    try model.select(["beach.jpg"])
    await model.addKeywords("Boats")
    probe.setTreeFails(true)
    try await model.repeatFor("harbor.jpg")
    #expect(model.keywordError == .notAdded(["Boats"], .failed))
    #expect(model.failedChangeCount == 1, "a ⌘Z pressed together with it undoes nothing")
    probe.setTreeFails(false)
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [[]])
}

// MARK: - As quickly as I like

@MainActor
@Test func whatIsStillBeingLookedUpIsRepeated() async throws {
    let (model, probe) = try await makeModel()
    try model.select(["beach.jpg"])
    await model.setSelectedItemLabel(.red)
    let gate = AppTestGate()
    defer { gate.open() }
    probe.blockNextTreeRead(with: gate)
    model.keywordEntry.text = "Boats, Ferry"
    model.takeKeywordText()
    // Nobody knows yet what it means, but the key works.
    #expect(model.repeatItem == ("Repeat", true))
    try model.select(["harbor.jpg"])
    model.repeatLastChange()
    // What comes next doesn't change that, nor do the photos that I select.
    await selectAndLabel(model)
    gate.open()
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: ["harbor.jpg", "forest.jpg"]) == [["Boats", "Ferry"], ["Family"]])
    #expect(model.repeatItem.title == "Repeat “Set Green Label”")
}

/// Without waiting for the label, which waits for the changes before.
@MainActor
private func selectAndLabel(_ model: AppModel) async {
    try? model.select(["forest.jpg"])
    Task.immediate { await model.chooseSelectedItemLabel(.green) }
}

@MainActor
@Test func aNameThatHasToBeAskedAboutRepeatsNothing() async throws {
    let (model, _) = try await makeModel()
    try model.createKeywords("Rome")
    try model.select(["beach.jpg"])
    await model.setSelectedItemLabel(.red)
    let before = try model.savedKeywords(of: ["beach.jpg"])
    model.keywordEntry.text = "Rome"
    model.takeKeywordText()
    model.repeatLastChange()
    await model.newestChange?.value
    #expect(model.keywordError == .nothingToRepeat)
    #expect(try model.savedKeywords(of: ["beach.jpg"]) == before)
    #expect(model.repeatItem.title == "Repeat “Set Red Label”")
}

/// Two texts in a row that come to nothing leave what was before both.
@MainActor
@Test func severalThatComeToNothingLeaveTheChangeBefore() {
    let last = LastChange()
    last.note(.red)
    let first = last.startAdding()
    let second = last.startAdding()
    #expect(last.name(in: nil, labels: .colors) == "")
    first.end()
    #expect(last.name(in: nil, labels: .colors) == "")
    second.end()
    #expect(last.name(in: nil, labels: .colors) == "Set Red Label")
}

/// A label that came later counts, whenever it is known what the text meant.
@MainActor
@Test func whatIAskedForLastCountsAndNotWhatEndedLast() {
    let last = LastChange()
    let added = last.startAdding()
    last.note(.stars(.two))
    added.set([.existing(1)], in: nil)
    #expect(last.name(in: nil, labels: .colors) == "Set 2 Stars")
}

/// Others can be selected while the menu is open, such as by a check.
@MainActor
@Test func chosenInTheMenuItIsForThePhotosFromWhenThatOpened() async throws {
    let (model, _) = try await makeModel()
    try model.select(["beach.jpg"])
    await model.setSelectedItemLabel(.purple)
    try model.select(["harbor.jpg"])
    model.menuDidOpen()
    try model.select(["forest.jpg"])
    let before = model.selectedItem?.colorLabel
    let menu = NSHostingMenu(rootView: RepeatMenuItem(model: model))
    menu.update()
    let item = try #require(menu.items.first)
    try #require(item.isEnabled)
    #expect(NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item))
    await model.newestChange?.value
    #expect(model.labelError == .itemMoved)
    #expect(model.selectedItem?.colorLabel == before && before != .purple)
    // Now it opens for the forest.
    model.menuDidOpen()
    #expect(NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item))
    await model.newestChange?.value
    #expect(model.selectedItem?.colorLabel == .purple)
}

/// A text that I typed before can turn out to add nothing while the menu is open.
@MainActor
@Test func chosenInTheMenuItDoesNoOlderChange() async throws {
    let (model, probe) = try await makeModel()
    try model.createKeywords("Rome")
    try model.select(["beach.jpg"])
    await model.setSelectedItemLabel(.red)
    let gate = AppTestGate()
    defer { gate.open() }
    probe.blockNextTreeRead(with: gate)
    model.keywordEntry.text = "Rome"
    model.takeKeywordText()
    try model.select(["harbor.jpg"])
    let before = model.selectedItem?.colorLabel
    try #require(before != .red)
    model.menuDidOpen()
    let menu = NSHostingMenu(rootView: RepeatMenuItem(model: model))
    menu.update()
    let item = try #require(menu.items.first)
    try #require(item.isEnabled && item.title == "Repeat")
    gate.open()
    await model.newestChange?.value
    try #require(model.repeatItem.title == "Repeat “Set Red Label”")
    #expect(NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item))
    await model.newestChange?.value
    #expect(model.selectedItem?.colorLabel == before)
    #expect(model.keywordError == .nothingToRepeat)
}

@MainActor
@Test func chosenInTheMenuItDoesNoNewerChange() async throws {
    let (model, _) = try await makeModel()
    try model.select(["beach.jpg"])
    await model.setSelectedItemLabel(.purple)
    try model.select(["harbor.jpg"])
    model.menuDidOpen()
    let menu = NSHostingMenu(rootView: RepeatMenuItem(model: model))
    menu.update()
    let item = try #require(menu.items.first)
    try #require(item.isEnabled && item.title == "Repeat “Set Purple Label”")
    await model.rate(.stars(.two))
    #expect(NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item))
    await model.newestChange?.value
    #expect(model.selectedItem?.colorLabel == .purple)
    #expect(model.repeatItem.title == "Repeat “Set Purple Label”")
}

// MARK: - The key

extension WindowTests {
    @Test func theKeyRepeatsForThePhotosThatAreSelected() async throws {
        let (model, _) = try await makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try await app.select("beach.jpg")
        await model.setSelectedItemLabel(.red)
        // A menu that I closed again has nothing to do with the key.
        model.menuDidOpen()
        await model.addKeywords("Boats")
        try await app.select("harbor.jpg")
        app.window.makeFirstResponder(try app.grid())
        try app.pressAnywhere("y", .command, isRepeat: true)
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [[]], "only the first press counts")
        try app.pressAnywhere("y", .command)
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Boats"]])

        try await app.select("forest.jpg")
        model.openLoupe()
        await app.settle()
        try app.pressAnywhere("y", .command)
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: ["forest.jpg"]) == [["Boats", "Family"]])
    }

    @Test func theKeyDoesNothingWhileITypeOrElsewhere() async throws {
        let (model, _) = try await makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try await app.select("beach.jpg")
        await model.addKeywords("Boats")
        try await app.select("harbor.jpg")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        app.window.contentView?.addSubview(field)
        app.window.makeFirstResponder(field)
        try app.pressAnywhere("y", .command)
        app.window.makeFirstResponder(try app.grid())
        let other = PretendWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: .titled, backing: .buffered,
            defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        try app.pressAnywhere("y", .command, in: other)
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [[]])
        // Without the window, there is nothing that it could be about.
        model.isWindowClosed = true
        #expect(model.repeatItem == ("Repeat “Add Boats”", false))
    }
}
#endif
