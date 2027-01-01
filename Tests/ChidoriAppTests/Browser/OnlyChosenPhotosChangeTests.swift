// Covers system invariant S9 in docs/ARCHITECTURE.md: a change reaches only the photos that the user
// chose. Scenarios: features/labeling/color-labels.feature, features/labeling/ratings.feature,
// features/labeling/edit-keywords.feature, features/labeling/undo.feature,
// features/labeling/repeat-last-change.feature, features/labeling/change-the-others.feature
// just quick always runs this file.
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// What happens between choosing the photos and the end of the command.
private enum Event: CaseIterable {
    /// Another file is saved under the name of a chosen photo, and the window doesn't know yet.
    case fileReplaced
    /// All photos change places, so others are between the first and the last chosen one.
    case newOrder
    /// The window shows that a chosen photo was replaced, and a new photo comes into view between them.
    case refresh
    /// A check found out that one of the chosen photos is gone. The others stay selected.
    case deselected
    /// The picture of a chosen photo shows another file, which the catalog doesn't know yet.
    case newPicture
}

/// Which photos a command is for.
private enum Target {
    /// Those selected when it is pressed.
    case selected
    /// Those that a menu or a question named before the event.
    case named
    /// One that isn't selected, whose menu was open during the event.
    case clicked
    /// Those that got something before the event, which Undo takes away again.
    case undone
    /// Those that lost something before the event, and get it back with Undo or Redo.
    case gotBack
}

/// Why nothing changes, in words that the app has for it.
private enum Refusal {
    /// A photo isn't as I saw it.
    case moved
    case selectionChanged
    /// The question ended without an answer.
    case notPicked
}

/// What the photos have before the command, so that it has something to do. If all have it, a
/// photo that loses it by mistake is noticed too.
private enum Given {
    case nothing, allHaveIt
    /// Only the active photo has the keyword.
    case activeHasIt
}

@MainActor
private final class Scene {
    let browser: ShuffledBrowser
    let chosen: [Int64]
    let clicked: Int64
    /// Has nothing, and is replaced before the button for the others is there.
    private let spare: Int64
    let rome: Int64
    private let all: [Int64]
    var model: AppModel { browser.model }

