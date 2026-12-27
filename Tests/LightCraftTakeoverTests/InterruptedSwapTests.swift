// Covers no feature file: the takeover from LightCraft isn't part of the app (#470).
import ChidoriDomain
import Foundation
import Testing
@testable import LightCraftTakeover

/// The Mac can stop at any moment while the catalog of a run is put in place or taken back. In these tests, a process
/// of its own does that and is killed after one of the steps, as by a power cut. Then the same or the other command is
/// started again.
@Suite struct InterruptedSwapTests {
    enum Command: String, CaseIterable, Codable {
        case place, back
        var other: Command { self == .place ? .back : .place }
    }

    /// Folders that a test may move things in: the catalog, and the runs beside it.
    private final class World: Sendable {
        let base: URL
        /// Of the run that is moved.
        let run: String
        /// Whether nobody else removes the folders.
        let isOwner: Bool

        init(_ base: URL, _ run: String, isOwner: Bool = true) { (self.base, self.run, self.isOwner) = (base, run, isOwner) }
        deinit { if isOwner { try? FileManager.default.removeItem(at: base) } }

        func copy() throws -> World {
            let copy = World(FileManager.default.temporaryDirectory.appending(path: "chidori-swap-\(UUID().uuidString)", directoryHint: .isDirectory), run)
            try FileManager.default.copyItem(at: base, to: copy.base)
            return copy
        }

        func swap(say: @escaping (String) -> Void = { _ in }) -> CatalogSwap { InterruptedSwapTests.swap(base.path, run, say) }

        /// Everything in all folders by its name, but for the files that only SQLite uses.
        func files() throws -> [String: Data] {
            let files = FileManager.default
            return try files.subpathsOfDirectory(atPath: base.path).filter { !$0.hasSuffix("-shm") && !$0.hasSuffix("-wal") }
                .reduce(into: [:]) { $0[$1] = files.contents(atPath: base.appending(path: $1).path) }
        }

        /// What chidori would open now.
        func catalog() -> Data? { FileManager.default.contents(atPath: base.appending(path: "chidori/catalog.sqlite").path) }
    }

    private static func swap(_ base: String, _ run: String, _ say: @escaping (String) -> Void = { _ in }) -> CatalogSwap {
        let base = URL(filePath: base, directoryHint: .isDirectory)
        return CatalogSwap(
            catalog: base.appending(path: "chidori/catalog.sqlite"), run: base.appending(path: "takeover/\(run)", directoryHint: .isDirectory), say: say,
            openPrograms: { [] })
    }

    private static func perform(_ command: Command, _ swap: CatalogSwap) throws {
        _ = try command == .place ? swap.putInPlace() : swap.goBack()
    }

    /// - Parameter isSecond: Whether another run was put in place before, so that there is a `taken.sqlite` to keep.
    private func makeWorld(before command: Command, isSecond: Bool) throws -> World {
        let test = try TestTakeover()
        try test.addItem("library/1.jpg")
        test.add("library/1.jpg", keywords: ["Rome"], label: .red)
        test.add("library/later/2.jpg", keywords: ["Paris"])
        func checked() throws -> CatalogSwap {
            let run = try test.run()
            #expect(try test.check(run).passed)
            return CatalogSwap(catalog: test.catalog, run: run.folder, openPrograms: { [] })
        }
        var swap = try checked()
        if isSecond {
            _ = try swap.putInPlace()
            _ = try test.open()
            try test.addFolder("library/later")
            try test.addItem("library/later/2.jpg")
            swap = try checked()
        }
        if command == .back { _ = try swap.putInPlace() }
        return try World(test.base, isSecond ? "run-2" : "run-1", isOwner: false).copy()
    }

    private func steps(_ command: Command, _ world: World) throws -> Int {
        var count = 0
        var swap = world.swap()
        swap.afterStep = { _ in count += 1 }
        try Self.perform(command, swap)
        return count
    }

    /// Lets a process do it that is killed after so many steps. False if it came to its end before.
    private func kill(_ command: Command, _ world: World, after step: Int) async throws -> Bool {
        let result = await #expect(processExitsWith: .failure) { [base = world.base.path as String, run = world.run as String, command = command.rawValue as String, step = step as Int] in
            var count = 0
            var swap = InterruptedSwapTests.swap(base, run)
            swap.afterStep = { _ in
                count += 1
                guard count == step else { return }
                Darwin.kill(getpid(), SIGKILL)
                // `kill` can return before the process ends. Until then, nothing more may happen.
                while true { pause() }
            }
            try? InterruptedSwapTests.perform(#require(Command(rawValue: command)), swap)
            // Not a success, because the test wouldn't take that.
            exit(3)
        }
        return result?.exitStatus == .signal(SIGKILL)
    }

