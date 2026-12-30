// Scenarios: features/labeling/keywording-panel.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let names = (0..<12).map { String(format: "%02d.jpg", $0) }

@MainActor
private extension LargeFolder {
    var ids: [Int64] { model.folderContents?.snapshot.itemIDs ?? [] }

    /// How many photos of the folder have each keyword.
    func counts() throws -> [String: Int] {
        let tree = try environment.photoKeywords.all()
        return try environment.photoKeywords.counts(ofSelection: Set(ids)).onAll.reduce(into: [:]) {
            $0[tree.path(of: $1.key).map(\.name.text).joined(separator: " > ")] = $1.value
        }
    }

    /// Puts another photo in the place of one, and lets the catalog notice.
    func replace(_ name: String) async throws {
        fileSystem.setListing(
            names.map { Self.file($0, modifiedAt: $0 == name ? 9_000 : 1_000) }, at: Self.photosPath)
        _ = try await environment.indexer.rescanFolder(photos.id, policy: .folderOpen)
    }

    /// Answers the question before a keyword is removed from many photos, or from some that weren't
    /// seen.
    func confirm() async throws {
        let question = try #require(model.keywordsToConfirm)
        model.keywordsToConfirm = nil
        model.confirmKeywords(question)
        await model.newestChange?.value
    }

    func remove(_ keyword: String) async throws {
        model.changeSelectedKeyword(.remove(try model.keywordID(keyword)))
        await model.newestChange?.value
    }
}

// MARK: - Typing

@MainActor
@Test func aTypedNameMeansTheKeywordThatExists() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg", "sunset.jpg"])
    model.seePhotos()
    await model.addKeywords("rome")
    #expect(try model.savedKeywords(of: ["harbor.jpg", "sunset.jpg", "forest.jpg"])
        == [["Italy > Rome"], ["Family", "Italy > Rome"], ["Family"]])
    #expect(model.keywordEntry.text == "")
    #expect(model.spokenText?.text == "2 photos and videos got “Rome”")
    await model.addKeywords("Rome")
    #expect(model.spokenText?.text == "Note: Nothing changed, because all of them already have “Rome”")
}

@MainActor
@Test func severalAndNestedKeywordsAreAddedAtOnce() async throws {
    let (model, _) = try makeKeywordModel()
    model.seePhotos()
    try model.select(["harbor.jpg"])
    await model.addKeywords("Italy > Pisa, Boats; family")
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Boats", "Family", "Italy > Pisa"]])
    #expect(model.spokenText?.text == "1 photo or video got 3 keywords")
    await model.addKeywords("Pisa, Boats; family")
    #expect(model.spokenText?.text == "Note: Nothing changed, because it already has all 3 keywords")
}

@MainActor
@Test func suggestionsShowWhereAKeywordBelongs() async throws {
    let (model, probe) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    await model.addKeywords("Romance")
    // Another photo, because what this one has isn't offered.
    try model.select(["missing.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    let reads = probe.treeReads
    #expect(!reads.contains(true), "never on the main thread")
    for text in ["r", "ro", "rom"] { model.keywordEntry.text = text }
    #expect(model.keywordSuggestions?.options.map(\.path) == ["Romance", "Italy > Rome"])
    #expect(model.keywordSuggestions?.new.map(\.path) == ["rom"], "Return would create it")
    model.keywordEntry.text = "Italy > ro"
    #expect(model.keywordSuggestions?.options.map(\.path) == ["Italy > Rome"])
    // The last part is the one being typed.
    model.keywordEntry.text = "Spain > Madrid, fam"
    #expect(model.keywordSuggestions?.options.map(\.path) == ["Family"])
    #expect(model.keywordSuggestions?.new.map(\.path) == ["Spain > Madrid", "fam"])
    #expect(probe.treeReads == reads, "typing doesn't ask the catalog")
}

@MainActor
@Test func suggestionsLeaveOutWhatAllOfThePhotosHave() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    await model.readKeywordTree()
    func offered(_ text: String) -> [String]? {
        model.typeKeywords(text)
        return model.keywordSuggestions?.options.map(\.path)
    }
    #expect(offered("fam") == ["Family"], "nobody knows yet what the photos have")
    try model.select(["beach.jpg", "sunset.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    #expect(offered("fam") == [])
    #expect(model.keywordSuggestions?.present == [], "it isn't the whole name")
    #expect(offered("rom") == ["Italy > Rome"], "one of them lacks it")
    #expect(offered("Boats, family") == [])
    #expect(model.keywordSuggestions?.present.map(\.path) == ["Family"])
    #expect(model.keywordSuggestions?.new.map(\.path) == ["Boats"])
    #expect(model.spokenText?.text == "0 suggestions, new keyword. All of them already have “Family”")

    try model.select(["beach.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    #expect(offered("rome") == ["rome"], "a second one at the top is another keyword")
    #expect(model.keywordSuggestions?.present.map(\.path) == ["Italy > Rome"])
    #expect(offered("Italy > Rome") == [])
    #expect(model.keywordSuggestions?.present.map(\.path) == ["Italy > Rome"])
    #expect(model.spokenText?.text == "0 suggestions. Already has “Italy > Rome”")
    // The keyword for Shift-K has nothing to do with these photos.
    model.startChoosingKeyword()
    #expect(offered("family") == ["Family"])
    #expect(model.keywordSuggestions?.present == [])
}

@MainActor
@Test func whatIsLeftOutIsNotCountedAsMissing() async throws {
    let (model, _) = try makeKeywordModel()
    try model.createKeywords((1...10).map { "Trip \($0)" }.joined(separator: ", "))
    try model.select(["harbor.jpg"])
    await model.addKeywords("Trip 1, Trip 2, Trip 3")
    await model.readKeywords(of: model.itemsForKeywords)
    model.keywordEntry.text = "trip"
    #expect(model.keywordSuggestions?.options.map(\.path) == ([10] + Array(4...9)).map { "Trip \($0)" })
    #expect(model.keywordSuggestions?.hiddenCount == 0)
}

@MainActor
@Test func voiceOverSaysWhenTheSuggestionsChange() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    var said: [String?] = []
    for text in ["f", "fa", "family", "familyx", ""] {
        model.typeKeywords(text)
        said.append(model.spokenText?.text)
    }
    #expect(said == [
        "1 suggestion, new keyword", "1 suggestion, new keyword", "1 suggestion", "0 suggestions, new keyword",
        "0 suggestions, new keyword",
    ])
    #expect(model.spokenText?.number == 3, "the same isn't said again")
}

@MainActor
@Test func aSuggestionStandsForTheLastPartOfTheText() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    model.keywordEntry.text = "Boats, ro"
    #expect(model.moveInKeywordOptions(forward: true))
    #expect(model.spokenText?.text == "Italy > Rome, 1 of 1")
    model.takeKeywordText()
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Boats", "Italy > Rome"]])
    #expect(model.keywordEntry.text == "")
}

/// Going up again from the first option leads back to the text as typed.
@MainActor
@Test func theArrowKeysStayWithinTheSuggestions() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    #expect(!model.moveInKeywordOptions(forward: true), "nothing to choose from")
    await model.readKeywords(of: model.itemsForKeywords)
    model.keywordEntry.text = "m"
    let count = try #require(model.keywordSuggestions?.options.count)
    try #require(count == 2)
    var visited: [String?] = []
    for forward in [true, true, true, false, false, false] {
        _ = model.moveInKeywordOptions(forward: forward)
        let text = model.spokenText?.text.components(separatedBy: ", ").last
        visited.append(model.keywordEntry.highlighted == nil ? nil : text)
    }
    #expect(visited == ["1 of 2", "2 of 2", "2 of 2", "1 of 2", nil, nil])
}

