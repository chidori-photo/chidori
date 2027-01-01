// Covers the rules in features/labeling/move-a-folder.feature.
import Testing
@testable import ChidoriDomain

private let now: Int64 = 1_800_000_000_000
private let day: Int64 = 86_400_000
private typealias Photo = MoveReadinessCount.Photo<String>
private typealias Folder = MoveReadinessCount.FolderFacts

/// 1 is the library, 2 the folder that would be moved, 3 is inside that, and 4 is beside it.
private func folder(
    _ id: Int64, in parentID: Int64?, _ state: IndexState = .indexed, checked: Int64? = now - 1,
    unchanged: Int64? = nil, hasFailed: Bool = false, isMissing: Bool = false, isChosen: Bool = false, subfoldersKnown: Bool = true,
    hasOtherName: Bool = false, hasLabel: Bool = false
) -> Folder {
    Folder(
        id: id, parentID: parentID, indexState: state, lastCheckedAt: checked, unchangedAt: unchanged, hasFailed: hasFailed,
        isMissing: isMissing, isChosen: isChosen, subfoldersKnown: subfoldersKnown, hasOtherName: hasOtherName, hasLabel: hasLabel)
}

private func photo(
    _ id: Int64, in folderID: Int64 = 2, _ fingerprint: String? = "a", size: Int64 = 100, modified: Int64 = 1_000,
    isMissing: Bool = false, isNew: Bool = false, isLabeled: Bool = false
) -> Photo {
    Photo(
        id: id, folderID: folderID, fileSize: size, modifiedAt: modified, fingerprint: fingerprint,
        isMissing: isMissing, isProvisional: isNew, isAnnotated: isLabeled)
}

/// Whether folder 2 can be moved. Each folder in `changed` takes the place of the usual one.
private func readiness(
    _ photos: [Photo], _ changed: Folder..., waiting: Set<Int64> = [], failures: ReadFailures = ReadFailures()
) -> MoveReadiness {
    var folders = [folder(1, in: nil), folder(2, in: 1), folder(3, in: 2), folder(4, in: 1)]
    for one in changed {
        folders.removeAll { $0.id == one.id }
        folders.append(one)
    }
    var count = MoveReadinessCount(
        of: 2, among: folders.sorted { $0.id < $1.id }, waiting: waiting, at: now, failures: failures)
    var group = MoveReadinessCount.SameSize<String>()
    for photo in photos.sorted(by: { ($0.fileSize, $0.fingerprint ?? "") < ($1.fileSize, $1.fingerprint ?? "") }) {
        count.add(photo, to: &group)
    }
    count.end(&group)
    return count.result
}

private let labeled = photo(1, isLabeled: true)

@Test func aFolderIsSafeIfEveryLabeledPhotoCanBeRecognized() {
    let result = readiness([
        labeled, photo(2, in: 3, "b", size: 200, isLabeled: true),
        // Another one of the same size, an ordinary copy elsewhere, and labeled photos that stay or are gone.
        photo(3, "c"), photo(4, in: 4), photo(5, in: 4, "d", isLabeled: true),
        photo(6, "e", isMissing: true, isLabeled: true),
    ])
    #expect(result.isSafe)
    #expect(result.photoCount == 2)
    #expect(result.lastCheckedAt == now - 1)
    #expect(result.isLibraryIndexed)
    #expect(!result.canImprove)
}

@Test func aFolderWithoutLabeledPhotosIsNeitherSafeNorNot() {
    let result = readiness([photo(1), photo(2, in: 4, isLabeled: true)])
    #expect(result.photoCount == 0 && !result.isSafe)
}

private struct Obstacle: Sendable, CustomTestStringConvertible {
    let obstacle: MoveReadiness.PhotoObstacle
    let others: [Photo]
    let testDescription: String
    var isLasting = false

    init(_ text: String, _ obstacle: MoveReadiness.PhotoObstacle, isLasting: Bool = false, _ others: Photo...) {
        testDescription = text
        self.obstacle = obstacle
        self.others = others
        self.isLasting = isLasting
    }
}

