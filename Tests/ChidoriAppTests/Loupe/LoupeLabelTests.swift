// Scenarios: features/labeling/color-labels.feature
#if DEBUG
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let names = (0..<12).map { String(format: "%02d.jpg", $0) }

@MainActor
private extension LargeFolder {
    /// The positions of the photos that have this label in the catalog.
    func labeled(_ label: ChidoriDomain.Label) throws -> [Int] {
        let ids = try #require(model.folderContents?.snapshot.itemIDs)
        let items = try environment.catalogStore.mediaItems(ids: ids)
        return ids.indices.filter { index in
            items.contains { $0.id == ids[index] && $0.colorLabel == label }
        }
    }

    /// Selects a photo whose details don't arrive before the gate opens.
    func selectWhileLoading(_ itemID: Int64) async throws -> ReadGate {
        // Saving the selection reads the paths of its photos with the same probe.
        await waitUntil { model.browserStatePendingKeyFetches.isEmpty }
        let gate = ReadGate()
        probe.afterNextItemsRead { gate.pass() }
        model.loadItemsIfNeeded(ids: [itemID])
        await waitUntil { gate.didEnter }
        model.selectItem(itemID)
        try #require(model.selectedItem == nil && model.pendingItemLoads == [itemID])
        return gate
    }
}

@MainActor
@Test func withoutASelectionNothingCanBeLabeled() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    folder.model.selection = MediaSelection()
    #expect(!folder.model.canLabelSelectedItem)
}

@MainActor
@Test(arguments: [true, false])
func aLabelReachesThePhotoWhoseDetailsAreStillLoading(isLoupe: Bool) async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectItem(ids[0])
    if isLoupe {
        model.openLoupe()
        try #require(model.loupe != nil)
    }
    let gate = try await folder.selectWhileLoading(ids[6])
    #expect(model.canLabelSelectedItem, "the menus are enabled")
    await model.chooseSelectedItemLabel(.red)
    #expect(model.labelError == nil)
    #expect(try folder.labeled(.red) == [6])
    gate.release()
    await waitUntil { model.pendingItemLoads.isEmpty }
    #expect(model.selectedItemID == ids[6])
    #expect(model.selectedItem?.colorLabel == .red, "what was read before doesn't replace it")
}

@MainActor
@Test func aLabelStaysWithThePhotoThatWasShownWhenIChoseIt() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectItem(ids[0])
    model.openLoupe()
    let gate = try await folder.selectWhileLoading(ids[6])
    // As the menus do it.
    let labeling = Task.immediate { await model.chooseSelectedItemLabel(.red) }
    model.stepToPhoto(forward: true)
    try #require(model.selectedItemID == ids[7])
    gate.release()
    await labeling.value
    #expect(model.labelError == nil)
    #expect(try folder.labeled(.red) == [6])
}

/// The menu bar opens Loupe view also while the question is open.
@MainActor
@Test func aQuestionFromTheGridIsAnsweredForItsPhotosInLoupeView() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectItem(ids[0])
    model.extendSelection(to: ids[7])
    await model.chooseSelectedItemLabel(.green)
    let question = try #require(model.labelToConfirm)
    model.openLoupe()
    try #require(model.loupe != nil)
    await model.confirmLabel(question)
    #expect(model.labelError == nil)
    #expect(try folder.labeled(.green) == Array(0...7))
    #expect(model.selection.count == 8)

    // Another selection isn't what the question named, also if only its active photo is.
    model.selectItem(ids[0])
    await model.confirmLabel(.init(label: .red, selection: question.selection))
    #expect(model.labelError == .itemsMoved)
    #expect(try folder.labeled(.red) == [])
}
#endif