/// Another selection can take the row away that the arrow keys chose. The user means that
/// keyword and not the part of its name in the field, which would become a new one.
@MainActor
@Test func returnAddsNothingInPlaceOfASuggestionThatIsGone() async throws {
    let (model, _) = try makeKeywordModel()
    try model.createKeywords("Boats, Bikes")
    let photos = ["beach.jpg", "sunset.jpg"]
    func highlight(_ text: String, _ path: String) async throws {
        try model.select(["harbor.jpg"])
        await model.readKeywords(of: model.itemsForKeywords)
        model.keywordEntry.text = text
        #expect(model.moveInKeywordOptions(forward: true))
        try #require(model.keywordEntry.highlighted?.path == path)
        try model.select(photos)
        await model.readKeywords(of: model.itemsForKeywords)
    }
    func pressReturn() async throws -> String? {
        let before = try model.savedKeywords(of: photos)
        model.takeKeywordText()
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: photos) == before)
        return model.spokenText?.text
    }
    try await highlight("fam", "Family")
    try #require(model.keywordSuggestions?.options == [])
    for _ in 1...2 {
        #expect(try await pressReturn() == "All of them already have “Family”.")
        #expect(model.keywordEntry.text == "fam")
    }

    // Deleted, or no longer as the user chose it.
    try await highlight("boa", "Boats")
    model.askToDeleteKeyword(try model.keywordID("Boats"))
    await model.newestChange?.value
    model.deleteKeyword(try #require(model.keywordList.deletion))
    await model.newestChange?.value
    #expect(try await pressReturn() == "That keyword no longer exists.")
    try await highlight("bik", "Bikes")
    model.startRenamingKeyword(try model.keywordID("Bikes"))
    model.keywordList.newName = "Cycling"
    model.renameKeyword()
    await model.newestChange?.value
    #expect(try await pressReturn() == "The suggestions have changed. Choose again.")
    #expect(model.keywordEntry.text == "bik")

    // The arrow keys start over, and then Return is about the text.
    try await highlight("fam", "Family")
    _ = model.moveInKeywordOptions(forward: true)
    #expect(model.keywordEntry.highlighted == nil)
    model.takeKeywordText()
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: ["beach.jpg"])[0].contains("fam"))
}

/// Escape takes the suggestions away, and the one that the arrow keys chose with them.
@MainActor
@Test func whatIsHiddenIsNotChosen() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    model.keywordEntry.text = "fam"
    _ = model.moveInKeywordOptions(forward: true)
    try #require(model.keywordEntry.highlighted != nil)
    model.keywordEntry.showsSuggestions = false
    #expect(model.keywordEntry.highlighted == nil)
}

/// Until the panel has read the keywords again, it can't know what the photos have.
@MainActor
@Test func afterAChangeThePanelClaimsNothingItHasNotRead() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    model.keywordEntry.text = "fam"
    _ = model.moveInKeywordOptions(forward: true)
    try model.select(["beach.jpg", "sunset.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    let marks = try #require(model.keywordList.marks)
    model.changeSelectedKeyword(.remove(try model.keywordID("Family")))
    await model.newestChange?.value
    #expect(model.keywordList.marks == marks, "the marks of the list don't flicker")
    // The chosen suggestion was gone before, and may be back.
    model.takeKeywordText()
    await model.newestChange?.value
    #expect(model.keywordError == .marksNotRead)
    #expect(try model.savedKeywords(of: ["beach.jpg", "sunset.jpg"]) == [["Italy > Rome"], []])
    model.typeKeywords("Family")
    #expect(model.keywordSuggestions?.present == [])
    #expect(model.spokenText?.text.contains("already") == false)

    await model.readKeywords(of: model.itemsForKeywords)
    #expect(model.keywordSuggestions?.options.map(\.path) == ["Family"])
    await model.addKeywords("Family")
    await model.readKeywords(of: model.itemsForKeywords)
    model.keywordEntry.text = "Family"
    #expect(model.keywordSuggestions?.present.map(\.path) == ["Family"])
}

@MainActor
@Test func longListsSayHowManyAreMissing() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    await model.addKeywords((1...11).map { "Trip \($0)" }.joined(separator: ", "))
    try model.select(["missing.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    model.keywordEntry.text = "trip"
    #expect(model.keywordSuggestions?.options.count == 8)
    #expect(model.keywordSuggestions?.hiddenCount == 3)
}

@MainActor
@Test func theSameNameAtTheTopIsAChoiceOfItsOwn() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    model.keywordEntry.text = "rome"
    let suggestions = try #require(model.keywordSuggestions)
    #expect(suggestions.new.isEmpty, "Return takes the one that exists")
    #expect(suggestions.options.map(KeywordText.spoken) == ["Italy > Rome", "New keyword rome"])
    model.addKeywordText(taking: suggestions.options[1])
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["rome"]])
    // Now there is one at the top.
    await model.readKeywords(of: model.itemsForKeywords)
    model.keywordEntry.text = "Rome"
    #expect(model.keywordSuggestions?.options.contains(where: \.isNew) == false)
}

@MainActor
@Test(arguments: [
    ("Italy >", "A name is missing next to “>”."),
    ("Boats, <Rome", "A keyword can't contain “<”."),
])
func textThatCantBeAKeywordStays(typed: String, problem: String) async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    await model.addKeywords(typed)
    #expect(model.keywordEntry.problem == problem)
    #expect(model.spokenText?.text == problem)
    #expect(model.keywordEntry.text == typed)
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [[]])
    model.keywordEntry.text += " P"
    #expect(model.keywordEntry.problem == nil)
}

