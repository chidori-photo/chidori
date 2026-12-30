// Scenarios: features/labeling/keywords-of-the-active-photo.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let all = ["harbor.jpg", "sunset.jpg", "beach.jpg"]
private let title = "Add Keywords of Active Photo"

/// beach.jpg is active and has Family and Rome. sunset.jpg has Family and Boats, and harbor.jpg none.
@MainActor
private func makeSeries() async throws -> AppModel {
    let (model, _) = try makeKeywordModel()
    await model.readKeywordTree()
    model.seePhotos()
    try model.select(["sunset.jpg"])
    await model.addKeywords("Boats")
    try model.selectSeries(all)
    try #require(model.selectedItem?.displayName == "beach.jpg")
    try #require(try model.savedKeywords(of: all) == [[], ["Boats", "Family"], ["Family", "Italy > Rome"]])
    return model
}

@MainActor
private extension AppModel {
    /// These, with the last one as the active photo.
    func selectSeries(_ names: [String]) throws {
        try select(names)
        let last = try #require(folderContents?.items.first { $0.displayName == names.last })
        selection = MediaSelection(selection.itemIDs, activeID: last.id)
    }

    /// As in the menu bar, once it is open.
    func giveKeywordsOfActivePhoto() async {
        menuBarDidOpen()
        addKeywordsOfActivePhoto(to: photosOfMenuItem)
        await newestChange?.value
    }

    /// The item in the open Keywords menu and in the context menu of the active photo.
    func items() throws -> [NSMenuItem] {
        try menus().map { menu in try #require(menu.items.first { $0.title.hasPrefix(title) }) }
    }

    func menus() throws -> [NSMenu] {
        menuBarDidOpen()
        let bar = NSHostingMenu(rootView: KeywordMenuItems(model: self))
        bar.update()
        let context = makePhotoMenu(for: try #require(selectedItemID), selectedItem)
        context.update()
        return [bar, context]
    }
}

@MainActor
@Test func theOthersGetWhatTheyLack() async throws {
    let model = try await makeSeries()
    let recent = model.recentKeywords.map(\.path)
    let before = try #require(model.folderContents).items.map { [$0.colorLabel?.rawValue ?? "", "\($0.rating)"] }
    await model.giveKeywordsOfActivePhoto()
    #expect(try model.savedKeywords(of: all)
        == [["Family", "Italy > Rome"], ["Boats", "Family", "Italy > Rome"], ["Family", "Italy > Rome"]])
    #expect(try #require(model.folderContents).items.map { [$0.colorLabel?.rawValue ?? "", "\($0.rating)"] } == before)
    #expect(model.spokenText?.text == "2 photos and videos got up to 2 keywords", "sunset.jpg only got Rome")
    #expect(model.keywordNotice?.text == "2 photos and videos got up to 2 keywords.")
    #expect(model.keywordsToConfirm == nil)
    #expect(model.recentKeywords.map(\.path) == recent)
    try model.select(["forest.jpg"])
    #expect(model.recentKeywords.map(\.path) == ["Boats"], "nor for the next photos")

    #expect(model.undoMenu.undo == "Add Keywords")
    model.undoKeywords(in: try #require(model.keywordNotice))
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: all) == [[], ["Boats", "Family"], ["Family", "Italy > Rome"]])
}

@MainActor
@Test func givingThemTwiceChangesNothing() async throws {
    let model = try await makeSeries()
    await model.giveKeywordsOfActivePhoto()
    await model.giveKeywordsOfActivePhoto()
    #expect(model.undoReport?.text == "Nothing changed, because all of them already have all 2 keywords.")
}

/// The catalog doesn't have the keyword yet when I choose the command.
@MainActor
@Test func aKeywordThatIsStillBeingSavedGoesAlong() async throws {
    let model = try await makeSeries()
    try model.select(["beach.jpg"])
    model.keywordEntry.text = "Boats"
    model.takeKeywordText()
    try model.selectSeries(all)
    model.addKeywordsOfActivePhoto(to: model.photosNow)
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Boats", "Family", "Italy > Rome"]])
}

