// Covers expanding folders whose subfolders aren't known in
// features/browsing/folder-tree.feature.
import AppKit
import Testing
@testable import ChidoriApp

private typealias Node = OutlineNodeSnapshot<Int>

private func node(_ id: Int, unlisted: Bool = false, _ children: [Node] = []) -> Node {
    Node(id: id, title: "Folder \(id)", detail: "Not indexed", mayHaveChildren: unlisted, children: children)
}

/// Stands in for the NAS: finds subfolders when the test says so.
@MainActor
private final class Listings {
    private(set) var started: [Int] = []
    private(set) var canceled: [Int] = []
    private var waiting: [Int: CheckedContinuation<Bool, Never>] = [:]

    func list(_ id: Int) async -> Bool {
        started.append(id)
        let found = await withCheckedContinuation { waiting[id] = $0 }
        if Task.isCancelled {
            canceled.append(id)
        }
        return found
    }

    func finish(_ id: Int, found: Bool = true) {
        waiting.removeValue(forKey: id)?.resume(returning: found)
    }
}

@MainActor
private struct Tree {
    let controller = OutlineTreeController<Int>()
    let listings = Listings()

    init(_ nodes: [Node]) {
        controller.onExpand = { [listings] in await listings.list($0) }
        controller.setNodes(nodes)
    }

    /// Clicks the triangle. AppKit calls the same methods for the arrow keys
    /// and VoiceOver.
    func click(_ id: Int) {
        guard let row = controller.row(for: id), let item = controller.outlineView.item(atRow: row) else {
            Issue.record("Folder \(id) has no row")
            return
        }
        if controller.outlineView.isItemExpanded(item) {
            controller.outlineView.collapseItem(item)
        } else {
            controller.outlineView.expandItem(item)
        }
    }

    func waitForListings(_ ids: [Int]) async {
        await waitUntil { listings.started.count >= ids.count }
        #expect(listings.started == ids)
    }

    /// What VoiceOver reads for a row.
    func label(_ id: Int) -> String? {
        let cell = controller.row(for: id).flatMap {
            controller.outlineView.view(atColumn: 0, row: $0, makeIfNecessary: true)
        }
        return (cell as? OutlineRowCellView)?.accessibilityLabel()
    }

    func isLoading(_ id: Int) -> Bool {
        label(id)?.hasSuffix("loading subfolders") == true
    }

    /// Lets work that is already waiting for the main actor run.
    func settle() async {
        for _ in 0..<20 {
            await Task.yield()
        }
    }
}

@MainActor
@Test func unlistedFolderCanBeExpandedAndShowsWhatIsFound() async {
    let tree = Tree([node(1, [node(2, unlisted: true), node(3)])])
    let outline = tree.controller.outlineView
    #expect(outline.isExpandable(outline.item(atRow: 1)))
    #expect(!outline.isExpandable(outline.item(atRow: 2)))

    tree.click(2)
    await tree.waitForListings([2])
    #expect(tree.isLoading(2))
    #expect(!tree.isLoading(3))
    #expect(tree.controller.isExpanded(2))

    tree.controller.setNodes([node(1, [node(2, [node(4, unlisted: true)]), node(3)])])
    tree.listings.finish(2)
    await waitUntil { !tree.isLoading(2) }
    #expect(!tree.isLoading(2))
    #expect(tree.controller.isExpanded(2))
    #expect(tree.controller.row(for: 4) == 2)
}

@MainActor
@Test func folderWithoutSubfoldersLosesItsTriangle() async {
    let tree = Tree([node(1, [node(2, unlisted: true)])])
    let outline = tree.controller.outlineView
    tree.click(2)
    await tree.waitForListings([2])

    tree.controller.setNodes([node(1, [node(2)])])
    tree.listings.finish(2)
    await waitUntil { !tree.isLoading(2) }
    #expect(!outline.isExpandable(outline.item(atRow: 1)))
    #expect(!tree.controller.isExpanded(2))

    // Folders found later appear in it without another click.
    tree.controller.setNodes([node(1, [node(2, [node(3)])])])
    #expect(tree.controller.row(for: 3) == 2)
}

