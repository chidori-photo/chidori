// Scenarios: features/labeling/change-the-others.feature. Which photos the button reaches, whatever happens
// before it is pressed, is also in OnlyChosenPhotosChangeTests.
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

// MARK: - What the message says

private let then = SeenPhotos.Moment(goneOn: 3, filters: 1)

private func photos(
    _ chosen: Int64, left: Int64, unread: Set<Int64> = [], now: SeenPhotos.Moment = then, hasUnclear: Bool = false
) -> RefusedPhotos? {
    RefusedPhotos(
        chosen: Set(0..<chosen), at: then, unread: unread, selected: Set(0..<left), now: now, hasUnclear: hasUnclear)
}

@Test func theMessageHasTheNumberOfPhotos() throws {
    #expect(photos(60, left: 57)?.text == "3 of 60 photos changed on the NAS and are no longer selected.")
    #expect(photos(60, left: 59)?.text == "1 of 60 photos changed on the NAS and is no longer selected.")
    #expect(photos(6_000, left: 1_000)?.text
        == "\(5_000.formatted()) of \(6_000.formatted()) photos changed on the NAS and are no longer selected.")
    #expect(photos(60, left: 0)?.text == "All 60 photos changed on the NAS and are no longer selected.")
    #expect(photos(2, left: 0)?.text == "Both photos changed on the NAS and are no longer selected.")
}

@Test func photosThatCouldNotBeReadAreNotSaidToHaveChanged() {
    #expect(photos(60, left: 57, unread: [57, 58, 59])?.text == "3 of 60 photos couldn't be read and are no longer selected.")
    #expect(photos(60, left: 59, unread: [59])?.text == "1 of 60 photos couldn't be read and is no longer selected.")
    // One that is still selected isn't one of the three.
    #expect(photos(60, left: 57, unread: [1, 57])?.text
        == "3 of 60 photos changed on the NAS or couldn't be read, and are no longer selected.")
    #expect(photos(60, left: 57, unread: [1])?.text == "3 of 60 photos changed on the NAS and are no longer selected.")
}

@Test func thereIsNoNumberIfNobodyCanTellIt() {
    #expect(photos(1, left: 0) == nil, "a single one")
    #expect(photos(60, left: 60) == nil, "all are still selected")
    #expect(photos(60, left: 57, hasUnclear: true) == nil)
    #expect(photos(60, left: 57, now: .init(goneOn: 4, filters: 1)) == nil)
    #expect(photos(60, left: 57, now: .init(goneOn: 3, filters: 2)) == nil)
    #expect(RefusedPhotos(
        chosen: [1, 2, 3], at: then, unread: [], selected: [1, 9], now: then, hasUnclear: false) == nil)
}

@Test func theOthersCountOnlyAsLongAsNobodyGoesOn() throws {
    let left = try #require(photos(60, left: 57))
    #expect(left.areStillThere(among: Set(0..<57), at: then))
    #expect(!left.areStillThere(among: Set(0..<56), at: then))
    #expect(!left.areStillThere(among: Set(0..<58), at: then))
    #expect(!left.areStillThere(among: Set(0..<57), at: .init(goneOn: 4, filters: 1)))
    #expect(!left.areStillThere(among: Set(0..<57), at: .init(goneOn: 3, filters: 2)))
    let none = try #require(photos(60, left: 0))
    #expect(!none.areStillThere(among: [], at: then))
}