@MainActor
@Test func withoutASelectionTheFieldSaysSo() async throws {
    let (model, _) = try makeKeywordModel()
    model.showsRightPanel = true
    model.selectItem(nil)
    await model.addKeywords("Boats")
    #expect(model.keywordEntry.problem == KeywordText.selectFirst)
    #expect(model.keywordEntry.text == "Boats")
    #expect(try model.environment?.photoKeywords.all().suggestions(for: "Boats").isEmpty == true)
}

/// The second one is typed before the first one is saved.
@MainActor
@Test func quicklyTypedKeywordsAreAddedInOrder() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    model.keywordEntry.text = "Italy > Pisa"
    model.takeKeywordText()
    model.keywordEntry.text = "Pisa > Tower"
    model.takeKeywordText()
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Italy > Pisa", "Italy > Pisa > Tower"]])
}

/// The field is empty at once, and gets the text back if the photos can't get it.
@MainActor
@Test func iCanTypeOnBeforeAKeywordIsAdded() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    model.keywordEntry.text = "Boats"
    model.takeKeywordText()
    #expect(model.keywordEntry.text == "")
    model.keywordEntry.text += "Sea"
    model.takeKeywordText()
    model.keywordEntry.text = "Fa"
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Boats", "Sea"]])
    #expect(model.keywordEntry.text == "Fa")
}

@MainActor
@Test(arguments: ["nothing", "I typed on", "I selected another photo"])
func aRefusedTextGoesBackUnlessIWentOn(case: String) async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    model.selectItem(folder.ids[0])
    try await folder.replace("00.jpg")
    model.keywordEntry.text = "Boats"
    model.takeKeywordText()
    if `case`.contains("typed") { model.keywordEntry.text = "Sea" }
    if `case`.contains("selected") { model.selectItem(folder.ids[1]) }
    await model.newestChange?.value
    #expect(try folder.counts().isEmpty)
    // Also if it is in the field again, because I can type over it there.
    #expect(model.keywordError == .notAdded(["Boats"], .itemMoved))
    #expect(model.keywordError?.userMessage.hasPrefix("“Boats” wasn't added. ") == true)
    #expect(model.keywordEntry.text == ["nothing": "Boats", "I typed on": "Sea"][`case`, default: ""])
}

/// Only one of them can be in the field again.
@MainActor
@Test func everyRefusedTextIsNamed() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    model.selectItem(folder.ids[0])
    try await folder.replace("00.jpg")
    for text in ["Boats", "Sea", "Boats"] {
        model.keywordEntry.text = text
        model.takeKeywordText()
    }
    await model.newestChange?.value
    #expect(try folder.counts().isEmpty)
    #expect(model.keywordEntry.text == "Boats")
    #expect(model.keywordError == .notAdded(["Sea", "Boats"], .itemMoved))
    #expect(model.keywordError?.userMessage.hasPrefix("“Sea” and “Boats” weren't added. ") == true)
    // The next Return is about something else.
    model.selectItem(folder.ids[0])
    await model.addKeywords("Boats")
    #expect(model.keywordError == nil)
}

