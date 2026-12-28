// Which nodes of a tree are open, without a window. OutlineExpansionTests and
// OutlineUpdateTests have the same with AppKit's rows.
import Testing
@testable import ChidoriApp

@MainActor
@Test func onlyTheFirstViewOfATreeOpensItsTopLevel() {
    let memory = OutlineMemory<Int>()
    let first = OutlineOpenNodes(memory: memory)
    first.begin(with: [1, 2])
    #expect(first.contains(1) && first.contains(2))
    memory.isInUse = true
    first.remove(1)
    first.didOpen(3)

    let second = OutlineOpenNodes(memory: memory)
    second.begin(with: [1, 2])
    #expect(!second.contains(1), "it was closed")
    #expect(second.contains(2) && second.contains(3))
}

@MainActor
@Test func onlyWhatIsInTheTreeStaysOpen() {
    let nodes = OutlineOpenNodes(memory: OutlineMemory<Int>())
    nodes.begin(with: [1, 2])
    nodes.wait(for: 3)
    nodes.reset(keeping: [2, 3, 4])
    #expect((1...4).filter(nodes.contains) == [2, 3])
}