@Test(arguments: [
    Obstacle("A copy in the folder", .copyInside, isLasting: true, photo(2)),
    Obstacle("A copy in a subfolder that wasn't compared", .copyInside, isLasting: true, photo(2, in: 3, isNew: true)),
    Obstacle("A missing copy", .missingCopy, isLasting: true, photo(2, in: 4, isMissing: true)),
    Obstacle("A missing new copy with a label", .missingCopy, isLasting: true,
             photo(2, in: 4, isMissing: true, isNew: true, isLabeled: true)),
    Obstacle("A missing twin that nobody read", .missingCopy, isLasting: true,
             photo(2, in: 4, nil, modified: 1_999, isMissing: true)),
    Obstacle("A photo of the same size that nobody read", .possibleCopy, photo(2, in: 4, nil)),
    Obstacle("One in the folder itself", .possibleCopy, photo(2, nil)),
    Obstacle("A new copy", .newCopy, photo(2, in: 4, isNew: true)),
    // What lasts comes first.
    Obstacle("A missing copy and an unread one", .missingCopy, isLasting: true,
             photo(2, in: 4, isMissing: true), photo(3, in: 4, nil)),
]) private func anotherPhotoCanMakeItImpossible(_ example: Obstacle) {
    let result = readiness([labeled] + example.others)
    #expect(result.photos == [example.obstacle: 1])
    #expect(!result.isSafe)
    #expect(result.canImprove == !example.isLasting)
}

@Test func missingPhotosThatCanNeverMatchDoNotMatter() {
    #expect(readiness([
        labeled, photo(2, in: 4, isMissing: true, isNew: true),
        photo(3, in: 4, nil, modified: 2_000, isMissing: true),
    ]).isSafe)
}

@Test func labeledPhotosThatWereNotReadCountOnce() {
    let result = readiness([
        labeled, photo(2, nil, size: 200, isLabeled: true), photo(3, nil, size: 300, isLabeled: true),
        photo(4, nil, size: 0, isLabeled: true),
    ], failures: ReadFailures(photos: [3: .permissionDenied]))
    #expect(result.photoCount == 4)
    #expect(result.photos == [.unread: 1, .unreadable(.permissionDenied): 1, .empty: 1])
}

@Test func aPossibleCopyThatNothingReadsIsNoReasonToWait() {
    let unread = photo(2, in: 4, nil)
    #expect(readiness([labeled, unread], failures: ReadFailures(photos: [2: .unreadable])).photos == [.unreadablePossibleCopy: 1])
    #expect(readiness([labeled, unread], folder(4, in: 1, .notIndexed, checked: nil, hasFailed: true)).photos
        == [.unreadablePossibleCopy: 1])
    #expect(readiness([labeled, unread], folder(4, in: 1, .stale, hasFailed: true)).photos == [.possibleCopy: 1])
}