@MainActor
@Test func manyPhotosGetThemWithoutAQuestion() async throws {
    let folder = try await LargeFolder(names: (0..<12).map { String(format: "%02d.jpg", $0) })
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.seePhotos(Array(ids.prefix(2)))
    model.selectItem(ids[0])
    await model.addKeywords("Boats, Italy > Rome")
    model.selectAllItems(activating: ids[0])
    await model.giveKeywordsOfActivePhoto()
    #expect(model.keywordsToConfirm == nil)
    #expect(try ids.map(model.savedKeywords) == Array(repeating: ["Boats", "Italy > Rome"], count: 12))
    #expect(model.keywordNotice?.text == "11 photos and videos got 2 keywords. 10 of them weren't in view.")
}

/// Another file has another fingerprint here, also under the same name.
private struct ContentByTime: ContentHasher {
    func quickFingerprint(atPath path: String, size: Int64, modifiedAt: Int64) throws -> ContentFingerprint {
        let digits = path.utf8.reduce(Int(modifiedAt)) { $0 + Int($1) }
        return try ContentFingerprint(fileSize: size, sha256: String(format: "%064x", digits))
    }
}

/// The active one has keywords, so its item goes on standing for the photo that I saw and only goes
/// missing. What it gives is still right. Another one is refused, because I didn't mean what is there.
@MainActor
@Test(arguments: ["a.jpg", "b.jpg"])
func aPhotoThatTookThePlaceOfASelectedOneGetsNothing(replaced: String) async throws {
    let names = ["a.jpg", "b.jpg", "c.jpg"]
    let folder = try await LargeFolder(names: names, hasher: ContentByTime())
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectItem(ids[0])
    await model.addKeywords("Boats")
    model.selectAllItems(activating: ids[0])
    _ = await model.photosToChange.details().items
    folder.fileSystem.setListing(
        names.map { LargeFolder.file($0, modifiedAt: $0 == replaced ? 9_000 : 1_000) }, at: LargeFolder.photosPath)
    _ = try await folder.environment.indexer.rescanFolder(folder.photos.id, policy: .folderOpen)
    await model.giveKeywordsOfActivePhoto()
    if replaced == "a.jpg" {
        #expect(try folder.environment.catalogStore.mediaItems(ids: [ids[0]]).first?.isMissing == true)
        #expect(try ids.map(model.savedKeywords) == [["Boats"], ["Boats"], ["Boats"]])
        #expect(try folder.environment.photoKeywords.counts(ofSelection: Set(ids)).onAll.count == 1)
    } else {
        #expect(try ids.map(model.savedKeywords) == [["Boats"], [], []])
        #expect(model.keywordError == .notAdded(["Boats"], .itemsMoved))
    }
}

/// The window can be behind the catalog.
@MainActor
@Test func iReadThatTheActivePhotoHasNoneAnymore() async throws {
    let model = try await makeSeries()
    let beach = try #require(model.selectedItem)
    let keywords = try #require(model.environment).photoKeywords
    for path in ["Family", "Italy > Rome"] { _ = try keywords.remove(model.keywordID(path), from: [beach]) }
    model.addKeywordsOfActivePhoto(to: model.photosNow)
    await model.takeBack(.undo).value
    #expect(model.keywordError?.userMessage == "The active photo has no keywords.")
    #expect(try model.savedKeywords(of: all) == [[], ["Boats", "Family"], []], "⌘Z was meant for this")
}