    @Test(arguments: Command.allCases, [false, true])
    func afterAStopAtAnyStepTheNextCommandFinishesOrUndoesIt(_ command: Command, _ isSecond: Bool) async throws {
        let start = try makeWorld(before: command, isSecond: isSecond)
        let first = try start.files(), done = try start.copy()
        let count = try steps(command, done), last = try done.files()
        #expect(count >= 5)
        let reversed = try done.copy()
        try Self.perform(command.other, reversed.swap())
        let undone = try reversed.files()

        for step in 1...count {
            for next in Command.allCases {
                let name: Comment = "\(command) stopped after step \(step), then \(next)"
                let world = try start.copy()
                #expect(try await kill(command, world, after: step), name)
                // chidori can be started, whatever happens next.
                let catalog = world.catalog(), isMoved = catalog == last["chidori/catalog.sqlite"]
                #expect(isMoved || catalog == first["chidori/catalog.sqlite"], name)

                var said: [String] = []
                var refusal: SwapRefusal?
                do { try Self.perform(next, world.swap { said.append($0) }) } catch { refusal = error as? SwapRefusal }
                // The last step is that nothing is noted anymore, so there is nothing to say then.
                #expect(said.count == (step == count ? 0 : 1), name)
                #expect(said.allSatisfy { $0.contains(isMoved ? "is finished now" : "is undone") && $0.contains(world.base.path + "/chidori") }, name)
                let expected = next == command ? last : isMoved ? undone : first
                #expect(try world.files() == expected, name)
                let isRefused = next == command ? step == count : !isMoved
                #expect(refusal == (isRefused ? next == .place ? .alreadyInPlace : .notInPlace : nil), name)
            }
        }
    }