/// A copy that nobody has seen could be there, or one that is known could be gone.
@Test func everyOtherFolderHasToBeKnownToo() {
    func check(
        _ other: Folder, _ obstacle: MoveReadiness.FolderObstacle? = nil, waiting: Set<Int64> = [],
        failed: Set<Int64> = []
    ) {
        let result = readiness([labeled], other, waiting: waiting, failures: ReadFailures(folderIDs: failed))
        #expect(result.isSafe == (obstacle == nil), "\(other)")
        #expect(result.folders == (obstacle.map { [$0: 1] } ?? [:]), "\(other)")
        // A button only helps with what a check can look at.
        let canCheck = obstacle == .otherUnchecked
        #expect(result.otherFolderIDsToCheck == (canCheck ? [4] : []))
        #expect(result.canImprove == canCheck)
    }
    // A check of all folders may take a while.
    check(folder(4, in: 1, checked: now - 2 * day + 1))
    check(folder(4, in: 1, checked: now - 2 * day), .otherUnchecked)
    check(folder(4, in: 1, checked: now + 1), .otherUnchecked)
    // Listed long ago, but asked since, and it hadn't changed.
    check(folder(4, in: 1, checked: now - 6 * day, unchanged: now - 2 * day + 1))
    check(folder(4, in: 1, checked: now - 6 * day, unchanged: now - 2 * day), .otherUnchecked)
    check(folder(4, in: 1, checked: now - 6 * day, unchanged: now + 1), .otherUnchecked)
    check(folder(4, in: 1, checked: now - 1, unchanged: now - 5 * day))
    check(folder(4, in: 1, checked: now - 6 * day, unchanged: now - 1, subfoldersKnown: false), .otherUnchecked)
    check(folder(4, in: 1, .stale), .otherUnchecked)
    // What a check saw yesterday doesn't count less because today's couldn't read the folder.
    check(folder(4, in: 1, .stale), failed: [4])
    check(folder(4, in: 1, .stale, hasFailed: true))
    check(folder(4, in: 1, .stale, checked: now - 2 * day), .otherUnreadable, failed: [4])
    check(folder(4, in: 1, .stale, checked: now - 2 * day, hasFailed: true), .otherUnreadable)
    check(folder(4, in: 1, .stale, hasFailed: true, subfoldersKnown: false), .otherUnreadable)
    // It was read since, by an index job.
    check(folder(4, in: 1), failed: [4])
    check(folder(4, in: 1, .stale, checked: nil, isChosen: true), .otherIndexing)
    check(folder(4, in: 1, .indexing, checked: nil), .otherIndexing)
    check(folder(4, in: 1, .indexing), .otherIndexing)
    check(folder(4, in: 1, .stale), .otherIndexing, waiting: [4])
    // Nothing looks into these, so nothing turns up there.
    check(folder(4, in: 1, .notIndexed, checked: nil))
    check(folder(4, in: 1, .notIndexed, checked: nil, hasFailed: true, isChosen: true))
    check(folder(4, in: 1, .stale, checked: now - 9 * day, isMissing: true))
    #expect(!readiness([labeled], folder(4, in: 1, .notIndexed, checked: nil)).isLibraryIndexed)
}

@Test func everyFolderInsideHasToBeKnown() {
    func obstacles(
        _ changed: Folder, waiting: Set<Int64> = [], failed: Set<Int64> = [], canCheckHelp: Bool = true
    ) -> [MoveReadiness.FolderObstacle: Int] {
        let result = readiness([labeled], changed, waiting: waiting, failures: ReadFailures(folderIDs: failed))
        #expect(!result.isSafe)
        #expect(result.canImprove == canCheckHelp, "\(changed)")
        return result.folders
    }
    #expect(obstacles(folder(3, in: 2, checked: now - day)) == [.unchecked: 1])
    // Asking a folder doesn't show a photo that was overwritten in place.
    #expect(obstacles(folder(3, in: 2, checked: now - day, unchanged: now - 1)) == [.unchecked: 1])
    #expect(obstacles(folder(3, in: 2, checked: now + 1)) == [.unchecked: 1])
    #expect(obstacles(folder(3, in: 2, .stale)) == [.unchecked: 1])
    #expect(obstacles(folder(3, in: 2, .indexing), canCheckHelp: false) == [.indexing: 1])
    #expect(obstacles(folder(3, in: 2, .stale), waiting: [3], canCheckHelp: false) == [.indexing: 1])
    #expect(obstacles(folder(3, in: 2, .notIndexed, checked: nil, isChosen: true), canCheckHelp: false)
        == [.indexing: 1])
    #expect(obstacles(folder(3, in: 2, subfoldersKnown: false)) == [.unchecked: 1])
    #expect(obstacles(folder(3, in: 2, .notIndexed, checked: nil), canCheckHelp: false) == [.neverIndexed: 1])
    #expect(obstacles(folder(3, in: 2, .stale, hasFailed: true)) == [.unreadable: 1])
    #expect(obstacles(folder(3, in: 2, .stale), failed: [3]) == [.unreadable: 1])
    // Only an index job tries that one again.
    #expect(obstacles(folder(3, in: 2, .notIndexed, checked: nil, hasFailed: true), canCheckHelp: false)
        == [.unreadable: 1])
    #expect(obstacles(folder(3, in: 2, hasOtherName: true), canCheckHelp: false) == [.twoSpellings: 1])
    #expect(obstacles(folder(2, in: 1, checked: now - day)) == [.unchecked: 1])
    // One that is gone can't be moved.
    #expect(readiness([labeled], folder(3, in: 2, .stale, isMissing: true)).isSafe)
}