@MainActor
@Test func failedListingLetsMeExpandAgain() async {
    let tree = Tree([node(1, [node(2, unlisted: true)])])
    tree.click(2)
    await tree.waitForListings([2])
    tree.listings.finish(2, found: false)
    await waitUntil { !tree.controller.isExpanded(2) }
    #expect(!tree.controller.isExpanded(2))
    #expect(!tree.isLoading(2))

    tree.click(2)
    await tree.waitForListings([2, 2])
    #expect(tree.isLoading(2))
    tree.listings.finish(2)
}

/// Only the root folder opens by itself later.
@MainActor
@Test func subfolderThatCouldNotBeListedStaysClosedWhenItsSubfoldersAreFound() async {
    let tree = Tree([node(1, [node(2, unlisted: true)])])
    tree.click(2)
    await tree.waitForListings([2])
    tree.listings.finish(2, found: false)
    await waitUntil { !tree.controller.isExpanded(2) }

    tree.controller.setNodes([node(1, [node(2, unlisted: true, [node(3)])])])
    #expect(!tree.controller.isExpanded(2))
}

/// What happens to the tree while the NAS is still listing folder 2.
private enum ChangeWhileListing: CaseIterable {
    /// Its siblings change order, which reloads the whole tree.
    case reload
    /// They change back once its subfolders are found, which reloads the tree again.
    case reloadTwice
    /// The folder looks empty for a while.
    case noTriangle
    /// The folder it is in is closed, and opened again before its subfolders are found.
    case parentClosed
    /// The folder it is in is closed, and opened again after its subfolders are found.
    case parentClosedForLonger
    /// The folder it is in is closed, and then its siblings change order.
    case parentClosedAndReload
}

/// AppKit doesn't show the folder as open when its listing fails.
@MainActor
@Test(arguments: ChangeWhileListing.allCases)
private func subfolderThatCouldNotBeListedStaysClosedAfterTheTreeChanged(_ change: ChangeWhileListing) async {
    let (second, third) = (node(2, unlisted: true), node(3, unlisted: true))
    let found = node(2, unlisted: true, [node(4)])
    let tree = Tree([node(1, [second, third])])
    tree.click(2)
    await tree.waitForListings([2])
    var nodesAfterwards = [found, third]
    switch change {
    case .reload:
        tree.controller.setNodes([node(1, [third, second])])
        nodesAfterwards = [third, found]
    case .reloadTwice:
        tree.controller.setNodes([node(1, [third, second])])
    case .noTriangle:
        tree.controller.setNodes([node(1, [node(2), third])])
    case .parentClosed, .parentClosedForLonger:
        tree.controller.setExpanded(false, for: 1)
    case .parentClosedAndReload:
        tree.controller.setExpanded(false, for: 1)
        tree.controller.setNodes([node(1, [third, second])])
        nodesAfterwards = [third, found]
    }
    tree.listings.finish(2, found: false)
    // Without a row, nothing shows that the listing ended.
    await tree.settle()
    await waitUntil { !tree.isLoading(2) }

    if change != .parentClosedForLonger {
        tree.controller.setExpanded(true, for: 1)
        #expect(!tree.controller.isExpanded(2))
    }
    tree.controller.setNodes([node(1, nodesAfterwards)])
    tree.controller.setExpanded(true, for: 1)
    #expect(!tree.controller.isExpanded(2))
    #expect(tree.controller.row(for: 2) != nil)
    #expect(tree.controller.row(for: 4) == nil)
}

@MainActor
@Test func failedListingKeepsKnownSubfoldersInView() async {
    let tree = Tree([node(1, [node(2, unlisted: true, [node(3)])])])
    tree.click(2)
    await tree.waitForListings([2])
    #expect(tree.controller.row(for: 3) == 2)
    tree.listings.finish(2, found: false)
    await waitUntil { !tree.isLoading(2) }
    #expect(tree.controller.row(for: 3) == 2)
}

