// Rule: Both lists stay as I left them, in features/browsing/shared-sidebar.feature, without a tree.
// OutlineReopeningTests has it with AppKit's rows, and StaysOpenTests in the window.
import Foundation
import Testing
@testable import ChidoriApp

/// Settings that nobody else has, and that count how often something is saved.
private final class CountingDefaults: UserDefaults, @unchecked Sendable {
    private(set) var values: [String: Any] = [:]
    private(set) var saveCount = 0

    override func object(forKey key: String) -> Any? { values[key] }
    override func data(forKey key: String) -> Data? { values[key] as? Data }
    override func set(_ value: Any?, forKey key: String) {
        values[key] = value
        saveCount += 1
    }
}

@MainActor
private func openMemory(_ defaults: CountingDefaults, catalog: UInt64? = 1) -> OutlineMemory<Int> {
    let memory = OutlineMemory<Int>(savedIn: defaults, as: "open") { try await Task.sleep(for: .seconds(1_000)) }
    memory.open(catalog: catalog)
    return memory
}

@MainActor
@Test func whatIsOpenOutlastsChidori() throws {
    let defaults = try #require(CountingDefaults(suiteName: nil))
    let first = openMemory(defaults)
    #expect(!first.isInUse, "the first time")
    first.begin(with: [1, 2])
    first.setClosed(1)
    first.setOpen(7)
    first.saveNow()

    let second = openMemory(defaults)
    second.begin(with: [1, 2, 3])
    #expect(second.openIDs == [2, 7], "3 is new")
    [2, 7].forEach(second.setClosed)
    second.saveNow()
    let third = openMemory(defaults)
    third.begin(with: [1, 2, 3])
    #expect(third.openIDs == [], "everything was closed")
}

/// There, the IDs mean something else.
@MainActor
@Test(arguments: [2, nil] as [UInt64?])
func anotherCatalogBeginsAsTheFirstTime(catalog: UInt64?) throws {
    let defaults = try #require(CountingDefaults(suiteName: nil))
    let before = openMemory(defaults)
    before.begin(with: [])
    before.setOpen(7)
    before.saveNow()
    let after = openMemory(defaults, catalog: catalog)
    after.begin(with: [1])
    #expect(after.openIDs == [1])
    // It isn't read again when something else about the same catalog changes.
    after.setOpen(3)
    after.open(catalog: catalog)
    #expect(after.openIDs == [1, 3])
}

@MainActor
@Test(arguments: ["damaged", "of another kind", "too long"])
func aValueThatIsNoGoodBeginsAsTheFirstTime(value: String) throws {
    let defaults = try #require(CountingDefaults(suiteName: nil))
    let good = openMemory(defaults)
    good.begin(with: [])
    good.setOpen(7)
    good.saveNow()
    let data = try #require(defaults.data(forKey: "open"))
    let bad: Any = switch value {
    case "damaged": data.dropLast()
    case "of another kind": "7"
    default: data + Data(repeating: UInt8(ascii: " "), count: 1 << 20)
    }
    defaults.set(bad, forKey: "open")

    let memory = openMemory(defaults)
    memory.begin(with: [1])
    #expect(memory.openIDs == [1])
    memory.saveNow()
    #expect(openMemory(defaults).openIDs == [1], "the next time, it is good again")
}

@MainActor
@Test func manyChangesInARowAreSavedOnce() async throws {
    let defaults = try #require(CountingDefaults(suiteName: nil))
    let gate = AsyncStream.makeStream(of: Void.self)
    let memory = OutlineMemory<Int>(savedIn: defaults, as: "open") { for await _ in gate.stream { return } }
    // Nobody knows yet which catalog this is about.
    memory.setOpen(100)
    memory.saveNow()
    #expect(defaults.saveCount == 0)

    memory.open(catalog: 1)
    memory.begin(with: [])
    (1...50).forEach { memory.setOpen($0) }
    memory.setClosed(50)
    #expect(defaults.saveCount == 0)
    gate.continuation.yield()
    await waitUntil { defaults.saveCount > 0 }
    #expect(openMemory(defaults).openIDs == Set(1...49))
    // Nothing is left to save when chidori quits, nor after what changes nothing.
    memory.setOpen(1)
    memory.setClosed(50)
    memory.forget(allBut: 1...60)
    memory.saveNow()
    #expect(defaults.saveCount == 1)
}

@MainActor
@Test func whatIsOpenForTheTimeBeingIsNotSaved() throws {
    let defaults = try #require(CountingDefaults(suiteName: nil))
    let memory = openMemory(defaults)
    memory.begin(with: [1])
    memory.setOpen(1, forNow: true)
    memory.setOpen(2, forNow: true)
    memory.setOpen(3)
    #expect(memory.openIDs == [1, 2, 3])
    memory.saveNow()
    #expect(openMemory(defaults).openIDs == [1, 3], "1 was open before")
    memory.keepAll()
    memory.saveNow()
    #expect(openMemory(defaults).openIDs == [1, 2, 3])

    // The next view doesn't open what the last one would have closed.
    memory.setOpen(4, forNow: true)
    memory.begin(with: [])
    #expect(memory.openIDs == [1, 2, 3])
}

@MainActor
@Test func onlyWhatIsGoneForGoodIsForgotten() throws {
    let defaults = try #require(CountingDefaults(suiteName: nil))
    let memory = openMemory(defaults)
    memory.begin(with: [1, 2, 3])
    memory.saveNow()
    memory.forget(allBut: [2, 3, 4])
    #expect(memory.openIDs == [2, 3])
    memory.saveNow()
    #expect(openMemory(defaults).openIDs == [2, 3])
}

/// A smart collection and a collection folder can have the same ID.
@MainActor
@Test func rowsOfTheCollectionsAreTheSameAfterwards() throws {
    let defaults = try #require(CountingDefaults(suiteName: nil))
    func open() -> OutlineMemory<CollectionRowID> {
        let memory = OutlineMemory<CollectionRowID>(savedIn: defaults, as: "open")
        memory.open(catalog: 1)
        return memory
    }
    let memory = open()
    memory.begin(with: [.folder(1), .collection(2)])
    memory.saveNow()
    #expect(open().openIDs == [.folder(1), .collection(2)])
}
