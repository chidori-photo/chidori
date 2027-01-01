// Scenarios: features/labeling/label-with-one-key.feature (@ui)
#if DEBUG
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
private extension ShuffledBrowser {
    /// Selects a photo whose label is refused, because a check found it in Day.
    func selectMovedPhoto() async throws -> Int64 {
        let photo = shown[0]
        model.selectItem(photo)
        model.loadItemsIfNeeded(ids: [photo])
        await waitUntil { self.model.selectedItem != nil }
        try move(photo, to: day)
        return photo
    }
}

/// That of a folder that is gone can't be set. Only the message about a change before ends, and not
/// the one about a photo that was refused.
@MainActor
@Test(arguments: [false, true])
func aFoldersLabelLeavesTheMessageAboutARefusedPhoto(isGone: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let folders = [isGone ? 999_999 : browser.other.id]
    let error: AppModel.FolderLabelError? = isGone ? .notFound : nil

    model.selectItem(browser.shown[1])
    await model.setSelectedItemLabel(.red)
    await model.takeBack(.undo).value
    try #require(model.undoReport != nil)
    // Its button would undo the change before, which isn't the last one anymore.
    model.keywordNotice = KeywordNotice(kind: .done, text: "1 photo or video got “Rome”.")
    await model.setFolderLabel(.red, for: folders)
    #expect(model.undoReport == nil)
    #expect(model.keywordNotice == nil)
    #expect(model.folderLabelError == error)

    let photo = try await browser.selectMovedPhoto()
    await model.setSelectedItemLabel(.blue)
    try #require(model.labelError == .itemMoved)
    await model.setFolderLabel(.green, for: folders)
    #expect(model.labelError == .itemMoved)
    #expect(model.folderLabelError == error)
    #expect(try browser.item(photo).colorLabel == nil)
}

@MainActor
@Test func aPhotosLabelLeavesTheMessageAboutAFolder() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    await model.setFolderLabel(.red, for: [999_999])
    try #require(model.folderLabelError == .notFound)
    model.selectItem(browser.shown[1])
    await model.setSelectedItemLabel(.red)
    #expect(try browser.item(browser.shown[1]).colorLabel == .red)
    #expect(model.folderLabelError == .notFound)
    _ = try await browser.selectMovedPhoto()
    await model.setSelectedItemLabel(.blue)
    #expect(model.labelError == .itemMoved)
    #expect(model.folderLabelError == .notFound)
    // About folders again.
    await model.setFolderLabel(.red, for: [browser.other.id])
    #expect(model.folderLabelError == nil)
}

/// They come after the folder, but the user needn't wait for that.
@MainActor
@Test(arguments: [false, true])
func theKeysForPhotosWorkWhileAFolderGetsItsLabel(isFiltering: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let photo = browser.shown[1]
    if isFiltering {
        await model.filter(rating: .notRejected)
        try #require(model.isFiltering)
    }
    model.selectItem(photo)
    // No other task has a turn before the key, so the folder doesn't have its label yet.
    let folder = Task.immediate { await model.setFolderLabel(.red, for: [browser.other.id]) }
    try #require(model.runningChangeCount == 1)
    #expect(model.whyLabelingIsOff == nil && model.enablesPhotoChanges)
    #expect(model.performPhotoKey(try TypedKey.eight.event()))
    await model.newestChange?.value
    #expect(await folder.value == 1)
    #expect(model.labelError == nil)
    #expect(try browser.item(photo).colorLabel == .green)

    let next = Task.immediate { await model.setFolderLabel(.blue, for: [browser.other.id]) }
    try #require(model.runningChangeCount == 1)
    #expect(model.performPhotoKey(try TypedKey.three.event()))
    #expect(model.ratingError == nil)
    await model.newestChange?.value
    #expect(await next.value == 1)
    #expect(try browser.item(photo).rating == .stars(.three))
}

@MainActor
@Test func aLabelRefusedWhileAFolderGetsItsLabelIsTold() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let photo = try await browser.selectMovedPhoto()
    let folder = Task.immediate { await model.setFolderLabel(.red, for: [browser.other.id]) }
    #expect(model.performPhotoKey(try TypedKey.eight.event()))
    await model.newestChange?.value
    #expect(await folder.value == 1)
    #expect(model.labelError == .itemMoved)
    #expect(try browser.item(photo).colorLabel == nil)
}
#endif