/// It has them from when chidori could show it. It isn't one of those that can get any, so the title
/// counts all of these.
@MainActor
@Test func anActiveFileThatCantGetKeywordsGivesThoseItHas() async throws {
    let (model, _) = try makeKeywordModel()
    model.seePhotos()
    try model.giveUnsupportedFile("Italy > Rome")
    await model.refreshLibrary()
    let selected = ["harbor.jpg", "sunset.jpg", "notes.xyz"]
    try model.selectSeries(selected)
    try #require(model.selectedItem?.canGetKeywords == false)
    #expect(try model.items().map(\.title) == ["\(title) to 2 Others", "\(title) to 2 Others"])
    await model.giveKeywordsOfActivePhoto()
    #expect(try model.savedKeywords(of: selected) == [["Italy > Rome"], ["Family", "Italy > Rome"], ["Italy > Rome"]])
    #expect(model.keywordNotice?.text
        == "2 photos and videos got “Rome”. 1 file was left out, because chidori can't show it.")
}

/// The Keyword List couldn't be read before. The command reads all keywords, so the list has them too.
@MainActor
@Test func theKeywordListIsThereAgainAfterTheCommandReadTheKeywords() async throws {
    let (model, probe) = try makeKeywordModel()
    model.seePhotos()
    probe.setTreeFails(true)
    await model.readKeywordTree()
    try #require(model.keywordList.couldNotRead)
    probe.setTreeFails(false)
    try model.selectSeries(["harbor.jpg", "beach.jpg"])
    await model.giveKeywordsOfActivePhoto()
    #expect(!model.keywordList.couldNotRead)
}

/// The title named other photos, or meant the keywords of another one.
@MainActor
@Test(arguments: [false, true])
func nothingChangesIfTheMenuWasAboutSomethingElse(isActiveOnly: Bool) async throws {
    let model = try await makeSeries()
    model.menuBarDidOpen()
    let photos = model.photosOfMenuItem
    if isActiveOnly {
        let sunset = try #require(model.folderContents?.items.first { $0.displayName == "sunset.jpg" })
        model.selection = MediaSelection(model.selection.itemIDs, activeID: sunset.id)
    } else {
        try model.selectSeries(["forest.jpg", "beach.jpg"])
    }
    model.addKeywordsOfActivePhoto(to: photos)
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: all) == [[], ["Boats", "Family"], ["Family", "Italy > Rome"]])
    #expect(model.keywordError == .itemsMoved)
}

extension WindowTests {
    @Test func theItemSaysToHowManyAndDoesIt() async throws {
        _ = NSApplication.shared
        let model = try await makeSeries()
        for item in try model.items() {
            #expect(item.title == "\(title) to 2 Others")
            #expect(item.isEnabled)
        }
        try model.selectSeries(["notes.xyz"] + all)
        #expect(try model.items().map(\.title) == ["\(title) to 2 Others", "\(title) to 2 Others"])
        try model.selectSeries(["harbor.jpg", "beach.jpg"])
        for number in 0...1 {
            let menu = try model.menus()[number]
            menu.performActionForItem(at: try #require(menu.items.firstIndex { $0.title == "\(title) to 1 Other" }))
            await model.newestChange?.value
            #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Family", "Italy > Rome"]])
            await model.takeBack(.undo).value
            #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [[]])
        }
    }

    enum WhyNothingIsGiven: String, CaseIterable {
        case onlyOne = "Select more photos. They get the keywords that the active one has."
        case none = "The active photo has no keywords."
        case otherFiles = "Files that chidori can't show can't get keywords."
        case loupe = "In Loupe view, keywords only go to the photo shown."
    }

    @Test(arguments: WhyNothingIsGiven.allCases)
    func theItemIsGrayAndSaysWhy(why: WhyNothingIsGiven) async throws {
        let model = try await makeSeries()
        switch why {
        case .onlyOne: try model.select(["beach.jpg"])
        case .none: try model.selectSeries(["beach.jpg", "harbor.jpg"])
        case .otherFiles: try model.selectSeries(["notes.xyz", "beach.jpg"])
        case .loupe: model.openLoupe()
        }
        for item in try model.items() {
            #expect(!item.isEnabled)
            #expect(item.toolTip == why.rawValue)
            #expect(item.title == title)
        }
    }
}
#endif
