// The rules of dragging in features/collections/move-smart-collections.feature, without a window.
// MoveCollectionsTests has them in the real list.
import Testing
@testable import ChidoriApp

/// Folders are below 10. Folder 1 has folder 2 in it, and that has 10.
@MainActor
private final class Dragging {
    let drag = OutlineDrag<Int>()
    private(set) var moves: [[Int?]] = []
    private(set) var reports: [Bool] = []
    let outer: OutlineNodeBox<Int>
    var inner: OutlineNodeBox<Int> { outer.children[0] }
    var item: OutlineNodeBox<Int> { inner.children[0] }

    init() {
        func node(_ id: Int, _ children: [OutlineNodeSnapshot<Int>] = []) -> OutlineNodeSnapshot<Int> {
            OutlineNodeSnapshot(id: id, title: "\(id)", detail: nil, children: children)
        }
        outer = OutlineNodeBox(node: node(1, [node(2, [node(10)])]))
        drag.rules = OutlineDragging(
            holdsOthers: { $0 < 10 },
            canMove: { $0 != $1 },
            onMove: { [weak self] in self?.moves.append([$0, $1]) },
            onDragging: { [weak self] in self?.reports.append($0) })
    }
}

@MainActor
@Test func aDropOnWhatHoldsNothingGoesIntoTheFolderAroundIt() throws {
    let dragging = Dragging()
    dragging.drag.begin(with: [dragging.outer])
    #expect(try #require(dragging.drag.target(at: dragging.item)).holder === dragging.inner)
    #expect(try #require(dragging.drag.target(at: dragging.inner)).holder === dragging.inner)
    #expect(try #require(dragging.drag.target(at: nil)).holder == nil, "the top level is a place too")
    #expect(dragging.drag.drop(at: dragging.item))
    #expect(dragging.moves == [[1, 2]])
}

@MainActor
@Test func whatCannotMoveThereHasNoTarget() {
    let dragging = Dragging()
    dragging.drag.begin(with: [dragging.inner])
    #expect(dragging.drag.target(at: dragging.item) == nil, "it would go into itself")
    #expect(dragging.drag.target(at: dragging.outer) != nil)
}

@MainActor
@Test func onlyADragOfOneNodeMovesSomething() {
    let dragging = Dragging()
    #expect(dragging.drag.target(at: dragging.outer) == nil && !dragging.drag.drop(at: dragging.outer), "no drag yet")
    dragging.drag.begin(with: [dragging.inner, dragging.item])
    #expect(dragging.drag.target(at: dragging.outer) == nil && !dragging.drag.drop(at: dragging.outer), "two at once")
    dragging.drag.end()
    dragging.drag.begin(with: [dragging.item])
    #expect(dragging.drag.target(at: dragging.outer) != nil)
    dragging.drag.end()
    #expect(dragging.drag.target(at: dragging.outer) == nil && !dragging.drag.drop(at: dragging.outer), "it is over")
    #expect(dragging.moves.isEmpty)
    #expect(dragging.reports == [true, false, true, false])
}

@MainActor
@Test func aTreeWithoutRulesLetsNothingBeDragged() {
    let drag = OutlineDrag<Int>()
    #expect(drag.pasteboardItem() == nil)
    #expect(Dragging().drag.pasteboardItem() != nil)
}