@MainActor
@Test func collapsingWhileLoadingDoesNotListTwice() async {
    let tree = Tree([node(1, [node(2, unlisted: true), node(3, unlisted: true)])])
    tree.click(2)
    await tree.waitForListings([2])
    tree.click(2)
    #expect(!tree.controller.isExpanded(2))
    tree.click(2)
    await tree.settle()
    #expect(tree.listings.started == [2])
    #expect(tree.isLoading(2))

    // Others can be expanded meanwhile.
    tree.click(3)
    await tree.waitForListings([2, 3])
    tree.listings.finish(2)
    tree.listings.finish(3)
    await waitUntil { !tree.isLoading(2) && !tree.isLoading(3) }

    // Every later expansion lists the folder again.
    tree.controller.setNodes([node(1, [node(2, [node(4)]), node(3)])])
    tree.click(2)
    tree.click(2)
    await tree.waitForListings([2, 3, 2])
    tree.listings.finish(2)
}

@MainActor
@Test func onlyTheFolderIExpandIsListed() async {
    let nodes = [node(1, unlisted: true, [node(2, unlisted: true, [node(3, unlisted: true, [node(4)])])])]
    let tree = Tree(nodes)
    // Expanded by the app: the root at launch, and the way to the open folder.
    tree.controller.syncSelectionFromBinding([4])
    // A new order reloads the tree and expands everything again.
    tree.controller.setNodes([node(5), nodes[0]])
    #expect(tree.controller.isExpanded(3))
    await tree.settle()
    #expect(tree.listings.started.isEmpty)

    tree.click(1)
    tree.click(1)
    await tree.waitForListings([1])
    #expect(tree.controller.isExpanded(3))
    await tree.settle()
    #expect(tree.listings.started == [1])
    tree.listings.finish(1)
    await waitUntil { !tree.isLoading(1) }

    // Option-click on the triangle also expands everything inside.
    tree.click(1)
    await tree.settle()
    tree.controller.outlineView.expandItem(tree.controller.outlineView.item(atRow: 1), expandChildren: true)
    await tree.settle()
    #expect(tree.listings.started == [1, 1])
    tree.listings.finish(1)
}

/// Otherwise they would look empty, because Option-click lists only one folder.
@MainActor
@Test func optionClickLeavesUnlistedFoldersInsideClosed() async {
    let tree = Tree([node(1, [node(2, [node(3, [node(4)]), node(5, unlisted: true)])])])
    let outline = tree.controller.outlineView
    outline.expandItem(outline.item(atRow: 1), expandChildren: true)
    #expect(tree.controller.isExpanded(3))
    #expect(!tree.controller.isExpanded(5))
    await tree.waitForListings([2])
    tree.listings.finish(2)
    await waitUntil { !tree.isLoading(2) }

    tree.click(5)
    await tree.waitForListings([2, 5])
    tree.listings.finish(5)
}

@MainActor
@Test func unlistedRootIsNotShownAsAnEmptyOne() async {
    let tree = Tree([node(1, unlisted: true)])
    #expect(!tree.controller.isExpanded(1))
    tree.click(1)
    await tree.waitForListings([1])
    tree.listings.finish(1)
}

@MainActor
@Test func folderThatDisappearsIsNoLongerListed() async {
    let tree = Tree([node(1, [node(2, unlisted: true)])])
    tree.click(2)
    await tree.waitForListings([2])
    tree.controller.setNodes([node(1)])
    tree.listings.finish(2)
    await waitUntil { tree.listings.canceled == [2] }
    #expect(tree.listings.canceled == [2])
}

/// The folder was empty when it was listed, and may have subfolders by now.
@MainActor
@Test func folderThatGetsItsTriangleBackIsListedAgain() async {
    let tree = Tree([node(1, [node(2, unlisted: true)])])
    tree.click(2)
    await tree.waitForListings([2])
    tree.controller.setNodes([node(1, [node(2)])])
    tree.listings.finish(2)
    await waitUntil { !tree.isLoading(2) }

    tree.controller.setNodes([node(1, [node(2, unlisted: true)])])
    #expect(!tree.controller.isExpanded(2))
    tree.click(2)
    await tree.waitForListings([2, 2])
    tree.listings.finish(2)
}