    @Test(arguments: Command.allCases)
    func afterTwoStopsInARowTheThirdTryGetsThere(_ command: Command) async throws {
        let start = try makeWorld(before: command, isSecond: true), done = try start.copy()
        let count = try steps(command, done), last = try done.files(), first = try start.files()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for step in 1..<count {
                group.addTask {
                    // Until the second process gets to its end.
                    for second in 1... {
                        let world = try start.copy()
                        #expect(try await kill(command, world, after: step))
                        let isKilled = try await kill(command, world, after: second)
                        let name: Comment = "\(command) stopped after step \(step), then after step \(second)"
                        #expect([first, last].contains { $0["chidori/catalog.sqlite"] == world.catalog() }, name)
                        try? Self.perform(command, world.swap())
                        #expect(try world.files() == last, name)
                        guard isKilled, second < 20 else { break }
                    }
                }
            }
            try await group.waitForAll()
        }
    }

    /// The Mac stopped while a file was written.
    @Test(arguments: Command.allCases)
    func halfAFileIsNoObstacle(_ command: Command) throws {
        let world = try makeWorld(before: command, isSecond: true), done = try world.copy()
        _ = try steps(command, done)
        for name in ["moving.json", "taken.sqlite"] { try Data("half".utf8).write(to: world.base.appending(path: "takeover/\(name).unfinished")) }
        try Self.perform(command, world.swap())
        #expect(try world.files() == done.files())
    }

    // MARK: - Meanwhile

    /// The program asks twice, because he can start chidori meanwhile.
    @Test(arguments: Command.allCases)
    func whileChidoriStartsNothingIsMoved(_ command: Command) throws {
        let world = try makeWorld(before: command, isSecond: true), before = try world.files()
        var asked = 0
        let swap = CatalogSwap(
            catalog: world.base.appending(path: "chidori/catalog.sqlite"), run: world.base.appending(path: "takeover/run-2", directoryHint: .isDirectory),
            openPrograms: {
                asked += 1
                return asked == 1 ? [] : ["chidori"]
            })
        #expect(throws: SwapRefusal.programsOpen(["chidori"])) { try Self.perform(command, swap) }
        #expect(try world.files() == before)
    }

    /// It would read a catalog and a `taken.sqlite` that don't belong together.
    @Test func noRunStartsWhileSomethingIsHalfMoved() async throws {
        let test = try TestTakeover()
        try test.addItem("library/1.jpg")
        test.add("library/1.jpg", keywords: ["Rome"])
        let run = try test.run()
        #expect(try test.check(run).passed)
        let world = World(test.base, "run-1", isOwner: false)
        #expect(try await kill(.place, world, after: 5))
        #expect(refusal { try test.run() } == .interruptedMove("place", run: "run-1"))
        #expect(try world.swap().putInPlace() == test.base.appending(path: "chidori before LightCraft run-1", directoryHint: .isDirectory))
        _ = try test.open()
        #expect(try test.run().report[.takenBefore].all == 1)
    }

    @Test func aCommandForAnotherCatalogDoesNotTouchWhatWasInterrupted() async throws {
        let world = try makeWorld(before: .place, isSecond: false)
        #expect(try await kill(.place, world, after: 5))
        let files = try world.files(), run = world.base.appending(path: "takeover/run-1", directoryHint: .isDirectory)
        func refusal(_ catalog: String) -> SwapRefusal? {
            do {
                _ = try CatalogSwap(catalog: world.base.appending(path: catalog), run: run, openPrograms: { [] }).goBack()
                return nil
            } catch { return error as? SwapRefusal }
        }
        let folder = world.base.resolvingSymlinksInPath().appending(path: "chidori")
        #expect(refusal("other/catalog.sqlite") == .interruptedForAnotherCatalog(folder.appending(path: "catalog.sqlite").path))
        #expect(try world.files() == files)
        // Somebody else has renamed the folder.
        let aside = world.base.appending(path: "aside")
        try FileManager.default.moveItem(at: folder, to: aside)
        guard case .folderIsGone(let path) = refusal("chidori/catalog.sqlite") else { Issue.record("not refused"); return }
        #expect(path.hasSuffix("/chidori"))
        try FileManager.default.moveItem(at: aside, to: folder)
        try Self.perform(.place, world.swap())
        #expect(try world.files().keys.contains("chidori before LightCraft run-1/catalog.sqlite"))
    }

    // MARK: - Something fails, and can't be undone

    /// The disk with the runs can't be written to after the folders have changed places.
    @Test(arguments: Command.allCases)
    func ifTheRestFailsTheMessageSaysWhereBothCatalogsAre(_ command: Command) throws {
        let world = try makeWorld(before: command, isSecond: true), done = try world.copy()
        _ = try steps(command, done)
        let runs = world.base.appending(path: "takeover").path
        var swap = world.swap()
        swap.afterStep = { if $0 == .swapped { try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: runs) } }
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: runs) }
        do {
            try Self.perform(command, swap)
            Issue.record("It didn't fail")
        } catch SwapRefusal.unfinished(let state) {
            #expect(state.isMoved && state.command == command.rawValue && state.run == "run-2" && state.catalog.hasSuffix("/chidori/catalog.sqlite"))
            #expect(state.other?.hasSuffix(command == .place ? "/chidori before LightCraft run-2" : "/chidori with LightCraft run-2") == true)
            let text = explanation(of: SwapRefusal.unfinished(state))
            #expect(text.contains(state.catalog) && text.contains(state.other ?? "?") && !text.contains("Nothing was moved"))
            #expect(text.contains(command == .place ? "it is the one of run-2" : "it is the one from before run-2"))
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: runs)
        try Self.perform(command, world.swap())
        #expect(try world.files() == done.files())
    }

    @Test func ifNotEvenTheCopyCanBeRemovedTheMessageSaysWhereItIs() throws {
        let world = try makeWorld(before: .place, isSecond: false), done = try world.copy()
        _ = try steps(.place, done)
        let first = world.catalog()
        var swap = world.swap()
        swap.afterStep = { if $0 == .copied { try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: world.base.path) } }
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: world.base.path) }
        do {
            try Self.perform(.place, swap)
            Issue.record("It didn't fail")
        } catch SwapRefusal.unfinished(let state) {
            #expect(!state.isMoved && state.other?.contains("/chidori new ") == true)
            #expect(explanation(of: SwapRefusal.unfinished(state)).contains("it is the one from before run-1"))
        }
        #expect(world.catalog() == first)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: world.base.path)
        try Self.perform(.place, world.swap())
        #expect(try world.files() == done.files())
    }
}