@Test func aFolderKnowsWhatElseStaysBehind() {
    let result = readiness([labeled], folder(3, in: 2, checked: now - 5, hasLabel: true), folder(4, in: 1, hasLabel: true))
    #expect(result.isSafe && result.labeledFolderCount == 1 && result.lastCheckedAt == now - 5)
}

/// Only the folders inside it can be moved.
@Test func theRootFolderItselfStaysWhereItIs() {
    var count = MoveReadinessCount(
        of: 1, among: [folder(1, in: nil, hasLabel: true), folder(2, in: 1, hasLabel: true)], waiting: [], at: now,
        failures: ReadFailures())
    var group = MoveReadinessCount.SameSize<String>()
    count.add(labeled, to: &group)
    count.end(&group)
    #expect(count.result.isSafe && count.result.labeledFolderCount == 1)
}

/// Only a file with content shows that a renamed folder is the same. It can be in any folder inside.
@Test func aLabeledFolderWithoutContentIsNotRecognizedAfterARename() {
    let folders = [
        folder(1, in: nil), folder(2, in: 1, hasLabel: true), folder(3, in: 2), folder(4, in: 1, hasLabel: true),
        folder(5, in: 4, hasLabel: true), folder(6, in: 1), folder(7, in: 2, .notIndexed, checked: nil),
    ]
    func unrecognized(_ id: Int64, withContent: [Int64]) -> Int {
        var count = MoveReadinessCount(of: id, among: folders, waiting: [], at: now, failures: ReadFailures())
        count.addFoldersWithContent(withContent.filter(count.foldersToFindContentIn.contains))
        return count.result.unrecognizedFolderCount
    }
    #expect(unrecognized(2, withContent: []) == 1)
    #expect(unrecognized(2, withContent: [3]) == 0)
    #expect(unrecognized(2, withContent: [7]) == 1, "that one isn't compared")
    // Each folder in the root folder is renamed by itself.
    #expect(unrecognized(1, withContent: []) == 3)
    #expect(unrecognized(1, withContent: [2, 3, 6]) == 2)
    #expect(unrecognized(1, withContent: [3, 5]) == 0)
}

/// A photo in a folder that an index job has isn't read by a check.
@Test func aPhotoThatNoCheckReadsNeedsNoButton() {
    let result = readiness([photo(1, in: 3, nil, isLabeled: true)], folder(3, in: 2, .indexing))
    #expect(result.photos == [.unread: 1] && !result.canImprove)
    #expect(readiness([labeled, photo(2, in: 4, nil)], folder(4, in: 1, .indexing)).photos
        == [.unreadablePossibleCopy: 1])
}

@Test(arguments: [
    ("/Day/", true), ("day", true), ("ay", true), ("Trip/Day", true), ("trip/day/img", true), ("y/IMG_", true),
    ("Trip", false), ("/Trip/", false), ("Days", false), ("/day/x/day/", true), ("Night", false), ("p/d", true),
])
func aPathRuleIsAboutAFolderIfItsNameMatters(text: String, isAbout: Bool) throws {
    #expect(try #require(PathText(text)).isAbout(folderAt: "/trip/day") == isAbout)
    #expect(!(try #require(PathText(text)).isAbout(folderAt: "")))
}
