// Covers the order of folders, slow folders and failures in a row in
// features/indexing/index-jobs.feature. What the catalog keeps of that is in SlowFolderTests and
// BadFolderTests.
import Testing
import ChidoriDomain

/// The root folder "Library" (1) contains the others.
struct IndexJobWorkTests {
    private func folder(
        _ id: Int64, _ path: String, in parentID: Int64 = 1, _ state: IndexState = .indexing
    ) throws -> Folder {
        try Folder(
            id: id, volumeID: 1, parentID: id == 1 ? nil : parentID, path: try RelativePath(path),
            indexState: state, lastCheckedAt: state == .indexed ? 5 : nil)
    }

    /// A job for the whole library, with the root folder already indexed unless it is in `folders`.
    private func work(_ folders: [Folder], slow slowFolderIDs: Set<Int64> = []) throws -> IndexJobWork {
        let root = folders.contains(where: \.isRoot) ? [] : [try folder(1, "Library", .indexed)]
        return try IndexJobWork(
            of: try IndexJob(id: 1, rootID: 1, scope: .everything, status: .running),
            folders: root + folders, slowFolderIDs: slowFolderIDs)
    }

    /// Folders with the IDs from 2 on, side by side.
    private func siblings(_ names: String...) throws -> [Folder] {
        try names.enumerated().map { index, name in try folder(Int64(index) + 2, "Library/\(name)") }
    }

    /// Reads all folders that are left, and returns their names in the order of their turns.
    private func readTheRest(of work: inout IndexJobWork) -> [String] {
        var names: [String] = []
        while let next = work.next() {
            names.append(next.displayName)
            work.finishNext(listing: [], missingFolderIDs: [])
        }
        return names
    }

    @Test func eachFolderIsFollowedByWhatIsInsideIt() throws {
        var work = try work([
            folder(5, "Library/B"),
            folder(4, "Library/A b"),
            folder(3, "Library/A/Inner", in: 2),
            folder(6, "Library/Done", .indexed),
            folder(2, "Library/A"),
            folder(1, "Library"),
        ])
        #expect(readTheRest(of: &work) == ["Library", "A", "Inner", "A b", "B"])
    }

    @Test func aFolderStaysNextUntilItIsKnownHowItWent() throws {
        // A was too slow before the job was paused, so asking for the next folder puts it off.
        var work = try work(siblings("A", "B", "C"), slow: [2])
        #expect(work.next()?.displayName == "B")
        #expect(work.next()?.displayName == "B")
        #expect(work.failNext(.unreadable) == false)
        #expect(work.next()?.displayName == "B")
        work.skipNext()
        #expect(work.next()?.displayName == "C")
        work.skipNext()
        #expect(work.next()?.displayName == "A")
        #expect(work.next()?.displayName == "A")
        #expect(work.foundFolderCount == 3)
    }

    @Test func slowFoldersComeAgainAtTheEndWithWhatIsInsideThem() throws {
        var work = try work([
            folder(2, "Library/A"),
            folder(3, "Library/A/Inner", in: 2),
            folder(4, "Library/B"),
            folder(5, "Library/C"),
        ])
        for name in ["A", "B"] {
            #expect(work.next()?.displayName == name)
            #expect(work.failNext(.timedOut) == true)
        }
        #expect(work.slowFolderIDs == [2, 4])
        // They still have to be read, and none is done.
        #expect(work.foundFolderCount == 4)
        #expect(work.finishedFolderCount == 0)
        #expect(readTheRest(of: &work) == ["C", "A", "Inner", "B"])
        #expect(work.finishedFolderCount == 4)
    }

    @Test func aSlowFolderThatFailsTwiceCountsOnceInARow() throws {
        // D and E were too slow before the job was paused, so their turns come after A's second one.
        var work = try work(siblings("A", "B", "C", "D", "E"), slow: [5, 6])
        #expect(work.next()?.displayName == "A")
        #expect(work.failNext(.timedOut) == true)
        for name in ["B", "C", "A", "D"] {
            #expect(work.next()?.displayName == name)
            #expect(work.failNext(name == "A" ? .timedOut : .unreadable) == false)
            work.skipNext()
        }
        #expect(!work.hasTooManyFailures)
        #expect(work.next()?.displayName == "E")
        #expect(work.failNext(.timedOut) == false)
        #expect(work.hasTooManyFailures)
    }