/// The message is still there when the one after it is saved.
@MainActor
@Test func aRefusalSaysNothingAboutTheKeywordAfterIt() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    model.selectItem(folder.ids[0])
    model.toggleItem(folder.ids[1])
    try await folder.replace("00.jpg")
    model.keywordEntry.text = "Boats"
    model.takeKeywordText()
    model.selectItem(folder.ids[1])
    model.keywordEntry.text = "Sea"
    model.takeKeywordText()
    await model.newestChange?.value
    #expect(try folder.counts() == ["Sea": 1])
    #expect(model.keywordEntry.text == "Boats")
    #expect(model.keywordError?.userMessage == """
        “Boats” wasn't added. Some of the photos and videos have moved or changed. \
        Check the selection and try again.
        """)
}

// MARK: - Names that exist in several places

@MainActor
private func makeFoodModel() async throws -> AppModel {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    await model.addKeywords("Italy > Food, France > Food")
    try model.select(["forest.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    return model
}

@MainActor
@Test func iPickForAllAmbiguousNamesBeforeAnythingChanges() async throws {
    let model = try await makeFoodModel()
    await model.addKeywords("Boats, Food > Pizza, Food")
    let questions = try #require(model.keywordQuestions)
    #expect(questions.questions.map(\.typed) == ["Food > Pizza", "Food"])
    #expect(questions.questions.map { $0.options.map(\.path) }
        == Array(repeating: ["Italy > Food", "France > Food"], count: 2))
    #expect(model.keywordEntry.text == "Boats, Food > Pizza, Food")
    // Nothing is chosen yet, so a second Return takes nothing.
    model.takeKeywordText()
    #expect(model.keywordQuestions?.current?.id.part == 1)
    _ = model.moveInKeywordOptions(forward: true)
    _ = model.moveInKeywordOptions(forward: true)
    model.takeKeywordText()
    #expect(model.spokenText?.text == "“Food” exists in several places. Pick one.")
    #expect(try model.savedKeywords(of: ["forest.jpg"]) == [["Family"]])
    _ = model.moveInKeywordOptions(forward: true)
    model.takeKeywordText()
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: ["forest.jpg"])
        == [["Boats", "Family", "France > Food > Pizza", "Italy > Food"]])
    #expect(model.keywordEntry.text == "")
}

@MainActor
@Test func theQuestionEndsWhenOtherPhotosAreSelected() async throws {
    let model = try await makeFoodModel()
    await model.addKeywords("Food")
    let question = try #require(model.keywordQuestions?.current)
    try model.select(["sunset.jpg"])
    #expect(model.keywordQuestions == nil)
    #expect(model.keywordError == .notAdded(["Food"], .notPicked(["Food"])))
    model.pickKeyword(question.options[0], for: question.id)
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: ["forest.jpg", "sunset.jpg"]) == [["Family"], ["Family"]])
    #expect(model.keywordEntry.text == "Food")
}

/// The selection stays the same, but the photo that I see is the only one meant.
@MainActor
@Test func theQuestionEndsWhenIOpenLoupeView() async throws {
    let model = try await makeFoodModel()
    try model.select(["sunset.jpg", "forest.jpg"])
    let selection = model.selection
    await model.addKeywords("Boats, Food")
    try #require(model.keywordQuestions != nil)
    model.openLoupe()
    try #require(model.loupe != nil && model.selection == selection)
    #expect(model.keywordQuestions == nil)
    #expect(model.keywordError == .notAdded(["Boats, Food"], .notPicked(["Food"])))
    #expect(try model.savedKeywords(of: ["sunset.jpg", "forest.jpg"]) == [["Family"], ["Family"]])
}

/// I did nothing then, so the message can't say that I went on.
@MainActor
@Test func theQuestionEndsWhenARefreshDeselectsAPhoto() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let model = browser.model
    let (active, gone) = (try #require(browser.shown.first), try #require(browser.shown.last))
    model.selectItem(active)
    await model.addKeywords("Italy > Food, France > Food")
    model.toggleItem(gone)
    model.chooseItem(active)
    await model.addKeywords("Food")
    try #require(model.keywordQuestions != nil)
    try browser.move(gone, to: browser.day)
    await model.refreshLibrary()
    try #require(model.selection.itemIDs == [active])
    #expect(model.keywordQuestions == nil)
    #expect(model.keywordEntry.text == "Food")
    #expect(model.keywordError?.userMessage == """
        “Food” wasn't added. The question about “Food” wasn't answered. Add it again.
        """)
}

/// The first Return is still looking up the name.
@MainActor
@Test func aNameThatICantBeAskedAboutAnymoreIsNamed() async throws {
    let model = try await makeFoodModel()
    model.keywordEntry.text = "Food > Pizza"
    model.takeKeywordText()
    try model.select(["sunset.jpg"])
    await model.newestChange?.value
    #expect(model.keywordQuestions == nil)
    #expect(model.keywordError == .notAdded(["Food > Pizza"], .notPicked(["Food > Pizza"])))
    // The next thing I do is about something else.
    await model.addKeywords("Boats")
    #expect(model.keywordError == nil)
}

@MainActor
@Test func aQuestionThatIsOpenIsNotReplaced() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    model.selectAllItems(activating: nil)
    await model.addKeywords("Boats, Sea")
    // The same twice, as after pressing Delete twice.
    for name in ["Boats", "Boats"] { try await folder.remove(name) }
    #expect(model.keywordError == nil)
    try await folder.remove("Sea")
    #expect(model.keywordsToConfirm?.title == "Remove “Boats” from 12 photos and videos?")
    #expect(model.keywordError == .notRemoved(["Sea"], .questionWasOpen(["Sea"])))
    try await folder.confirm()
    #expect(try folder.counts() == ["Sea": 12])
    #expect(model.keywordError == .notRemoved(["Sea"], .questionWasOpen(["Sea"])), "I may not have read it yet")
}

// MARK: - Return more than once

/// The text alone would be a new keyword.
@MainActor
@Test func returnAfterARefusalAddsTheSuggestionThatIChose() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    model.selectItem(folder.ids[1])
    await model.addKeywords("Italy > Rome")
    model.selectItem(folder.ids[0])
    await model.readKeywords(of: model.itemsForKeywords)
    try await folder.replace("00.jpg")
    model.keywordEntry.text = "Boats, ro"
    try #require(model.moveInKeywordOptions(forward: true))
    model.takeKeywordText()
    await model.newestChange?.value
    #expect(model.keywordError == .notAdded(["Boats, Italy > Rome"], .itemMoved))
    #expect(model.keywordEntry.text == "Boats, Italy > Rome", "I see what Return adds")
    // Another photo is there now, so I have to choose it first.
    model.selectItem(folder.ids[0])
    model.takeKeywordText()
    await model.newestChange?.value
    #expect(try folder.counts() == ["Boats": 1, "Italy > Rome": 2])
}

@MainActor
@Test func aSecondReturnAddsTheSameSuggestion() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    model.keywordEntry.text = "ro"
    try #require(model.moveInKeywordOptions(forward: true))
    model.takeKeywordText()
    model.takeKeywordText()
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Italy > Rome"]])
    #expect(model.keywordEntry.text == "")
}

/// Its text would mean the Rome in Italy, also when it is back in the field.
@MainActor
@Test func aRefusedNewKeywordIsStillTheNewOne() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    model.selectItem(folder.ids[1])
    await model.addKeywords("Italy > Rome")
    model.selectItem(folder.ids[0])
    await model.readKeywords(of: model.itemsForKeywords)
    try await folder.replace("00.jpg")
    model.keywordEntry.text = "Rome"
    let new = try #require(model.keywordSuggestions?.options.last { $0.isNew })
    model.addKeywordText(taking: new)
    await model.newestChange?.value
    try #require(model.keywordEntry.text == "Rome")
    // Another photo is there now, so I have to choose it first.
    model.selectItem(folder.ids[0])
    model.takeKeywordText()
    await model.newestChange?.value
    #expect(try folder.counts() == ["Rome": 1, "Italy > Rome": 1])
}

/// Its text would mean the Rome in Italy.
@MainActor
@Test func aNewKeywordThatIChoseStaysTheNewOne() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    model.keywordEntry.text = "Rome"
    let new = try #require(model.keywordSuggestions?.options.last)
    try #require(new.isNew)
    model.addKeywordText(taking: new)
    model.takeKeywordText()
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Rome"]])
    // Another text is about that text again.
    model.addKeywordText(taking: new)
    model.keywordEntry.text = "Boats"
    model.takeKeywordText()
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Boats", "Rome"]])
}

// MARK: - Which photos

@MainActor
@Test func whatISelectAfterReturnGetsNothing() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    model.keywordEntry.text = "Boats"
    model.takeKeywordText()
    try model.select(["forest.jpg"])
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: ["harbor.jpg", "forest.jpg"]) == [["Boats"], ["Family"]])
}

@MainActor
@Test func inLoupeViewOnlyThePhotoShownGetsTheKeyword() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg", "sunset.jpg"])
    model.openLoupe()
    await model.addKeywords("Boats")
    #expect(try model.savedKeywords(of: ["harbor.jpg", "sunset.jpg"]) == [["Boats"], ["Family"]])
}

@MainActor
@Test func inLoupeViewAPhotoIHaveNotSeenBeforeGetsTheKeyword() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    folder.model.selectAllItems(activating: folder.ids[5])
    try #require(folder.model.folderContents?.loadedItems[folder.ids[5]] == nil)
    folder.model.openLoupe()
    await folder.model.addKeywords("Boats")
    #expect(folder.model.keywordsToConfirm == nil, "it is a single photo that I see")
    #expect(try folder.environment.photoKeywords.counts(ofSelection: [folder.ids[5]]).onAll.count == 1)
    #expect(try folder.counts() == ["Boats": 1])
}

@MainActor
@Test func photosThatINeverScrolledToGetTheKeyword() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    model.selectAllItems(activating: nil)
    await model.addKeywords("Boats")
    #expect(model.keywordsToConfirm == nil, "a message says it, with Undo")
    #expect(try folder.counts() == ["Boats": 12])
    #expect(folder.items.count == 2, "they aren't loaded because of it")
    #expect(model.keywordEntry.text == "")
}

/// Whatever I do next: the keyword goes to the photos that were selected when I pressed Return.
@MainActor
@Test func selectingAnotherPhotoLeavesTheKeywordToTheManyBefore() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    model.selection = MediaSelection(Set(folder.ids.dropFirst(2)), activeID: folder.ids[2])
    model.keywordEntry.text = "Boats"
    model.takeKeywordText()
    model.selectItem(folder.ids[1])
    await model.newestChange?.value
    #expect(model.keywordError == nil)
    #expect(try folder.ids.map(model.savedKeywords) == [[], []] + Array(repeating: ["Boats"], count: 10))
}

/// The question names a number of photos, so it can't be about others than I see selected.
@MainActor
@Test(arguments: [false, true])
func aQuestionIsOnlyAboutPhotosThatAreStillSelected(isAsked: Bool) async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    model.selectAllItems(activating: nil)
    await model.addKeywords("Boats")
    model.changeSelectedKeyword(.remove(try model.keywordID("Boats")))
    if isAsked {
        await model.newestChange?.value
        try #require(model.keywordsToConfirm != nil)
    }
    model.selectItem(folder.ids[1])
    if isAsked {
        try await folder.confirm()
    } else {
        await model.newestChange?.value
    }
    #expect(model.keywordsToConfirm == nil)
    #expect(try folder.counts() == ["Boats": 12])
    #expect(model.keywordError == .notRemoved(["Boats"], .selectionChanged))
}

/// Loupe view shows one of them, but the question named them all, as for a label.
@MainActor
@Test func openingLoupeViewDoesNotEndTheQuestionBeforeManyPhotos() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    folder.model.selectAllItems(activating: nil)
    await folder.model.addKeywords("Boats")
    try await folder.remove("Boats")
    folder.model.openLoupe()
    try await folder.confirm()
    #expect(try folder.counts().isEmpty)
}

/// Nobody has seen the photo, so only what was read when I selected it can tell.
@MainActor
@Test(arguments: [true, false])
func aPhotoThatWasReplacedSinceISelectedItRefusesTheKeywordForAll(isLoadedLater: Bool) async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    model.selectAllItems(activating: nil)
    _ = await model.photosToChange.details().items
    try await folder.replace("05.jpg")
    if isLoadedLater {
        model.loadItemsIfNeeded(ids: [folder.ids[5]])
        await waitUntil { folder.item(folder.ids[5])?.modifiedAt == 9_000 }
    }
    await model.addKeywords("Boats")
    #expect(model.keywordError == .notAdded(["Boats"], .itemsMoved))
    #expect(model.spokenText?.text == (model.keywordError?.userMessage).map { "Problem: \($0)" })
    #expect(try folder.counts().isEmpty)
    #expect(try folder.environment.photoKeywords.all().keywords.isEmpty)
    #expect(model.keywordEntry.text == "Boats", "I can try again")
    #expect(model.selection.itemIDs == Set(folder.ids).subtracting([folder.ids[5]]))

    model.takeKeywordText()
    await model.newestChange?.value
    #expect(model.keywordError == nil)
    #expect(try folder.counts() == ["Boats": 11])
    #expect(try model.savedKeywords(ofItem: folder.ids[5]).isEmpty)
}

@MainActor
@Test func aPhotoThatIsNotAsISeeItRefusesTheKeyword() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    model.selectItem(folder.ids[0])
    try await folder.replace("00.jpg")
    await model.addKeywords("Boats")
    #expect(model.keywordError == .notAdded(["Boats"], .itemMoved))
    #expect(model.keywordEntry.text == "Boats")
    #expect(try folder.counts().isEmpty)
    #expect(folder.item(folder.ids[0])?.modifiedAt == 9_000, "the window shows it as it is")
    #expect(model.selection.isEmpty)
    model.selectItem(folder.ids[0])
    await model.addKeywords("Boats")
    #expect(try folder.counts() == ["Boats": 1])
}

/// The item follows the photo that took its place, so I never selected what it is now.
@MainActor
@Test func anUnseenItemThatBecameAnotherPhotoIsDeselected() async throws {
    let browser = try await ShuffledBrowser(showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    let active = try #require(browser.shown.first)
    let old = try #require(try browser.ids(in: browser.trip).last {
        $0 != active && model.folderContents?.loadedItems[$0] == nil
    })
    model.selectItem(active)
    model.toggleItem(old)
    _ = await model.photosToChange.details().items
    try browser.save(2, as: browser.item(old).displayName, in: browser.trip)
    try browser.prepareMatch(of: old, showing: 2).match()
    try #require(try browser.item(old).folderID == browser.day.id)

    await model.addKeywords("Boats")
    #expect(model.keywordError == .notAdded(["Boats"], .itemsMoved))
    #expect(model.selection.itemIDs == [active])
    #expect(try browser.environment.photoKeywords.all().keywords.isEmpty)
}

/// What else happened to the selection must not hide that one is another photo now.
@MainActor
@Test(arguments: ["another one left the view", "it was loaded meanwhile", "I press Return during the refusal"])
func anotherPhotoIsDeselectedWhateverElseHappened(case: String) async throws {
    let browser = try await ShuffledBrowser(showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    let active = try #require(browser.shown.first)
    let unseen = try browser.ids(in: browser.trip).filter {
        $0 != active && model.folderContents?.loadedItems[$0] == nil
    }
    let (old, gone) = (try #require(unseen.last), try #require(unseen.first))
    try #require(old != gone)
    model.selectItem(active)
    model.toggleItem(old)
    _ = await model.photosToChange.details().items
    if `case`.contains("left") {
        try browser.move(gone, to: browser.other)
        model.toggleItem(gone)
        _ = await model.photosToChange.details().items
    }
    try browser.save(2, as: browser.item(old).displayName, in: browser.trip)
    try browser.prepareMatch(of: old, showing: 2).match()
    if `case`.contains("loaded") {
        model.loadItemsIfNeeded(ids: [old])
        await waitUntil { model.folderContents?.loadedItems[old]?.folderID == browser.day.id }
    }

    if `case`.contains("during") {
        browser.store.afterNextItemsRead {
            DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    model.keywordEntry.text = "Boats"
                    model.takeKeywordText()
                }
            }
        }
    }
    await model.addKeywords("Boats")
    await model.newestChange?.value
    // The second Return comes too early. In each case, the text is in the field for the next try.
    #expect(model.keywordError == .notAdded(["Boats"], .itemsMoved))
    #expect(model.keywordEntry.text == "Boats")
    #expect(model.selection.itemIDs == [active])
    #expect(try model.savedKeywords(ofItem: old).isEmpty)

    await model.addKeywords("Boats")
    #expect(try model.savedKeywords(ofItem: old).isEmpty)
    #expect(try model.savedKeywords(ofItem: active) == ["Boats"])
}

/// The window doesn't know yet that the photo has left the folder. Nobody knows what it was
/// when I selected it, so it stays without the keyword even if it is back.
@MainActor
@Test(arguments: [false, true])
func aPhotoThatJustLeftTheViewRefusesTheKeyword(isBack: Bool) async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let model = browser.model
    let active = try #require(browser.shown.first)
    let gone = try #require(browser.shown.last { model.folderContents?.loadedItems[$0] == nil })
    try browser.move(gone, to: browser.day)
    model.selectItem(active)
    model.toggleItem(gone)
    _ = await model.photosToChange.details().items
    if isBack {
        try browser.move(gone, to: browser.trip)
    }
    await model.addKeywords("Boats")
    #expect(model.folderContents?.snapshot.itemIDs.contains(gone) == isBack)
    #expect(model.keywordError == .notAdded(["Boats"], .itemsMoved))
    #expect(model.selection.itemIDs == [active])
    #expect(try browser.environment.photoKeywords.all().keywords.isEmpty)
    await model.addKeywords("Boats")
    #expect(try model.savedKeywords(ofItem: active) == ["Boats"])
    #expect(try model.savedKeywords(ofItem: gone).isEmpty)
}

@MainActor
@Test func onlyNewlySelectedPhotosAreRead() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = folder.ids
    let probe = BrowserReadProbe(base: folder.environment.catalogStore)
    model.environment?.catalogStore = probe
    func reads(_ change: () -> Void) async -> [[Int64]] {
        probe.resetItemReads()
        change()
        _ = await model.photosToChange.details().items
        return probe.itemReadIDs.map { $0.sorted() }
    }
    #expect(await reads { model.selectItem(ids[0]) }.isEmpty, "it is loaded")
    #expect(await reads { model.extendSelection(to: ids[5]) } == [Array(ids[2...5])])
    #expect(await reads { model.extendSelection(to: ids[7]) } == [Array(ids[6...7])])
    #expect(await reads { model.extendSelection(to: ids[4]) }.isEmpty)
    // Selected again, it counts as it is then.
    #expect(await reads { model.extendSelection(to: ids[5]) } == [[ids[5]]])
}

@MainActor
@Test func ofTooManySelectedPhotosNoneAreRead() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let probe = BrowserReadProbe(base: folder.environment.catalogStore)
    folder.model.environment?.catalogStore = probe
    for (count, reads) in [(AppModel.labelLimit + 1, false), (AppModel.labelLimit, true)] {
        folder.model.selection = MediaSelection(Set((1...Int64(count)).map { $0 + 1_000_000 }), activeID: 1_000_001)
        _ = await folder.model.photosToChange.details().items
        #expect((probe.itemReadCount > 0) == reads)
    }
}

@MainActor
@Test func detailsThatNobodyNeedsAnymoreAreNotReadToTheEnd() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let probe = BrowserReadProbe(base: folder.environment.catalogStore)
    model.environment?.catalogStore = probe
    let gate = ReadGate()
    probe.afterNextItemsRead { gate.pass() }
    model.selection = MediaSelection(Set((1...50_000).map { $0 + 1_000_000 }), activeID: 1_000_001)
    await waitUntil { gate.didEnter }
    model.selection = MediaSelection()
    gate.release()
    // Another read, which is over later than the next part of that one would begin.
    model.selection = MediaSelection(folder.ids[5])
    _ = await model.photosToChange.details().items
    #expect(probe.readItemIDs.filter { $0 > 1_000_000 }.count == 2_000, "the part that had begun")
}

@MainActor
@Test func addingAsksNothingAndRemovingAsksFrom100PhotosOn() async throws {
    for count in [99, 100] {
        let folder = try await LargeFolder(names: (0..<count).map { "\($0).jpg" })
        defer { folder.remove() }
        folder.model.loadItemsIfNeeded(ids: folder.ids)
        await waitUntil { folder.items.count == count }
        folder.model.selectAllItems(activating: nil)
        await folder.model.addKeywords("Boats, Sea")
        #expect(folder.model.keywordsToConfirm == nil)
        #expect(try folder.counts() == ["Boats": count, "Sea": count])
        try await folder.remove("Sea")
        #expect((folder.model.keywordsToConfirm?.title == "Remove “Sea” from 100 photos and videos?") == (count == 100))
        #expect(try folder.counts() == (count == 100 ? ["Boats": 100, "Sea": 100] : ["Boats": 99]))
    }
}

// MARK: - The message about it

/// I may have forgotten that so many are selected, and the panel doesn't show where they are.
@MainActor
@Test(arguments: [false, true])
func aMessageSaysHowManyGotTheKeywordAndHowManyIDidNotSee(showsPanel: Bool) async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    model.showsRightPanel = showsPanel
    model.seePhotos(Array(folder.ids.prefix(2)))
    model.selectItem(folder.ids[2])
    await model.addKeywords("Boats")
    #expect(model.keywordNotice?.text == (showsPanel ? nil : "1 photo or video got “Boats”. It wasn't in view."))
    model.selectAllItems(activating: nil)
    await model.addKeywords("Boats")
    let text = "11 photos and videos got “Boats”. 9 of them weren't in view"
    #expect(model.keywordNotice?.text == "\(text).")
    #expect(model.keywordNotice?.kind == .done)
    #expect(model.spokenText?.text == text)
    #expect(model.keywordNotice?.undoStep != nil)
    model.selection = MediaSelection(Set(folder.ids.prefix(3)), activeID: folder.ids[0])
    await model.addKeywords("Sea, Sand")
    #expect(model.keywordNotice?.text == "3 photos and videos got 2 keywords. 1 of them wasn't in view.")
    model.selection = MediaSelection(Set(folder.ids.suffix(3)), activeID: folder.ids[11])
    await model.addKeywords("Sea")
    #expect(model.keywordNotice?.text == "3 photos and videos got “Sea”. None of them was in view.")
    // Showing or hiding the panel changes nothing about what it can't say.
    model.toggleRightPanel()
    #expect(model.keywordNotice != nil)
    // Of a few photos in view, the panel says all there is to say.
    model.selection = MediaSelection(Set(folder.ids.prefix(2)), activeID: folder.ids[0])
    model.showsRightPanel = true
    await model.addKeywords("Sun")
    #expect(model.keywordNotice == nil)
}

/// All hundred are in view, but they are many.
@MainActor
@Test func from100PhotosOnAMessageSaysSoAlsoIfISeeThemAll() async throws {
    for count in [99, 100] {
        let folder = try await LargeFolder(names: (0..<count).map { "\($0).jpg" })
        defer { folder.remove() }
        folder.model.showsRightPanel = true
        folder.model.seePhotos()
        folder.model.selectAllItems(activating: nil)
        await folder.model.addKeywords("Boats")
        #expect(folder.model.keywordNotice?.text == (count == 100 ? "100 photos and videos got “Boats”." : nil))
    }
}

/// It came instead of a question, so I must not miss it. A message about photos that I all see is only
/// about the folder that I leave.
@MainActor
@Test(arguments: [false, true], [false, true])
func theMessageAboutManyPhotosStaysUntilTheNextChange(isAboutMany: Bool, opensAnotherFolder: Bool) async throws {
    let folder = try await LargeFolder(names: names, travelNames: ["t.jpg"])
    defer { folder.remove() }
    let model = folder.model
    let ids = folder.ids
    model.seePhotos(isAboutMany ? [ids[0]] : ids)
    model.selection = MediaSelection(Set(ids.prefix(3)), activeID: ids[0])
    await model.addKeywords("Boats")
    let notice = try #require(model.keywordNotice)
    if opensAnotherFolder {
        await model.selectFolder(folder.travel.id)
        try #require(model.folderContents?.folder?.id == folder.travel.id)
    } else {
        await model.refreshLibrary()
    }
    #expect(model.keywordNotice == (isAboutMany ? notice : nil))
    guard isAboutMany else { return }
    model.undoKeywords(in: notice)
    #expect(model.keywordNotice == nil, "at once")
    await model.newestChange?.value
    #expect(try ids.prefix(3).map(model.savedKeywords) == [[], [], []])
}

/// Both mean the same change. The message about ⌘Z stays, because nothing else was changed.
@MainActor
@Test func undoInTheMessageRightAfterCommandZDoesNothing() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    model.selectAllItems(activating: nil)
    await model.addKeywords("Sea")
    await model.addKeywords("Boats")
    let notice = try #require(model.keywordNotice)
    model.takeBack(.undo)
    model.undoKeywords(in: notice)
    #expect(model.keywordNotice == nil)
    await model.newestChange?.value
    #expect(try folder.counts() == ["Sea": 12])
    #expect(model.undoReport?.text == "Undid “Add Keyword” for 12 photos and videos.")
}

/// A photo can have some of them already.
@MainActor
@Test func aMessageNamesNoMoreKeywordsThanThePhotosGot() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    model.seePhotos()
    model.selectItem(folder.ids[0])
    await model.addKeywords("Boats")
    await model.addKeywords("Boats, Sea")
    #expect(model.keywordNotice?.text == "1 photo or video got 1 keyword.")
    model.selection = MediaSelection(Set(folder.ids.prefix(3)), activeID: folder.ids[0])
    await model.addKeywords("Boats, Sea, Sun")
    #expect(model.keywordNotice?.text == "3 photos and videos got up to 3 keywords.")
    #expect(model.spokenText?.text == "3 photos and videos got up to 3 keywords")
}

/// Another change can wait or run when I press the button. ⌘Z would mean that one.
@MainActor
@Test func undoInTheMessageIsAboutThatChangeOnly() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    model.selectAllItems(activating: nil)
    await model.addKeywords("Boats")
    let notice = try #require(model.keywordNotice)
    model.selectItem(folder.ids[0])
    model.keywordEntry.text = "Sea"
    model.takeKeywordText()
    model.undoKeywords(in: notice)
    await model.newestChange?.value
    #expect(try folder.counts() == ["Boats": 12, "Sea": 1])
    #expect(model.undoReport?.text == "Nothing was undone, because something else was changed since then.")
    #expect(model.keywordNotice?.text.contains("“Sea”") == true, "that one can still be undone")

    // Without another one, it does what ⌘Z does.
    model.selectAllItems(activating: nil)
    await model.addKeywords("Sun")
    try #require(try folder.counts()["Sun"] == 12)
    model.undoKeywords(in: try #require(model.keywordNotice))
    await model.newestChange?.value
    #expect(try folder.counts() == ["Boats": 12, "Sea": 1])
    #expect(model.keywordNotice == nil)
    #expect(model.undoMenu == UndoMenu(undo: "Add Keyword", redo: "Add Keyword"))
    await model.takeBack(.redo).value
    #expect(try folder.counts()["Sun"] == 12)
}

extension WindowTests {
    @Test func iUndoWithTheButtonInTheMessage() async throws {
        let (model, _) = try makeKeywordModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        let photos = ["harbor.jpg", "sunset.jpg"]
        try model.select(photos)
        await model.addKeywords("Boats")
        await app.settle()
        let button = "Undo Adding Keywords"
        try #require(try app.buttons().keys.contains(button), "VoiceOver finds it by its name")
        try await app.pressButton(button)
        await model.newestChange?.value
        await app.settle()
        #expect(try model.savedKeywords(of: photos) == [[], ["Family"]])
        #expect(try !app.buttons().keys.contains(button))

        // Another change ends it.
        await model.addKeywords("Boats")
        await app.settle()
        #expect(try app.buttons().keys.contains(button))
        await model.setSelectedItemLabel(.red)
        await app.settle()
        #expect(try !app.buttons().keys.contains(button))
        // Taking a keyword away has its question, and no button.
        model.changeSelectedKeyword(.remove(try model.keywordID("Boats")))
        await model.newestChange?.value
        await app.settle()
        try #require(model.keywordNotice != nil)
        #expect(try !app.buttons().keys.contains(button))
    }
}

@MainActor
@Test func tooManyPhotosForAKeywordAreRefused() async throws {
    let (model, probe) = try makeKeywordModel()
    let ids = (1...Int64(AppModel.labelLimit)).map { $0 + 1_000_000 }
    model.selection = MediaSelection(Set(ids), activeID: 1)
    await model.addKeywords("Boats")
    #expect(model.keywordError == .tooManyItems(100_001))
    #expect(model.keywordEntry.text == "Boats")
    await model.readKeywords(of: model.itemsForKeywords)
    #expect(probe.readCount == 0, "a read of millions would hold up the next selection")
    #expect(model.keywordTree != nil)
}

@MainActor
@Test func aPhotoWithAKeywordGetsAFingerprint() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    folder.model.selectItem(folder.ids[0])
    await folder.model.addKeywords("Boats")
    try #require(try folder.counts() == ["Boats": 1])
    func hasFingerprint(_ index: Int) -> Bool {
        (try? folder.environment.catalogStore.mediaItems(ids: [folder.ids[index]]).first)??.contentFingerprint != nil
    }
    await waitUntil { hasFingerprint(0) }
    #expect(hasFingerprint(0) && !hasFingerprint(1))
}

// MARK: - In the window

extension WindowTests {
    @Test func iAddKeywordsWithoutTheMouse() async throws {
        let (model, _) = try makeKeywordModel()
        model.expandsKeywording = false
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try await app.select("harbor.jpg")
        app.window.makeFirstResponder(try app.grid())
        try app.pressAnywhere("k", .command)
        try #require(model.showsRightPanel && model.expandsKeywording)
        await waitUntil { app.isInKeywordField }
        await waitUntil { model.shownKeywords != nil }

        for letter in "rome" { try app.pressAnywhere(String(letter)) }
        #expect(model.keywordEntry.text == "rome")
        await waitUntil { (try? app.panelTexts().contains("Italy > Rome")) == true }
        try await app.press(.returnKey)
        await waitUntil { (try? app.panelTexts().contains("Italy > Rome")) == true && model.keywordEntry.text == "" }
        #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Italy > Rome"]])
        #expect(app.isInKeywordField && app.keywordField?.stringValue == "")

        // The next one, with the arrow keys.
        for letter in "fam" { try app.pressAnywhere(String(letter)) }
        try await app.press(.down)
        #expect(model.keywordEntry.highlighted != nil)
        try await app.press(.returnKey)
        await waitUntil { model.shownKeywords?.entries?.count == 2 }
        #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Family", "Italy > Rome"]])
        #expect(app.isInKeywordField)
        try await app.press(.escape)
        #expect(app.window.firstResponder === (try app.grid()))
    }

    /// A message can be dismissed with Escape too, but not while I type.
    @Test func escapeLeavesTheFieldFirst() async throws {
        let (model, _) = try makeKeywordModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        model.goToKeywordField()
        try #require(model.showsRightPanel)
        await waitUntil { app.isInKeywordField }
        model.sortError = .notChanged(.sorting)
        await app.settle()
        let escape = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: app.window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        app.window.sendEvent(escape)
        #expect(app.window.firstResponder === (try app.grid()))
        #expect(model.sortError == .notChanged(.sorting))
    }

    @Test func theKeyForTheFieldWorksWhileITypeButNotInOtherWindows() async throws {
        let (model, _) = try makeKeywordModel()
        model.showsRightPanel = true
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        app.window.makeFirstResponder(try app.grid())
        let other = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        try app.pressAnywhere("k", .command, in: other)
        await app.settle()
        #expect(!app.isInKeywordField)
        let text = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        app.window.contentView?.addSubview(text)
        try #require(app.window.makeFirstResponder(text))
        try app.pressAnywhere("k", .command)
        #expect(app.isInKeywordField)
    }

    @Test func lettersBelongToTheTextWhileIType() async throws {
        let (model, _) = try makeKeywordModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try await app.select("harbor.jpg")
        model.goToKeywordField()
        try #require(model.showsRightPanel)
        await waitUntil { app.isInKeywordField }
        let selection = model.selection
        for letter in "gez/5" { try app.pressAnywhere(String(letter)) }
        #expect(model.keywordEntry.text == "gez/5")
        #expect(model.loupe == nil && model.selection == selection)
    }

    /// As fast as it goes: SwiftUI doesn't get to show the empty field in between.
    @Test func lettersRightAfterReturnAreANewText() async throws {
        let (model, _) = try makeKeywordModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try await app.select("harbor.jpg")
        model.goToKeywordField()
        try #require(model.showsRightPanel)
        await waitUntil { app.isInKeywordField }
        for letter in "Boats\rSea\r" { try app.pressAnywhere(String(letter)) }
        #expect(model.keywordEntry.text == "")
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Boats", "Sea"]])
    }

    /// The refused text is selected in the field, so the next letter replaces it.
    @Test func aRefusedTextThatITypeOverIsStillNamed() async throws {
        let folder = try await LargeFolder(names: names)
        defer { folder.remove() }
        let model = folder.model
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        model.selectItem(folder.ids[0])
        await app.settle()
        model.goToKeywordField()
        try #require(model.showsRightPanel)
        await waitUntil { app.isInKeywordField }
        try await folder.replace("00.jpg")
        for letter in "Boats\r" { try app.pressAnywhere(String(letter)) }
        await model.newestChange?.value
        await waitUntil { app.keywordField?.stringValue == "Boats" }
        await app.settle()
        for letter in "Sea" { try app.pressAnywhere(String(letter)) }
        try #require(model.keywordEntry.text == "Sea")
        #expect(model.keywordError?.userMessage.contains("“Boats” wasn't added") == true)
        // Another photo is there now, so I have to choose it first.
        model.selectItem(folder.ids[0])
        try app.pressAnywhere("\r")
        await model.newestChange?.value
        #expect(try folder.counts() == ["Sea": 1])
    }

    @Test func voiceOverFindsWhatThePanelOffers() async throws {
        let model = try await makeFoodModel()
        model.showsRightPanel = true
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        func shows(_ texts: Set<String>) async throws {
            await waitUntil { (try? app.panelTexts().isSuperset(of: texts)) == true }
            #expect(try app.panelTexts().isSuperset(of: texts))
        }
        try #require(app.keywordField != nil)
        model.keywordEntry.text = "Boats, foo"
        try await shows(["Add Keywords", "New keyword Boats", "New keyword foo", "Italy > Food", "France > Food"])
        await model.addKeywords("Food")
        try await shows([KeywordText.question("Food"), "Italy > Food", "Cancel Picking Keywords"])
        // With the mouse or VoiceOver.
        let button = try #require(app.panelElements().first {
            $0.value(forKey: "accessibilityLabel") as? String == "France > Food"
        })
        _ = button.perform(Selector(("accessibilityPerformPress")))
        await waitUntil { model.keywordQuestions == nil }
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: ["forest.jpg"]) == [["Family", "France > Food"]])
        #expect(app.isInKeywordField)
        await model.addKeywords("Italy >")
        try await shows(["A name is missing next to “>”."])
        model.keywordError = .itemsMoved
        await app.settle()
        #expect(try app.buttons()["Dismiss Keyword Message"] != nil)
    }

    @Test func tooManyPhotosAreSaidInThePanel() async throws {
        let (model, _) = try makeKeywordModel()
        model.showsRightPanel = true
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try #require(app.keywordField != nil)
        model.selection = MediaSelection(Set(1...Int64(AppModel.labelLimit + 1)), activeID: 1)
        await waitUntil { (try? app.panelTexts().contains(KeywordText.tooMany)) == true }
        #expect(try app.panelTexts().contains(KeywordText.tooMany))
    }
}
#endif
