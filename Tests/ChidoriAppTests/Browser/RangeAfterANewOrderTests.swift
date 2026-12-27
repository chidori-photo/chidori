// Scenarios: features/browsing/selection.feature
#if DEBUG
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// The ways to another order of the open folder.
private enum NewOrder: CaseIterable, Sendable {
    case indexingEnded, finishedEarlier, reshuffled, sorted

    @MainActor
    func show(in browser: ShuffledBrowser) async throws {
        let model = browser.model
        switch self {
        case .indexingEnded:
            // Most photos are new then.
            browser.addLateFolder(photos: 30)
            browser.lateGate.open()
            await model.indexFolders([browser.trip.id], again: true)
            await model.orderRefreshTask?.value
            #expect(browser.shown.count == 47)
        case .finishedEarlier:
            // The reshuffle is complete, but its photos can't be read before the next request.
            let gate = ReadGate()
            browser.readGates.append(gate)
            browser.pages.afterNextItemsRead { gate.pass() }
            let complete = Task { await model.reshuffleCurrentFolder() }
            await waitUntil { gate.didEnter }
            let next = try await browser.startHeld { await $0.setFolderSortOrder(.captureDate) }
            await model.cancelOrder()
            await next.value
            gate.release()
            await complete.value
            #expect(model.folderSortOrder == .random)
        case .reshuffled:
            await model.reshuffleCurrentFolder()
        case .sorted:
            await model.setFolderSortOrder(.filename)
        }
    }
}

@MainActor
private extension ShuffledBrowser {
    /// Selects six photos with a click and a Shift click.
    func selectRange() throws -> Set<Int64> {
        let range = shown[2...7]
        model.selectItem(range.first)
        model.extendSelection(to: try #require(range.last))
        try #require(model.selection.itemIDs == Set(range))
        return Set(range)
    }

    /// Selects the photo after or before the active one with Shift, and labels all that are
    /// selected. Only that one is new among them, and none of `selected` is missing.
    ///
    /// - Parameter canBeLabeled: False if one of the files has changed since it was selected.
    ///   Then the label is refused.
    func expectNewRange(after selected: Set<Int64>, backward: Bool, canBeLabeled: Bool = true) async throws {
        #expect(model.selection.itemIDs == selected)
        let active = try #require(model.selection.activeID.flatMap { shown.firstIndex(of: $0) })
        let beside = shown[backward && active > 0 || active == shown.count - 1 ? active - 1 : active + 1]
        model.extendSelection(to: beside)
        #expect(model.selection.itemIDs == selected.union([beside]))
        await model.setSelectedItemLabel(.red)
        let labeled = try Set(shown.filter { try item($0).colorLabel == .red })
        #expect(labeled == (canBeLabeled ? selected.union([beside]) : []))
    }
}

@MainActor
@Test(arguments: NewOrder.allCases, [false, true])
private func aNewOrderBeginsANewRange(order: NewOrder, backward: Bool) async throws {
    let browser = try await ShuffledBrowser(showsSubfolders: true)
    defer { browser.remove() }
    let before = browser.shown
    let selected = try browser.selectRange()
    try await order.show(in: browser)
    try #require(Array(browser.shown.prefix(before.count)) != before)
    try await browser.expectNewRange(after: selected, backward: backward)
}

/// Photos can change places without another order: one leaves the middle of the range, or
/// another one joins it. With subfolders, an ordering session sorts them.
@MainActor
@Test(arguments: [false, true], [false, true])
func aPhotoWithAnotherDateBeginsANewRange(leaves: Bool, showsSubfolders: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .dateModified, showsSubfolders: showsSubfolders)
    defer { browser.remove() }
    // Day has photos with the same dates, so they aren't in the way of these.
    let before = browser.shown
    let selected = try browser.selectRange()
    let moved = leaves ? before[4] : try #require(before.last)
    let photo = try browser.item(moved)
    let date = leaves ? 1_000_000 : try browser.item(before[4]).modifiedAt + 1
    let path = "\(ShuffledBrowser.library)/\(photo.folderID == browser.trip.id ? "Trip" : "Trip/Day")"
    browser.fileSystem.setListing(
        try browser.fileSystem.listDirectory(atPath: path).map {
            $0.name != photo.displayName ? $0 : FileEntry(
                name: $0.name, kind: $0.kind, fileSize: $0.fileSize, modifiedAt: date)
        }, at: path)
    await browser.model.rescanIndexedFolders()
    await browser.model.orderRefreshTask?.value
    let place = try #require(browser.shown.firstIndex(of: moved))
    try #require((3...7).contains(place) != leaves)
    try await browser.expectNewRange(after: selected, backward: false, canBeLabeled: !leaves)
}

@MainActor
@Test func photosThatAFilterHidBeginANewRange() async throws {
    let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    let all = browser.shown
    // Every second photo is hidden.
    let fitting = all.enumerated().filter { $0.offset.isMultiple(of: 2) }.map(\.element)
    _ = try browser.writer.setMediaItemColorLabels(fitting.map(browser.item), label: .blue)
    await model.filter(labels: [.blue])
    try #require(browser.shown == fitting)
    model.selectItem(fitting[1])
    model.extendSelection(to: fitting[4])
    model.clearFilter()
    await model.waitForFilter()
    try #require(browser.shown == all)
    try await browser.expectNewRange(after: Set(fitting[1...4]), backward: false)
}

@MainActor
@Test func aRangeGoesOnWhenPhotosComeAtTheEndOrLeave() async throws {
    let browser = try await ShuffledBrowser(showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    let before = browser.shown
    _ = try browser.selectRange()
    let gone = before[4]
    try browser.move(gone, to: browser.other)
    browser.fileSystem.setListing(
        ShuffledBrowser.photos("d", 6), at: "\(ShuffledBrowser.library)/Trip/Day")
    await model.rescanIndexedFolders()
    try #require(!browser.shown.contains(gone) && browser.shown.last != before.last)
    model.extendSelection(to: before[5])
    #expect(model.selection.itemIDs == [before[2], before[3], before[5]])
}
#endif