    @Test func onlyAFolderThatWasReadStartsTheCountOfFailuresAgain() throws {
        var work = try work((2...12).map { try folder($0, "Library/Folder \($0 + 10)") })
        func failNext() {
            _ = work.next()
            _ = work.failNext(.unreadable)
            work.skipNext()
        }
        for _ in 1..<IndexJobWork.maxFailuresInARow { failNext() }
        #expect(!work.hasTooManyFailures)
        _ = work.next()
        work.finishNext(listing: [], missingFolderIDs: [])

        for _ in 1..<IndexJobWork.maxFailuresInARow { failNext() }
        #expect(!work.hasTooManyFailures)
        // One that is left out says nothing about the NAS.
        _ = work.next()
        work.skipNext()
        #expect(!work.hasTooManyFailures)
        failNext()
        #expect(work.hasTooManyFailures)
    }

    @Test func whatIsInAFolderThatIsGoneOrUnreadableIsLeftOut() throws {
        let inner = try folder(3, "Library/A/Inner", in: 2)
        let b = try folder(4, "Library/B")
        let gone = try folder(5, "Library/Gone")
        var work = try work([folder(1, "Library"), folder(2, "Library/A"), inner, b, gone])
        _ = work.next()
        work.finishNext(listing: [], missingFolderIDs: [gone.id])
        _ = work.next()
        work.skipNext(with: [2, inner.id])
        #expect(work.skips(inner))
        #expect(work.skips(gone))
        #expect(!work.skips(b))
        // They still get their turns, so that they count as done.
        #expect(readTheRest(of: &work) == ["Inner", "B", "Gone"])
        #expect(work.finishedFolderCount == 5)
    }

    @Test func foldersFoundMeanwhileTakeTheirTurnsInTheTree() throws {
        let a = try folder(2, "Library/A")
        let c = try folder(3, "Library/C")
        var work = try work([folder(1, "Library"), a, c])
        _ = work.next()
        work.finishNext(
            listing: [c, try folder(4, "Library/B"), a, try folder(5, "Library/Done", .indexed)],
            missingFolderIDs: [])
        #expect(work.foundFolderCount == 4)

        #expect(work.next()?.displayName == "A")
        let inner = try folder(6, "Library/A/Inner", in: 2)
        work.finishNext(listing: [inner], missingFolderIDs: [])
        #expect(work.folderIDs(upFrom: inner) == [6, 2, 1])
        #expect(readTheRest(of: &work) == ["Inner", "B", "C"])
        #expect(work.foundFolderCount == 5)
    }

    /// Each of the four folders known at the start is a quarter, and what is found in it shares that.
    @Test func theFinishedShareOnlyGrowsAndEndsAtOne() throws {
        var work = try work([folder(1, "Library")] + siblings("A", "B", "C"))
        var shares: [Double] = []
        while let next = work.next() {
            switch next.displayName {
            case "Library":
                work.finishNext(
                    listing: [try folder(5, "Library/D"), try folder(6, "Library/E")], missingFolderIDs: [])
            case "A" where !work.slowFolderIDs.contains(next.id):
                #expect(work.failNext(.timedOut) == true)
            case "A":
                work.finishNext(
                    listing: [try folder(7, "Library/A/1", in: 2), try folder(8, "Library/A/2", in: 2)],
                    missingFolderIDs: [])
            case "E":
                work.skipNext()
            default:
                work.finishNext(listing: [], missingFolderIDs: [])
            }
            shares.append(work.finishedShare)
        }
        // Library, A too slow, B, C, D, E, A again, 1, 2
        #expect(shares == [0, 0, 0.25, 0.5, 0.625, 0.75, 0.75, 0.875, 1])
    }
}