    /// Selects three photos of Trip with a click and a Shift click. Loupe view shows the second one, or the
    /// first if that has what the others get.
    init(_ command: PhotoCommand) async throws {
        browser = try await ShuffledBrowser(order: .filename)
        let (browser, model) = (browser, browser.model)
        let trip = browser.shown
        all = trip + (try browser.ids(in: browser.other)) + (try browser.ids(in: browser.day))
        (chosen, clicked, spare) = (Array(trip[3...5]), trip[8], trip[11])
        // The size of a file is the number of its photo, and each has another one.
        for (number, id) in all.enumerated() { try browser.saveAnotherFile(1_000 + Int64(number), inPlaceOf: id) }

        // "Paris" is in two places, so typing it asks which one.
        let names = try KeywordPath.list(in: "Rome, France > Paris, Texas > Paris")
        let writer = try browser.writer
        _ = try writer.addKeywords(names.map { .new($0, inside: nil) }, to: [browser.item(try #require(all.last))])
        rome = try model.keywordID("Rome")
        let owners = switch command.given {
        case .nothing: [Int64]()
        case .allHaveIt: trip.filter { [spare] in $0 != spare }
        case .activeHasIt: [chosen[0]]
        }
        let items = try owners.map(browser.item)
        if command.given == .allHaveIt {
            _ = try writer.setMediaItemColorLabels(items, label: .blue)
            _ = try writer.setMediaItemRatings(items, rating: .stars(.two))
        }
        _ = try writer.addKeywords([.existing(rome)], to: items)

        await model.refreshLibrary()
        // With photos that nobody scrolled to, some commands ask first. The one that is replaced is in
        // view, so that a refresh deselects it.
        await load(command.asks ? [chosen[1]] : trip)
        if let earlier = command.earlier {
            model.selectItem(clicked)
            _ = await model.photosToChange.details().items
            try await earlier(self)
            await finish()
            try #require(!hasError)
        }
        model.selectItem(chosen[0])
        model.extendSelection(to: chosen[2])
        try #require(model.selection.itemIDs == Set(chosen) && model.selection.activeID == chosen[0])
        if command.isInLoupe {
            if command.given != .activeHasIt { model.chooseItem(chosen[1]) }
            model.openLoupe()
            try #require(model.loupe != nil && model.selection.itemIDs == Set(chosen))
        }
        // What they were is read in the background.
        _ = await model.photosToChange.details().items
        await readKeywords()
    }

    /// As their cells do.
    private func load(_ ids: [Int64]) async {
        let model = model
        model.loadItemsIfNeeded(ids: ids)
        await waitUntil { model.queuedItemLoadIDs.isEmpty && model.pendingItemLoads.isEmpty }
    }

    /// As the panel does for each selection.
    private func readKeywords() async {
        await model.readKeywordTree()
        await model.readKeywords(of: model.itemsForKeywords)
    }

    /// Selects another photo as well, which is replaced, and makes a change. That is refused, and then the three
    /// chosen ones are selected again. Returns what the button in the message is about.
    func refuse(_ change: @MainActor (Scene) async throws -> Void) async throws -> RefusedChange {
        model.toggleItem(spare)
        _ = await model.photosToChange.details().items
        try browser.saveAnotherFile(76, inPlaceOf: spare)
        try await change(self)
        await finish()
        try #require(refusal == .moved && model.selection.itemIDs == Set(chosen))
        await readKeywords()
        let refused = try #require(model.refusedChanges.label ?? model.refusedChanges.rating ?? model.refusedChanges.keywords)
        try #require(model.offers(refused))
        return refused
    }

    func replacedPhoto(_ target: Target) -> Int64 { target == .clicked ? clicked : chosen[1] }

    func happen(_ event: Event, _ target: Target) async throws {
        switch event {
        case .fileReplaced:
            try browser.saveAnotherFile(77, inPlaceOf: replacedPhoto(target))
        case .newOrder:
            await model.setFolderSortOrder(.random)
            try #require(model.selection.itemIDs == Set(chosen))
            let places = chosen.compactMap(browser.shown.firstIndex)
            try #require(places.max()! - places.min()! > 2, "other photos are between them")
        case .refresh:
            try browser.saveAnotherFile(77, inPlaceOf: replacedPhoto(target))
            try browser.save(78, as: "t04 new.jpg", in: browser.trip)
            await model.refreshLibrary()
            await load(browser.shown)
            let loaded = Set((model.folderContents?.items ?? []).map(\.fileSize))
            try #require(loaded.isSuperset(of: [77, 78]))
        case .deselected:
            model.deselectItems([chosen[2]])
        case .newPicture:
            // The check that follows a refusal would find other files here than these photos have.
            browser.fileSystem.setBeforeListing { [gate = browser.lateGate] _ in gate.blockUntilOpen() }
            model.seenPhotos.noteOtherFile(inPlaceOf: try browser.item(replacedPhoto(target)))
        }
        await readKeywords()
    }

    /// What each photo has, by its number. One whose item is missing counts too.
    func marks() throws -> [Int64: String] {
        var marks: [Int64: String] = [:]
        for id in Set(all).union(try browser.ids(in: browser.trip)) {
            let item = try browser.item(id)
            try #require(marks[item.fileSize] == nil, "each photo has its own number")
            marks[item.fileSize] = try "\(String(describing: item.colorLabel)) \(item.rating) \(model.savedKeywords(ofItem: id))"
        }
        return marks
    }

    /// Answers a question about many photos with yes, and waits for the change.
    func finish() async {
        await model.newestChange?.value
        if let question = model.labelToConfirm {
            model.labelToConfirm = nil
            await model.confirmLabel(question)
        }
        if let question = model.ratingToConfirm {
            model.ratingToConfirm = nil
            model.confirmRating(question)
        }
        if let question = model.keywordsToConfirm {
            model.keywordsToConfirm = nil
            model.confirmKeywords(question)
        }
        await model.newestChange?.value
    }

    /// Nil also for a reason that has nothing to do with the chosen photos, such as an error of the catalog.
    var refusal: Refusal? {
        switch model.labelError {
        case .itemMoved, .itemsMoved: return .moved
        default: break
        }
        switch model.ratingError {
        case .itemMoved, .itemsMoved: return .moved
        case .selectionChanged: return .selectionChanged
        default: break
        }
        var keywordError = model.keywordError
        if case .notChanged(_, _, let reason) = keywordError { keywordError = reason }
        return switch keywordError {
        case .itemMoved, .itemsMoved: .moved
        case .selectionChanged: .selectionChanged
        case .notPicked: .notPicked
        default: nil
        }
    }

    var hasError: Bool { model.labelError != nil || model.ratingError != nil || model.keywordError != nil }

    // MARK: Pressing

    func press(_ key: TypedKey, _ modifiers: NSEvent.ModifierFlags = []) throws {
        model.perform(try #require(AnnotationKey(key.event(modifiers))))
    }

    func menuOfSelection() -> PhotosInMenu {
        model.photosInMenu(model.selection, areSelected: true, clicked: model.selectedItem)
    }

    func menuOfClicked() throws -> PhotosInMenu {
        let item = try #require(model.folderContents?.loadedItems[clicked])
        return model.photosInMenu(MediaSelection(clicked), areSelected: false, clicked: item)
    }

    func romeAsOption() throws -> KeywordOption {
        KeywordOption(.existing(rome), in: try #require(model.keywordTree))
    }
}

/// One way for the user to change photos.
private struct PhotoCommand: CustomTestStringConvertible, Sendable {
    typealias Step = @MainActor @Sendable () async throws -> Void

    private(set) var testDescription: String
    let target: Target
    let given: Given
    /// Whether it asks before it changes photos that nobody scrolled to.
    let asks: Bool
    /// What it says if other photos are selected by now than the menu, box or question was about.
    let ifOthersAreSelected: Refusal
    /// Whether Loupe view is open. A command is for all selected photos there too.
    private(set) var isInLoupe = false
    /// Whether it is the button for the photos that a refused change left. It is gone after a new order.
    private(set) var isForOthers = false
    /// What the user gave to another photo before he chose these, for Repeat.
    private(set) var earlier: (@MainActor @Sendable (Scene) async throws -> Void)?
    /// What the user does before the event. Returns what he does after it.
    let begin: @MainActor @Sendable (Scene) async throws -> Step

    init(
        _ name: String, _ target: Target, given: Given = .nothing, asks: Bool = false,
        ifOthersAreSelected: Refusal = .moved,
        _ begin: @escaping @MainActor @Sendable (Scene) async throws -> Step
    ) {
        (testDescription, self.target, self.given, self.asks) = (name, target, given, asks)
        (self.ifOthersAreSelected, self.begin) = (ifOthersAreSelected, begin)
    }

    /// A command that begins and ends after the event.
    init(
        _ name: String, given: Given = .nothing,
        _ press: @escaping @MainActor @Sendable (Scene) async throws -> Void
    ) {
        self.init(name, .selected, given: given) { scene in { try await press(scene) } }
    }

    static let all = labels + ratings + keywords + repeating + forOthers + undo + inLoupe

    static let inLoupe = (labels + ratings + keywords + repeating + forOthers)
        .map { command in
            var command = command
            command.testDescription += ", in Loupe view"
            command.isInLoupe = true
            return command
        }

    static let labels = [
        PhotoCommand("key for a label") { try $0.press(.six) },
        PhotoCommand("key for no label", given: .allHaveIt) { try $0.press(.u) },
        PhotoCommand("key for a label, then next photo") { try $0.press(.six, .shift) },
        PhotoCommand("label menu below the photos", .named) { scene in
            let photos = scene.model.photosNow
            return { await scene.model.chooseLabel(.red, for: photos) }
        },
        PhotoCommand("label in a menu of the selected photos", .named) { scene in
            let photos = scene.menuOfSelection()
            return { await scene.model.chooseLabel(.red, for: photos.meant) }
        },
        PhotoCommand("label in the menu of another photo", .clicked) { scene in
            let photos = try scene.menuOfClicked()
            return { await scene.model.chooseLabel(.red, for: photos.meant) }
        },
        PhotoCommand("label after a question", .named, asks: true) { scene in
            await scene.model.chooseSelectedItemLabel(.red)
            let question = try #require(scene.model.labelToConfirm)
            scene.model.labelToConfirm = nil
            return { await scene.model.confirmLabel(question) }
        },
    ]

    static let ratings = [
        PhotoCommand("key for stars") { try $0.press(.three) },
        PhotoCommand("key to reject") { try $0.press(.x) },
        PhotoCommand("key for no rating", given: .allHaveIt) { try $0.press(.zero) },
        PhotoCommand("key to reject, then next photo") { try $0.press(.x, .shift) },
        PhotoCommand("rating menu below the photos", .named) { scene in
            let photos = scene.model.photosNow
            return { scene.model.chooseRating(.rejected, for: photos) }
        },
        PhotoCommand("rating in a menu of the selected photos", .named) { scene in
            let photos = scene.menuOfSelection()
            return { scene.model.chooseRating(.rejected, for: photos.meant) }
        },
        PhotoCommand("rating in the menu of another photo", .clicked) { scene in
            let photos = try scene.menuOfClicked()
            return { scene.model.chooseRating(.rejected, for: photos.meant) }
        },
        PhotoCommand("rating after a question", .named, asks: true, ifOthersAreSelected: .selectionChanged) { scene in
            scene.model.rateSelectedPhotos(.rejected)
            await scene.model.newestChange?.value
            let question = try #require(scene.model.ratingToConfirm)
            scene.model.ratingToConfirm = nil
            return { scene.model.confirmRating(question) }
        },
    ]

    static let keywords = [
        PhotoCommand("typed keyword") { scene in
            scene.model.keywordEntry.text = "Rome"
            scene.model.takeKeywordText()
        },
        PhotoCommand("suggested keyword", .named, ifOthersAreSelected: .selectionChanged) { scene in
            scene.model.keywordEntry.text = "Ro"
            let (option, photos) = (try scene.romeAsOption(), scene.model.photosNow)
            return { scene.model.addKeywordText(taking: option, for: photos) }
        },
        PhotoCommand("typed keyword after a question", .named, ifOthersAreSelected: .notPicked) { scene in
            let model = scene.model
            model.keywordEntry.text = "Paris"
            model.takeKeywordText()
            await model.newestChange?.value
            let question = try #require(model.keywordQuestions?.current)
            let option = try #require(question.options.first)
            return { model.pickKeyword(option, for: question.id) }
        },
        PhotoCommand(
            "plus button in Keywording", .named, given: .activeHasIt, ifOthersAreSelected: .selectionChanged
        ) { scene in
            let photos = scene.model.photosNow
            return { scene.model.changeKeyword(.add([.existing(scene.rome)]), of: photos) }
        },
        PhotoCommand(
            "minus button in Keywording", .named, given: .allHaveIt, ifOthersAreSelected: .selectionChanged
        ) { scene in
            let photos = scene.model.photosNow
            return { scene.model.changeKeyword(.remove(scene.rome), of: photos) }
        },
        PhotoCommand("Return on a keyword in Keywording", given: .activeHasIt) { scene in
            try #require(scene.model.moveInKeywordOptions(forward: true) && scene.model.highlightedKeyword != nil)
            scene.model.takeKeywordText()
        },
        PhotoCommand("Delete on a keyword in Keywording", given: .allHaveIt) { scene in
            try #require(scene.model.moveInKeywordOptions(forward: true))
            try #require(scene.model.removeHighlightedKeyword())
        },
        PhotoCommand("recent keyword", .named, ifOthersAreSelected: .selectionChanged) { scene in
            let (option, photos) = (try scene.romeAsOption(), scene.model.photosNow)
            return { scene.model.addRecentKeyword(option, to: photos) }
        },
        PhotoCommand("key for a recent keyword") { $0.model.addRecentKeyword(try $0.romeAsOption()) },
        PhotoCommand("box in the Keyword List", .named, ifOthersAreSelected: .selectionChanged) { scene in
            let endPress = scene.model.startPress(on: scene.rome)
            return { endPress() }
        },
        PhotoCommand(
            "checked box in the Keyword List", .named, given: .allHaveIt, ifOthersAreSelected: .selectionChanged
        ) { scene in
            let endPress = scene.model.startPress(on: scene.rome)
            return { endPress() }
        },
        PhotoCommand("Return in the Keyword List") { $0.model.startPress(on: $0.rome)() },
        PhotoCommand("Add in the menu of a keyword", .named, ifOthersAreSelected: .selectionChanged) { scene in
            let photos = scene.model.photosNow
            return { scene.model.changeKeyword(scene.rome, isRemoving: false, of: photos) }
        },
        PhotoCommand(
            "Remove in the menu of a keyword", .named, given: .allHaveIt, ifOthersAreSelected: .selectionChanged
        ) { scene in
            let photos = scene.model.photosNow
            return { scene.model.changeKeyword(scene.rome, isRemoving: true, of: photos) }
        },
        PhotoCommand("keyword for Shift-K") { scene in
            scene.model.chooseKeyword(.existing(scene.rome))
            scene.model.toggleChosenKeyword()
        },
        PhotoCommand("keyword for Shift-K that all have", given: .allHaveIt) { scene in
            scene.model.chooseKeyword(.existing(scene.rome))
            scene.model.toggleChosenKeyword()
        },
        PhotoCommand("button with the keyword for Shift-K", .named, ifOthersAreSelected: .selectionChanged) { scene in
            scene.model.chooseKeyword(.existing(scene.rome))
            let photos = scene.model.photosNow
            return { scene.model.toggleChosenKeyword(of: photos) }
        },
        PhotoCommand("keywords of the active photo", .named, given: .activeHasIt) { scene in
            let photos = scene.menuOfSelection().meant
            return { scene.model.addKeywordsOfActivePhoto(to: photos) }
        },
        PhotoCommand("key for the keywords of the active photo", given: .activeHasIt) {
            $0.model.addKeywordsOfActivePhoto(to: $0.model.photosNow)
        },
        PhotoCommand(
            "removed keyword after a question", .named, given: .allHaveIt, asks: true,
            ifOthersAreSelected: .selectionChanged
        ) { scene in
            scene.model.changeSelectedKeyword(.remove(scene.rome))
            await scene.model.newestChange?.value
            let question = try #require(scene.model.keywordsToConfirm)
            scene.model.keywordsToConfirm = nil
            return { scene.model.confirmKeywords(question) }
        },
    ]

    private static let repeatable: [
        (name: String, refusal: Refusal, change: @MainActor @Sendable (Scene) async throws -> Void)
    ] = [
        ("a label", .moved, { try $0.press(.six) }),
        ("a rating", .moved, { try $0.press(.x) }),
        ("several keywords", .selectionChanged, {
            $0.model.keywordEntry.text = "Rome, Boats"
            $0.model.takeKeywordText()
        }),
    ]

    /// Repeat after each kind of change, with its key, chosen in the open menu, and after the question that
    /// it asks. Adding keywords asks none.
    static let repeating = repeatable.flatMap { name, refusal, change in
        [
            PhotoCommand("key to repeat \(name)") { $0.model.repeatLastChange() },
            PhotoCommand("Repeat of \(name) in the menu", .named, ifOthersAreSelected: refusal) { scene in
                let (change, photos) = (scene.model.lastChange.change, scene.model.photosNow)
                return { scene.model.repeatLastChange(change, for: photos) }
            },
        ].map { $0.after(change) }
    } + [
        PhotoCommand("Repeat of a label after a question", .named, asks: true) { scene in
            scene.model.repeatLastChange()
            let question = try #require(scene.model.labelToConfirm)
            scene.model.labelToConfirm = nil
            return { await scene.model.confirmLabel(question) }
        }.after { try $0.press(.six) },
        PhotoCommand(
            "Repeat of a rating after a question", .named, asks: true, ifOthersAreSelected: .selectionChanged
        ) { scene in
            scene.model.repeatLastChange()
            await scene.model.newestChange?.value
            let question = try #require(scene.model.ratingToConfirm)
            scene.model.ratingToConfirm = nil
            return { scene.model.confirmRating(question) }
        }.after { try $0.press(.x) },
    ]

    private static let refusable: [(
        name: String, given: Given, refusal: Refusal, change: @MainActor @Sendable (Scene) async throws -> Void
    )] = [
        ("a label", .nothing, .moved, { try $0.press(.six) }),
        ("no label", .allHaveIt, .moved, { try $0.press(.u) }),
        ("stars", .nothing, .moved, { try $0.press(.three) }),
        ("rejecting", .nothing, .moved, { try $0.press(.x) }),
        ("no rating", .allHaveIt, .moved, { try $0.press(.zero) }),
        ("typed keywords", .nothing, .selectionChanged, {
            $0.model.keywordEntry.text = "Rome, Boats"
            $0.model.takeKeywordText()
        }),
        ("a removed keyword", .allHaveIt, .selectionChanged, {
            $0.model.changeSelectedKeyword(.remove($0.rome))
        }),
    ]

    /// The button in the message about a refused change, which is for the photos that stayed selected. Also
    /// with photos that nobody scrolled to, where a question comes before the change, and again after the click.
    static let forOthers = refusable.flatMap { name, given, refusal, change in
        [false, true].map { asks in
            var command = PhotoCommand(
                "button for the others after \(name)\(asks ? ", of photos not in view" : "")", .named, given: given,
                asks: asks, ifOthersAreSelected: refusal
            ) { scene in
                let refused = try await scene.refuse(change)
                let photos = scene.model.photosNow
                return { scene.model.changeOthers(refused, for: photos) }
            }
            command.isForOthers = true
            return command
        }
    }

    private func after(_ earlier: @escaping @MainActor @Sendable (Scene) async throws -> Void) -> PhotoCommand {
        var command = self
        command.earlier = earlier
        return command
    }

    private static let undoable: [(name: String, change: @MainActor @Sendable (Scene) throws -> Void)] = [
        ("label", { try $0.press(.six) }), ("rating", { try $0.press(.x) }),
        ("keyword", { $0.model.changeSelectedKeyword(.add([.existing($0.rome)])) }),
    ]

    /// Each takes something away that all photos have.
    private static let removals: [(name: String, change: @MainActor @Sendable (Scene) throws -> Void)] = [
        ("label", { try $0.press(.u) }), ("rating", { try $0.press(.zero) }),
        ("keyword", { $0.model.changeSelectedKeyword(.remove($0.rome)) }),
    ]

    static let undo = undoable.flatMap { name, change in
        [
            PhotoCommand("Undo of a \(name)", .undone) { scene in
                try change(scene)
                await scene.finish()
                return { scene.model.takeBack(.undo) }
            },
            PhotoCommand("Redo of a \(name)", .gotBack) { scene in
                try change(scene)
                await scene.model.takeBack(.undo).value
                return { scene.model.takeBack(.redo) }
            },
        ]
    } + removals.map { name, change in
        PhotoCommand("Undo of a removed \(name)", .gotBack, given: .allHaveIt) { scene in
            // Without anything, the item of a photo stands for the next file in its place.
            for other in removals where other.name != name {
                try other.change(scene)
                await scene.finish()
            }
            try change(scene)
            await scene.finish()
            return { scene.model.takeBack(.undo) }
        }
    } + [
        PhotoCommand("Undo in the message about keywords", .undone) { scene in
            scene.model.changeSelectedKeyword(.add([.existing(scene.rome)]))
            await scene.finish()
            let notice = try #require(scene.model.keywordNotice)
            try #require(notice.undoStep != nil)
            return { scene.model.undoKeywords(in: notice) }
        },
    ]
}

/// The photos that change, by their numbers. None if the command has to be refused.
@MainActor
private func expectedChanges(_ command: PhotoCommand, _ event: Event) -> Set<Int64> {
    let targets: Set<Int64> = command.target == .clicked ? [1_008] : [1_003, 1_004, 1_005]
    // A photo that has something keeps its item, which is missing now. The other file gets its own.
    let keepsItem = command.target == .undone || command.given == .allHaveIt && command.target != .gotBack
    let reached: Set<Int64> = switch (event, command.target) {
    case (.newOrder, _): command.isForOthers ? [] : targets
    // Undo is about what the earlier photo got, and an answer about the photos as they were when asked.
    case (.newPicture, .undone), (.newPicture, .gotBack): targets
    case (.newPicture, _) where command.isForOthers: []
    case (.newPicture, _): command.asks || command.testDescription.contains("after a question") ? targets : []
    case (.fileReplaced, _) where keepsItem, (.refresh, _) where keepsItem: targets
    case (.fileReplaced, .gotBack), (.refresh, .gotBack), (.refresh, .selected): targets.subtracting([1_004])
    case (.fileReplaced, _), (.refresh, _), (.deselected, .named): []
    case (.deselected, .selected): targets.subtracting([1_005])
    case (.deselected, _): targets
    }
    return command.given == .activeHasIt ? reached.subtracting([1_003]) : reached
}

@MainActor
@Test(arguments: PhotoCommand.all, Event.allCases)
private func aCommandChangesOnlyThePhotosThatIChose(command: PhotoCommand, event: Event) async throws {
    let scene = try await Scene(command)
    defer { scene.browser.remove() }
    let press = try await command.begin(scene)
    try await scene.happen(event, command.target)
    let before = try scene.marks()

    try await press()
    await scene.finish()

    let after = try scene.marks()
    let changed = Set(after.keys.filter { after[$0] != before[$0] })
    let expected = expectedChanges(command, event)
    withKnownIssue("It also compares where the range ends, so after a new order it refuses the same photos (#1040).") {
        #expect(changed == expected)
        #expect(scene.hasError == expected.isEmpty)
    } when: {
        command.testDescription.hasPrefix("keywords of the active photo") && event == .newOrder
    }
    if expected.isEmpty {
        let othersAreSelected = command.target == .named && ![.fileReplaced, .newPicture].contains(event)
        #expect(scene.refusal == (othersAreSelected ? command.ifOthersAreSelected : .moved))
    }
    if command.target == .undone || command.target == .gotBack {
        let report = try #require(scene.model.undoReport)
        #expect(report.text.contains(" 1 photo or video was left out") == (expected.count == 2), "\(report.text)")
        #expect(report.isShown || expected.count == 3)
    }
}

// MARK: - No button is forgotten

/// How often buttons, menus and keys call the commands that change photos. `PhotoCommand` has each of them.
private let knownCalls = [
    "performPhotoKey": 2, "perform(key)": 1, "perform(in: model)": 2,
    "chooseLabel": 2, "confirmLabel": 1, "chooseRating": 2, "confirmRating": 1,
    "takeKeywordText": 1, "addKeywordText": 1, "pickKeyword": 1, "removeHighlightedKeyword": 1,
    "changeKeyword": 3, "confirmKeywords": 1, "addRecentKeyword": 2, "startPress": 2,
    "toggleChosenKeyword": 2, "addKeywordsOfActivePhoto": 1, "takeBack": 1, "undoKeywords": 1,
    // The second one only refuses, after a press that another selection ended.
    "repeatLastChange": 1, "changeOthers": 2,
]

/// Where the code says that a change is for what is selected now. That is only right where something begins:
/// a press, a menu that opens, or a key, which ends at once. A button or a menu item that says so when it is
/// chosen would change photos that were selected after the press began. `PhotoButton` and `photosOfMenuItem`
/// have the right ones for them.
private let knownBeginnings = [
    "AnnotationKey.swift": 2, "AppModel+KeywordChanges.swift": 3, "AppModel+KeywordList.swift": 1,
    "MediaItemMenuItems.swift": 3, "PhotoButton.swift": 2, "PhotosInMenu.swift": 1, "PhotosToChange.swift": 2,
]

/// No test can press a button that it doesn't know, so this one counts them in the code. If it fails because
/// of a new one, add that to `PhotoCommand` first. A new function that changes photos belongs here too, but
/// only a review can notice that.
@Test(.disabled(if: ProcessInfo.processInfo.environment["CHIDORI_MUTANT"] != nil, "just mutants changes the code"))
func everyButtonThatChangesPhotosIsKnown() throws {
    let tests = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let app = tests.deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources/ChidoriApp")
    let names = knownCalls.keys.map(NSRegularExpression.escapedPattern).joined(separator: "|")
    // Inside `AppModel`, one command calls another without `model`.
    let call = try Regex(#"(?:model\??|\$0|AnnotationKey)\.("# + names + #")(?!\w)"#)
    let beginning = try Regex(#"photosNow\b|PhotosMeant\("#)
    var calls = knownCalls.mapValues { _ in 0 }
    var beginnings: [String: Int] = [:]
    for path in try FileManager.default.subpathsOfDirectory(atPath: app.path)
    where path.hasSuffix(".swift") && !path.hasPrefix("PreviewSupport/") {
        let text = try String(contentsOf: app.appending(path: path), encoding: .utf8)
        let code = text.split(separator: "\n").prefix { !$0.hasPrefix("#Preview") }
        for line in code where !line.drop(while: { $0 == " " }).hasPrefix("//") {
            let count = line.matches(of: beginning).count
            if count > 0 { beginnings[URL(filePath: path).lastPathComponent, default: 0] += count }
            for match in line.matches(of: call) {
                calls[String(try #require(match.output[1].substring)), default: 0] += 1
            }
        }
    }
    #expect(calls == knownCalls)
    #expect(beginnings == knownBeginnings)
}
#endif
