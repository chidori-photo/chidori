// Which nodes of a tree are open, without a window. OutlineExpansionTests, OutlineReopeningTests and
// OutlineUpdateTests have the same with AppKit's rows.
import Testing
@testable import ChidoriApp

@MainActor
@Test func onlyTheFirstViewOfATreeOpensItsTopLevel() {
    let memory = OutlineMemory<Int>()
    let first = OutlineOpenNodes(memory: memory)
    memory.begin(with: [1, 2])
    #expect(first.contains(1) && first.contains(2))
    first.didClose(1)
    first.didOpen(3)

    let second = OutlineOpenNodes(memory: memory)
    memory.begin(with: [1, 2])
    #expect(!second.contains(1), "it was closed")
    #expect(second.contains(2) && second.contains(3))
}

@MainActor
@Test func whatIsOpenForTheTimeBeingStaysOnlyIfItIsStillOpen() {
    let memory = OutlineMemory<Int>()
    let nodes = OutlineOpenNodes(memory: memory)
    memory.begin(with: [])
    nodes.didOpen(1, forNow: true)
    nodes.didOpen(2, forNow: true)
    nodes.didClose(2)
    [1, 2].forEach(nodes.keep)
    #expect((1...2).filter(nodes.contains) == [1])
}