@Test(arguments: [
    (.label(.red), "None got the red label.", "Label the Other 57"),
    (.label(nil), "No color label was removed.", "Remove Label from the Other 57"),
    (.rating(.stars(.one)), "None got 1 star.", "Rate the Other 57"),
    (.rating(.stars(.three)), "None got 3 stars.", "Rate the Other 57"),
    (.rating(.rejected), "None was rejected.", "Reject the Other 57"),
    (.rating(.unrated), "No rating was removed.", "Remove Rating from the Other 57"),
] as [(RefusedChange.Change, String, String)])
func theMessageAndTheButtonNameTheChange(change: RefusedChange.Change, text: String, button: String) throws {
    let refused = RefusedChange(change: change, photos: try #require(photos(60, left: 57)))
    #expect(refused.text(.colors) == "3 of 60 photos changed on the NAS and are no longer selected. \(text)")
    #expect(refused.button == button)
}

@Test func theButtonNeedsNoNumberForOne() throws {
    #expect(RefusedChange(change: .label(.red), photos: try #require(photos(60, left: 1))).button == "Label the Other One")
}

@Test func aNameOfMyOwnForALabelIsInTheMessage() throws {
    let names = try LabelNames().naming(.red, LabelName("To print"))
    let refused = RefusedChange(change: .label(.red), photos: try #require(photos(60, left: 57)))
    #expect(refused.text(.init(names: names)).hasSuffix("None got the label “To print”."))
}

// MARK: - Going on with the others

/// What I can change about the selected photos.
private enum MyChange: CaseIterable {
    case label, noLabel, stars, reject, noRating, addKeyword, removeKeyword

    var takesAway: Bool { [.noLabel, .noRating, .removeKeyword].contains(self) }

    @MainActor
    func make(in model: AppModel) async throws {
        switch self {
        case .label: await model.setSelectedItemLabel(.red)
        case .noLabel: await model.setSelectedItemLabel(nil)
        case .stars: model.rateSelectedPhotos(.stars(.three))
        case .reject: model.rateSelectedPhotos(.rejected)
        case .noRating: model.rateSelectedPhotos(.unrated)
        case .addKeyword: await model.addKeywords("Rome")
        case .removeKeyword: model.changeSelectedKeyword(.remove(try model.keywordID("Boats")))
        }
        await model.newestChange?.value
    }

    var button: String {
        switch self {
        case .label: "Label the Other 4"
        case .noLabel: "Remove Label from the Other 4"
        case .stars: "Rate the Other 4"
        case .reject: "Reject the Other 4"
        case .noRating: "Remove Rating from the Other 4"
        case .addKeyword: "Add to the Other 4"
        case .removeKeyword: "Remove from the Other 4"
        }
    }

    var text: String {
        let photos = "2 of 6 photos changed on the NAS and are no longer selected."
        return switch self {
        case .label: "\(photos) None got the red label."
        case .noLabel: "\(photos) No color label was removed."
        case .stars: "\(photos) None got 3 stars."
        case .reject: "\(photos) None was rejected."
        case .noRating: "\(photos) No rating was removed."
        case .addKeyword: "“Rome” wasn't added. \(photos)"
        case .removeKeyword: "“Boats” wasn't removed. \(photos)"
        }
    }

    /// What a photo has after the change that had the blue label, two stars and Boats, or nothing.
    var result: String {
        switch self {
        case .label: "red No rating, []"
        case .noLabel: "none 2 stars, [\"Boats\"]"
        case .stars: "none 3 stars, []"
        case .reject: "none Rejected, []"
        case .noRating: "blue No rating, [\"Boats\"]"
        case .addKeyword: "none No rating, [\"Rome\"]"
        case .removeKeyword: "blue 2 stars, []"
        }
    }
}

/// The folder Trip, with its first 6 photos selected. Two of them are others by now, which the window doesn't
/// know yet.
@MainActor
private final class SixPhotos {
    let browser: ShuffledBrowser
    /// The 4 that haven't changed.
    let others: [Int64]
    let changed: [Int64]
    var model: AppModel { browser.model }

    /// - Parameter haveMarks: Whether the 4 have the blue label, two stars and Boats. The other two have
    ///   nothing. Otherwise, their items would stand for the photos that I saw (decision 0017, section 8).
    init(haveMarks: Bool = false) async throws {
        browser = try await ShuffledBrowser(order: .filename)
        let (browser, model) = (browser, browser.model)
        let trip = browser.shown
        changed = [trip[1], trip[4]]
        others = [trip[0], trip[2], trip[3], trip[5]]
        // Boats exists in any case.
        let owners = try (haveMarks ? others : [trip[11]]).map(browser.item)
        _ = try browser.writer.setMediaItemColorLabels(owners, label: .blue)
        _ = try browser.writer.setMediaItemRatings(owners, rating: .stars(.two))
        _ = try browser.writer.addKeywords(
            KeywordPath.list(in: "Boats").map { .new($0, inside: nil) }, to: owners)
        await model.refreshLibrary()
        model.loadItemsIfNeeded(ids: trip)
        await waitUntil { model.queuedItemLoadIDs.isEmpty && model.pendingItemLoads.isEmpty }
        await model.readKeywordTree()
        model.seePhotos()
        model.selectItem(trip[0])
        model.extendSelection(to: trip[5])
        try replace(changed)
    }

    private var nextFile: Int64 = 70
    func replace(_ ids: [Int64]) throws {
        for id in ids {
            try browser.saveAnotherFile(nextFile, inPlaceOf: id)
            nextFile += 1
        }
    }

    var refused: RefusedChange? { model.refusedChanges.label ?? model.refusedChanges.rating ?? model.refusedChanges.keywords }
    var texts: [String] {
        [model.labelErrorText, model.ratingErrorText, model.keywordErrorText].compactMap(\.self)
    }
    var hasButton: Bool { refused.map(model.offers) == true }

    /// Presses the button in a moment.
    func press() async throws {
        model.changeOthers(try #require(refused), for: model.photosNow)
        await model.newestChange?.value
    }

    func marks(_ ids: [Int64]) throws -> [String] {
        try ids.map { id in
            let item = try browser.item(id)
            return "\(item.colorLabel.map { "\($0)" } ?? "none") \(RatingText.name(for: item.rating)), \(try model.savedKeywords(ofItem: id))"
        }
    }

    /// Those of the folder that have a label other than blue, which one has from the beginning.
    func labeled() throws -> [Int64] {
        try browser.ids(in: browser.trip).filter { ![nil, .blue].contains(try browser.item($0).colorLabel) }
    }
}

@MainActor
@Test(arguments: MyChange.allCases, [false, true])
private func theButtonMakesTheChangeForTheOthers(change: MyChange, isInLoupe: Bool) async throws {
    let scene = try await SixPhotos(haveMarks: change.takesAway)
    defer { scene.browser.remove() }
    let model = scene.model
    if isInLoupe { model.openLoupe() }
    let all = try scene.browser.ids(in: scene.browser.trip)
    let before = try scene.marks(all)
    try await change.make(in: model)
    #expect(try scene.marks(all) == before, "it reaches none of them")
    #expect(model.selection.itemIDs == Set(scene.others))
    #expect(scene.texts == [change.text])
    #expect(scene.refused?.button == change.button && scene.hasButton)

    try await scene.press()
    #expect(try scene.marks(scene.others) == Array(repeating: change.result, count: 4))
    let untouched = all.filter { !scene.others.contains($0) }
    #expect(try scene.marks(untouched) == untouched.map { before[try #require(all.firstIndex(of: $0))] })
    #expect(scene.texts == [] && model.selection.itemIDs == Set(scene.others))

    await model.takeBack(.undo).value
    #expect(try scene.marks(all) == before, "it is one step")
}

/// VoiceOver says the same as the message.
@MainActor
@Test func whatVoiceOverSaysHasTheNumbersToo() async throws {
    for change in [MyChange.reject, .addKeyword] {
        let scene = try await SixPhotos()
        defer { scene.browser.remove() }
        try await change.make(in: scene.model)
        #expect(scene.model.spokenText?.text == "Problem: \(change.text)")
    }
}

// MARK: - The button is only for the photos in front of me

private enum GoingOn: CaseIterable {
    case anotherPhoto, sameAgain, filter, filterAndBack, order, subfolders, folderAndBack, oneMoreIsGone

    @MainActor
    func happen(_ scene: SixPhotos) async throws {
        let (model, browser) = (scene.model, scene.browser)
        switch self {
        case .anotherPhoto: model.toggleItem(browser.shown[8])
        case .sameAgain:
            model.toggleItem(scene.others[2])
            model.toggleItem(scene.others[2])
        case .filter: await model.filter(labels: [nil])
        case .filterAndBack:
            await model.filter(labels: [nil])
            await model.filter()
        case .order: await model.setFolderSortOrder(.random)
        case .subfolders: await model.setShowsSubfolders(true)
        case .folderAndBack:
            await model.selectFolder(browser.other.id)
            await model.selectFolder(browser.trip.id)
            model.selection = MediaSelection(Set(scene.others), activeID: scene.others[0])
        case .oneMoreIsGone: model.deselectItems([scene.others[2]])
        }
    }

    var isSameSelection: Bool { ![.anotherPhoto, .oneMoreIsGone].contains(self) }
}

@MainActor
@Test(arguments: GoingOn.allCases, [MyChange.label, .stars, .addKeyword])
private func theButtonIsGoneOnceIGoOn(event: GoingOn, change: MyChange) async throws {
    let scene = try await SixPhotos()
    defer { scene.browser.remove() }
    let model = scene.model
    try await change.make(in: model)
    let refused = try #require(scene.refused)
    try #require(model.offers(refused))
    try await event.happen(scene)
    try #require((model.selection.itemIDs == Set(scene.others)) == event.isSameSelection)
    #expect(!model.offers(refused))
    #expect(scene.texts == (event == .folderAndBack ? [] : [change.text]))

    // The press had begun, or the window hasn't drawn that yet.
    let all = try scene.browser.ids(in: scene.browser.trip)
    let before = try scene.marks(all)
    model.changeOthers(refused, for: model.photosNow)
    await model.newestChange?.value
    #expect(try scene.marks(all) == before)
    #expect(scene.texts.count == 1 && scene.texts != [change.text], "I read that nothing changed")
    #expect(!scene.hasButton)
}

private enum Looking: CaseIterable {
    case anotherOfThem, loupe, nextInLoupe, newPhoto, otherChange

    @MainActor
    func happen(_ scene: SixPhotos) async throws {
        let (model, browser) = (scene.model, scene.browser)
        switch self {
        // As a click on it in the grid.
        case .anotherOfThem:
            model.chooseItem(scene.others[1])
            try #require(model.selection.activeID == scene.others[1])
        case .loupe: model.openLoupe()
        case .nextInLoupe:
            model.openLoupe()
            model.stepToPhoto(forward: true)
            try #require(model.selection.activeID == scene.others[1])
        case .newPhoto:
            try browser.save(90, as: "t00 new.jpg", in: browser.trip)
            _ = await model.loadLibrary(using: browser.environment, refreshing: .everything)
            try #require(browser.shown.count == 13)
        case .otherChange:
            model.rateSelectedPhotos(.stars(.two))
            await model.newestChange?.value
        }
    }
}

@MainActor
@Test(arguments: Looking.allCases)
private func theButtonStaysWhileIOnlyLook(event: Looking) async throws {
    let scene = try await SixPhotos()
    defer { scene.browser.remove() }
    try await MyChange.label.make(in: scene.model)
    try await event.happen(scene)
    #expect(scene.hasButton)
    try await scene.press()
    #expect(Set(try scene.labeled()) == Set(scene.others))
}

/// Each time, none of them gets it, and the numbers are about those that the button was for.
@MainActor
@Test(arguments: [MyChange.label, .reject, .addKeyword])
private func ifOneMoreHasChangedTheButtonIsRefusedInTheSameWay(change: MyChange) async throws {
    let scene = try await SixPhotos()
    defer { scene.browser.remove() }
    try await change.make(in: scene.model)
    try scene.replace([scene.others[3]])
    let before = try scene.marks(scene.others)
    try await scene.press()
    #expect(try scene.marks(scene.others) == before)
    #expect(scene.texts.count == 1)
    #expect(scene.texts[0].contains("1 of 4 photos changed on the NAS and is no longer selected."))
    #expect(scene.refused?.button == change.button.replacing("4", with: "3") && scene.hasButton)
    try await scene.press()
    #expect(try scene.marks(Array(scene.others[..<3])) == Array(repeating: change.result, count: 3))
    #expect(try scene.marks([scene.others[3]]) == ["none No rating, []"])
    #expect(scene.texts == [])
}

// MARK: - When there is no button

@MainActor
@Test func withASinglePhotoThereIsNoButton() async throws {
    let scene = try await SixPhotos()
    defer { scene.browser.remove() }
    scene.model.selectItem(scene.changed[0])
    for change in [MyChange.label, .stars, .addKeyword] {
        try scene.replace([scene.changed[0]])
        scene.model.selection = MediaSelection(scene.changed[0])
        try await change.make(in: scene.model)
        #expect(scene.refused == nil)
    }
    #expect(scene.model.labelErrorText == AppModel.LabelActionError.itemMoved.userMessage)
    #expect(scene.model.ratingErrorText == RatingActionError.itemMoved.userMessage)
    #expect(scene.model.keywordErrorText == KeywordActionError.notAdded(["Rome"], .itemMoved).userMessage)
}

@MainActor
@Test func ifAllHaveChangedThereIsNoButton() async throws {
    let scene = try await SixPhotos()
    defer { scene.browser.remove() }
    try scene.replace(scene.others)
    try await MyChange.label.make(in: scene.model)
    #expect(scene.model.selection.isEmpty)
    #expect(scene.texts == ["All 6 photos changed on the NAS and are no longer selected. None got the red label."])
    #expect(scene.refused != nil && !scene.hasButton)
}

/// It stays selected until chidori has checked its folder, so nobody knows yet how many there are.
@MainActor
@Test func whileAPictureShowsAnotherFileThereIsNoNumber() async throws {
    let scene = try await SixPhotos()
    defer { scene.browser.remove() }
    let model = scene.model
    scene.browser.fileSystem.setBeforeListing { [gate = scene.browser.lateGate] _ in gate.blockUntilOpen() }
    model.seenPhotos.noteOtherFile(inPlaceOf: try scene.browser.item(scene.others[0]))
    try await MyChange.label.make(in: model)
    try #require(model.selection.itemIDs == Set(scene.others))
    #expect(scene.texts == [AppModel.LabelActionError.itemsMoved.userMessage])
    #expect(scene.refused == nil)
}

/// The change waits for the one before it. Meanwhile I select others.
@MainActor
@Test(arguments: [false, true])
func ifIHaveGoneOnByThenThereIsNoNumber(selectsTheSame: Bool) async throws {
    let scene = try await SixPhotos()
    defer { scene.browser.remove() }
    let (model, line) = (scene.model, AppTestGate())
    defer { line.open() }
    model.afterEarlierChanges { _ in await line.wait() }
    let chosen = model.selection
    model.rateSelectedPhotos(.stars(.three))
    model.selectItem(scene.browser.shown[8])
    if selectsTheSame { model.changeSelection { selection, _ in selection = chosen } }
    line.open()
    await model.newestChange?.value
    #expect(scene.texts == [RatingActionError.itemsMoved.userMessage])
    #expect(scene.refused == nil)
}

@MainActor
@Test(arguments: [false, true])
func aPhotoThatTheCatalogCouldNotReadIsNotSaidToHaveChanged(anotherHasChanged: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let (seen, unseen) = (Array(browser.shown[..<2]), browser.shown[9])
    try #require(model.folderContents?.loadedItems[unseen] == nil)
    model.selectItem(seen[0])
    model.toggleItem(seen[1])
    browser.store.setItemReadsFail(true)
    model.toggleItem(unseen)
    _ = await model.photosToChange.details().items
    browser.store.setItemReadsFail(false)
    if anotherHasChanged { try browser.saveAnotherFile(70, inPlaceOf: seen[1]) }

    await model.setSelectedItemLabel(.red)
    #expect(model.labelErrorText == (anotherHasChanged
        ? "2 of 3 photos changed on the NAS or couldn't be read, and are no longer selected. None got the red label."
        : "1 of 3 photos couldn't be read and is no longer selected. None got the red label."))
    #expect(try browser.item(unseen).colorLabel == nil)
    #expect(model.refusedChanges.label?.button == (anotherHasChanged ? "Label the Other One" : "Label the Other 2"))
}

/// It can have the details of very many photos.
@MainActor
@Test func whatTheMessageKnewGoesWithIt() async throws {
    let scene = try await SixPhotos()
    defer { scene.browser.remove() }
    let model = scene.model
    for change in [MyChange.label, .stars, .addKeyword] {
        model.selection = MediaSelection(Set(scene.others + scene.changed), activeID: scene.others[0])
        try await change.make(in: model)
        try scene.replace(scene.changed)
    }
    try #require(scene.texts.count == 3 && model.refusedChanges.keywords != nil)
    // As Dismiss does.
    model.labelError = nil
    model.ratingError = nil
    model.keywordError = nil
    #expect(model.refusedChanges.label == nil && model.refusedChanges.rating == nil)
    #expect(model.refusedChanges.keywords == nil)
}

// MARK: - Several refused changes

/// So a press on the button of one never ends on that of the next (`OtherPhotosButton`).
@MainActor
@Test func eachRefusedChangeHasANumberOfItsOwn() throws {
    let changes = RefusedChanges()
    let change = RefusedChange(change: .label(.red), photos: try #require(photos(6, left: 4)))
    changes.set(change, for: \.label)
    changes.set(change, for: \.rating)
    let first = try #require(changes.label).number
    #expect(changes.rating?.number != first)
    changes.set(change, for: \.label)
    #expect(changes.label?.number != first)
}

/// The second one was for all 6 photos as well.
@MainActor
@Test func twoRefusedChangesHaveAButtonEach() async throws {
    let scene = try await SixPhotos()
    defer { scene.browser.remove() }
    let model = scene.model
    let labeling = Task.immediate { await model.chooseSelectedItemLabel(.red) }
    model.rateSelectedPhotos(.stars(.three))
    await labeling.value
    await model.newestChange?.value
    #expect(scene.texts == [MyChange.label.text, MyChange.stars.text])
    let (label, rating) = (try #require(model.refusedChanges.label), try #require(model.refusedChanges.rating))
    #expect(label.number != rating.number)
    model.changeOthers(label, for: model.photosNow)
    #expect(model.offers(rating))
    model.changeOthers(rating, for: model.photosNow)
    await model.newestChange?.value
    #expect(try scene.marks(scene.others) == Array(repeating: "red 3 stars, []", count: 4))
    #expect(scene.texts == [])
}

/// The button would add only the last one.
@MainActor
@Test func aMessageThatNamesTwoRefusedKeywordsHasNoButton() async throws {
    let scene = try await SixPhotos()
    defer { scene.browser.remove() }
    let model = scene.model
    for name in ["Rome", "Harbor"] {
        model.keywordEntry.text = name
        model.takeKeywordText()
    }
    await model.newestChange?.value
    #expect(scene.texts == [
        "“Rome” and “Harbor” weren't added. 2 of 6 photos changed on the NAS and are no longer selected.",
    ])
    #expect(!scene.hasButton)
}

// MARK: - Keywords

/// The text came back into the field with the refusal.
@MainActor
@Test func theTextLeavesTheFieldAgainAndRepeatMeansTheKeywords() async throws {
    let scene = try await SixPhotos()
    defer { scene.browser.remove() }
    let model = scene.model
    await model.addKeywords("Rome, Harbor")
    #expect(model.keywordEntry.text == "Rome, Harbor")
    model.rateSelectedPhotos(.stars(.three))
    await model.newestChange?.value
    try #require(model.repeatName == "Set 3 Stars" && scene.hasButton)
    try await scene.press()
    #expect(model.keywordEntry.text == "")
    #expect(model.repeatName == "Add Rome, Harbor")
    #expect(try scene.marks(scene.others) == Array(repeating: "none 3 stars, [\"Harbor\", \"Rome\"]", count: 4))

    // What I type by then stays.
    model.selection = MediaSelection(Set(scene.others + scene.changed), activeID: scene.others[0])
    _ = await model.photosToChange.details()
    try scene.replace(scene.changed)
    await model.addKeywords("Ferry")
    model.keywordEntry.text = "Fer"
    try await scene.press()
    #expect(model.keywordEntry.text == "Fer")
    #expect(try model.savedKeywords(ofItem: scene.others[1]) == ["Ferry", "Harbor", "Rome"])
}

/// I said which Paris I mean, or that it is to be moved. That was refused together with the photos.
@MainActor
@Test(arguments: [false, true], [false, true])
func myAnswersStillCount(movesIt: Bool, keywordsChange: Bool) async throws {
    let scene = try await SixPhotos()
    defer { scene.browser.remove() }
    let model = scene.model
    func create(_ typed: String) throws {
        let item = try scene.browser.item(scene.browser.shown[10])
        _ = try scene.browser.writer.addKeywords(
            KeywordPath.list(in: typed).map { .new($0, inside: nil) }, to: [item])
    }
    try create(movesIt ? "Paris, France" : "France > Paris, Texas > Paris")
    await model.readKeywordTree(force: true)
    await model.addKeywords(movesIt ? "France > Paris" : "Paris")
    func answer() async throws {
        let question = try #require(model.keywordQuestions?.current)
        let option = try #require(question.options.first { movesIt ? $0.target != nil : $0.path == "Texas > Paris" })
        model.pickKeyword(option, for: question.id)
        await model.newestChange?.value
    }
    try await answer()
    try #require(scene.hasButton)
    if keywordsChange { try create("Greece > Paris") }
    try await scene.press()
    if keywordsChange {
        #expect(try scene.marks(scene.others) == Array(repeating: "none No rating, []", count: 4))
        #expect(model.keywordQuestions?.photos?.itemIDs == Set(scene.others), "I am asked again")
        try await answer()
    }
    let paris = movesIt ? "France > Paris" : "Texas > Paris"
    #expect(try scene.marks(scene.others) == Array(repeating: "none No rating, [\"\(paris)\"]", count: 4))
    #expect(try scene.marks(scene.changed) == Array(repeating: "none No rating, []", count: 2))
}

// MARK: - In the window

private extension HostedApp {
    @MainActor
    func mouse(_ type: NSEvent.EventType, at point: NSPoint) async throws {
        window.sendEvent(try keywordMouseEvent(type, at: point))
        await settle()
    }
}

extension WindowTests {
    @Test(arguments: [false, true])
    fileprivate func iPressTheButtonInTheMessage(isInLoupe: Bool) async throws {
        let scene = try await SixPhotos()
        defer { scene.browser.remove() }
        let model = scene.model
        let app = await HostedApp(model, size: HostedApp.smallest)
        defer { app.close() }
        if isInLoupe {
            model.openLoupe()
            await app.settle()
        }
        try await MyChange.label.make(in: model)
        await app.settle()
        #expect(try app.texts().contains { $0.hasSuffix(MyChange.label.text) })
        try await app.pressButton(MyChange.label.button)
        await model.newestChange?.value
        await app.settle()
        #expect(Set(try scene.labeled()) == Set(scene.others))
        #expect(try !app.buttons().keys.contains(MyChange.label.button))
    }

    @Test func theButtonGoesWhenISelectAnotherPhotoOrChooseAFilter() async throws {
        let scene = try await SixPhotos()
        defer { scene.browser.remove() }
        let model = scene.model
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        let (button, dismiss) = (MyChange.label.button, "Dismiss Label Message")
        for event in [GoingOn.sameAgain, .filter] {
            try await MyChange.label.make(in: model)
            await app.settle()
            try #require(try app.buttons().keys.contains(button))
            try await event.happen(scene)
            await app.settle()
            #expect(try !app.buttons().keys.contains(button))
            #expect(try app.buttons().keys.contains(dismiss), "the message stays")
            // For the next one.
            model.selection = MediaSelection(Set(scene.others + scene.changed), activeID: scene.others[0])
            // Only what looks selected can be labeled.
            await app.settle()
            try scene.replace(scene.changed)
        }
    }

    /// Whatever happens while the mouse button is down. With nothing, the click works.
    @Test(arguments: [nil, .anotherPhoto, .sameAgain, .filter, .oneMoreIsGone] as [GoingOn?])
    fileprivate func aPressIsOnlyForThePhotosFromWhenItBegan(event: GoingOn?) async throws {
        let scene = try await SixPhotos()
        defer { scene.browser.remove() }
        let model = scene.model
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        await app.openForClicks()
        try await MyChange.label.make(in: model)
        await app.settle()
        let frame = app.window.convertFromScreen(try #require(try app.buttons()[MyChange.label.button]))
        let point = NSPoint(x: frame.midX, y: frame.midY)
        try await app.mouse(.leftMouseDown, at: point)
        try await event?.happen(scene)
        await app.settle()
        try await app.mouse(.leftMouseUp, at: point)
        await model.newestChange?.value
        #expect(Set(try scene.labeled()) == (event == nil ? Set(scene.others) : []))
        #expect(model.keywordError == nil, "it is no message about keywords")
    }

    /// Before the window has noticed, a second refusal takes the place of the first. Its button is another one.
    @Test func aPressNeverEndsOnTheButtonOfTheNextMessage() async throws {
        let scene = try await SixPhotos()
        defer { scene.browser.remove() }
        let model = scene.model
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        await app.openForClicks()
        try await MyChange.label.make(in: model)
        await app.settle()
        let first = try #require(model.refusedChanges.label)
        let frame = app.window.convertFromScreen(try #require(try app.buttons()[first.button]))
        let point = NSPoint(x: frame.midX, y: frame.midY)
        try await app.mouse(.leftMouseDown, at: point)
        // The same photos and the same button, but another label.
        model.labelError = nil
        model.refusedChanges.set(RefusedChange(change: .label(.green), photos: first.photos), for: \.label)
        model.labelError = .itemsMoved
        await app.settle()
        try await app.mouse(.leftMouseUp, at: point)
        await model.newestChange?.value
        #expect(try scene.labeled() == [])
    }
}
#endif
