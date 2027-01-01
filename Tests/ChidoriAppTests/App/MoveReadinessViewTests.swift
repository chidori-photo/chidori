// Covers what the details say in features/labeling/move-a-folder.feature. `MoveReadinessCountTests` has
// the rules, and `MoveReadinessTests` moves folders.
#if DEBUG
import Foundation
import Synchronization
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

private func lines(_ readiness: MoveReadiness, isRoot: Bool = false) -> [String] {
    MoveReadinessText.lines(readiness, isRoot: isRoot, now: .now)
}

@Test func theAnswerSaysHowManyPhotosItIsAbout() {
    let now = Date.now
    let checked = "Last read completely: \(CatalogBackupText.relativeDate(now, now: now) ?? "")"
    #expect(lines(PreviewFixtures.moveReadiness(safe: 212, checked: now)) == [
        "Safe to move or rename within the library: chidori recognizes all 212 labeled photos again", checked])
    #expect(lines(PreviewFixtures.moveReadiness(safe: 1, checked: now, hasFolderLabel: true, isEverythingIndexed: false)) == [
        "Safe to move or rename within the indexed folders: chidori recognizes the labeled photo again",
        "If you move it to another folder, the color label of 1 folder doesn't move along", checked])
    // The root folder itself has to stay where it is.
    #expect(lines(PreviewFixtures.moveReadiness(safe: 2), isRoot: true).first
        == "Its folders are safe to move or rename within the library, with all 2 labeled photos")
    #expect(lines(PreviewFixtures.moveReadiness(safe: 290, unread: 140))
        == ["Don't move or rename it yet: 140 of 430 labeled photos still have to be read"])
    #expect(lines(PreviewFixtures.moveReadiness(unread: 1))
        == ["Don't move or rename it yet: 1 labeled photo still has to be read"])
    #expect(lines(PreviewFixtures.moveReadiness(safe: 1, unread: 1), isRoot: true)
        == ["Don't move or rename its folders yet: 1 of 2 labeled photos still has to be read"])
    #expect(lines(MoveReadiness()).isEmpty)
}

@Test func theAnswerSaysWhatStaysBehind() {
    func staying(_ readiness: MoveReadiness) -> [String] { Array(lines(readiness).dropFirst().dropLast()) }
    #expect(staying(PreviewFixtures.moveReadiness(safe: 1, collections: ["Italy"]))
        == ["The smart collection “Italy” keeps its rule about the old place or name"])
    #expect(staying(PreviewFixtures.moveReadiness(safe: 1, hasFolderLabel: true, collections: ["A", "B", "C"])) == [
        "If you move it to another folder, the color label of 1 folder doesn't move along",
        "3 smart collections keep their rules about the old place or name: “A”, “B”, and “C”"])
    #expect(staying(PreviewFixtures.moveReadiness(safe: 1, collections: ["A", "B", "C", "D", "E"]))
        == ["5 smart collections keep their rules about the old place or name: “A”, “B”, “C”, and 2 more"])
}

/// No photo in it has anything, but something is lost all the same.
@Test func aFolderWithoutLabeledPhotosSaysOnlyWhatStaysBehind() {
    let both = PreviewFixtures.moveReadiness(hasFolderLabel: true, collections: ["Italy"])
    #expect(lines(both) == ["If you move it to another folder, the color label of 1 folder doesn't move along",
                            "The smart collection “Italy” keeps its rule about the old place or name"])
    #expect(lines(PreviewFixtures.moveReadiness(collections: ["Italy"]), isRoot: true)
        == ["If you move or rename its folders, the smart collection “Italy” keeps its rule about the old place or name"])
    #expect(MoveReadinessText.buttonTitle(PreviewFixtures.moveReadiness(
        checked: .now.addingTimeInterval(-3 * 86_400), hasFolderLabel: true)) == nil)
}

/// Nothing in it shows that it is the same folder after a rename.
@Test func anEmptyFolderLosesItsLabelAlsoWhenRenamed() {
    let empty = PreviewFixtures.moveReadiness(hasFolderLabel: true, isEmpty: true)
    #expect(lines(empty) == ["If you move or rename it, the color label of 1 folder doesn't move along"])
}

/// If something lasts, nothing says "yet", and the rest doesn't matter.
@Test func everyReasonHasALine() {
    let old = Date.now.addingTimeInterval(-3 * 86_400)
    #expect(lines(PreviewFixtures.moveReadiness(
        unread: 5, copiesInside: 1, missingCopies: 2, checked: old, elsewhere: old)) == [
        "Don't move or rename it: 1 of 8 labeled photos has a copy in here, so chidori couldn't tell them apart",
        "2 labeled photos have a copy that is missing, so chidori couldn't tell them apart",
    ])
    #expect(lines(PreviewFixtures.moveReadiness(
        unread: 5, unreadable: 1, newCopies: 2, possibleCopies: 3, checked: old, elsewhere: old,
        hasUnindexedSubfolder: true)) == [
        "Don't move or rename it yet: 5 of 11 labeled photos still have to be read",
        "1 labeled photo couldn't be read: no permission",
        "3 labeled photos may have copies that still have to be read",
        "2 labeled photos have new copies that still have to be compared",
        "1 folder isn't completely indexed",
        "1 folder wasn't read completely for a day",
        "2 other folders weren't checked for two days, so copies could be there",
    ])
}

/// These have a true reason, and no button, because a check changes nothing.
@Test func whatOnlyTimeCanChangeHasNoButton() {
    let old = Date.now.addingTimeInterval(-3 * 86_400)
    func expect(_ readiness: MoveReadiness, _ expected: String...) {
        #expect(lines(readiness) == expected)
        #expect(MoveReadinessText.buttonTitle(readiness) == nil)
    }
    expect(PreviewFixtures.moveReadiness(safe: 1, elsewhere: old, areOthersReadable: false),
           "Don't move or rename it yet: 2 other folders couldn't be read, so copies could be there")
    expect(PreviewFixtures.moveReadiness(safe: 1, isSubfolderIndexing: true, isOtherIndexing: true),
           "Don't move or rename it yet: 1 folder still has to be indexed",
           "1 other folder still has to be indexed, so a copy could be there")
}

@Test func theButtonSaysWhatHelps() {
    let old = Date.now.addingTimeInterval(-3 * 86_400)
    func title(_ readiness: MoveReadiness) -> String? { MoveReadinessText.buttonTitle(readiness) }
    #expect(title(PreviewFixtures.moveReadiness(safe: 1, unread: 1, unreadable: 1)) == "Read Them Now")
    #expect(title(PreviewFixtures.moveReadiness(possibleCopies: 1)) == "Read Them Now")
    #expect(title(PreviewFixtures.moveReadiness(newCopies: 1)) == "Check Now")
    #expect(title(PreviewFixtures.moveReadiness(safe: 1, checked: old)) == "Check Now")
    #expect(title(PreviewFixtures.moveReadiness(safe: 1, elsewhere: old)) == "Check Now")
    #expect(title(PreviewFixtures.moveReadiness(unreadable: 1)) == "Try Again")
    #expect(title(PreviewFixtures.moveReadiness(safe: 1)) == nil)
    #expect(title(PreviewFixtures.moveReadiness(unread: 1, copiesInside: 1)) == nil)
    #expect(title(PreviewFixtures.moveReadiness(checked: old)) == nil)
}

@MainActor
@Test func theButtonIsGrayWhileItCannotHelp() throws {
    let model = PreviewFixtures.makeModel()
    let unread = PreviewFixtures.moveReadiness(safe: 1, unread: 1)
    func look(_ turn: MoveMoment.Turn) throws -> (isEnabled: Bool?, texts: [String], height: CGFloat) {
        let details = OffscreenWindow(LibraryDetails(
            model: model, snapshot: try #require(model.currentSnapshot),
            move: MoveMoment(readiness: unread, turn: turn)) { _ in })
        defer { details.close() }
        return (details.isButtonEnabled("Read Them Now"), details.spokenNames(.staticText), details.contentHeight)
    }
    let ready = try look(.none)
    #expect(ready.isEnabled == true && !ready.texts.contains("Comes next"))
    #expect(try look(.running).isEnabled == false)
    let next = try look(.next)
    #expect(next.isEnabled == false && next.texts.contains("Comes next"))
    #expect(next.height == ready.height)
}

// MARK: - With a real catalog

/// The files differ in their sizes, and so do their contents.
private struct HasherBySize: ContentHasher {
    func quickFingerprint(atPath path: String, size: Int64, modifiedAt: Int64) throws -> ContentFingerprint {
        try ContentFingerprint(fileSize: size, sha256: String(repeating: "\(size % 10)", count: 64))
    }
}

@MainActor
private struct Library {
    let directory: URL
    let mountResolver = FakeMountResolver(path: "/Volumes/Test")
    let environment: AppEnvironment
    let model: AppModel

    init(_ change: (AppEnvironment) -> AppEnvironment = { $0 }) async throws {
        directory = try makeTemporaryDirectory()
        let files = ["a.jpg", "b.jpg"].enumerated().map {
            FileEntry(name: $1, kind: .regularFile, fileSize: Int64(100 + $0), modifiedAt: 1_000)
        }
        let environment = change(try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: FakeFileSystem([
                "/Volumes/Test/Library": [FileEntry(name: "Italy", kind: .directory)],
                "/Volumes/Test/Library/Italy": files,
            ]),
            mountResolver: mountResolver, hasher: HasherBySize()))
        self.environment = environment
        try addLibraryRoot(to: environment)
        model = AppModel(
            openEnvironment: { environment }, pollInterval: .milliseconds(5), scheduledRescansEnabled: false,
            pauseBeforeContinuing: { try await Task.sleep(for: .milliseconds(1)) })
        await model.start()
        await model.indexEverything()
        await model.selectFolder(try #require(
            model.folderRows.first { $0.folder.path.displayPath == "Library/Italy" }?.folder.id))
    }

    func label() throws {
        let folderID = try #require(model.selectedFolderID)
        let database = try #require(environment.catalogStore as? any CatalogWriter)
        _ = try database.setMediaItemColorLabels(
            environment.catalogStore.mediaItems(inFolder: folderID), label: .red)
        // As if chidori had quit before it could read them.
        database.endDueReads(of: Set(try environment.catalogStore.mediaItems(inFolder: folderID).map(\.id)))
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func readThemNowMakesAFolderSafe() async throws {
    let library = try await Library()
    defer { library.remove() }
    let model = library.model
    try library.label()
    let details = OffscreenWindow(LibraryDetails(model: model, snapshot: try #require(model.currentSnapshot)) { _ in })
    defer { details.close() }
    func says(_ text: String) -> Bool { details.spokenNames(.staticText).contains { $0.hasPrefix(text) } }
    await waitUntil { says("Don't move or rename it yet: 2 of 2 labeled photos still have to be read") }
    #expect(details.pressButton("Read Them Now"))
    await waitUntil { says("Safe to move or rename within the library: chidori recognizes all 2 labeled photos") }
    #expect(details.isButtonEnabled("Read Them Now") == nil)
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func withoutTheVolumeTheButtonSaysWhatToDo() async throws {
    let library = try await Library()
    defer { library.remove() }
    let model = library.model
    try library.label()
    library.mountResolver.setPath(nil)
    await model.checkVolume()
    let details = OffscreenWindow(LibraryDetails(model: model, snapshot: try #require(model.currentSnapshot)) { _ in })
    defer { details.close() }
    await waitUntil { details.isButtonEnabled("Read Them Now") == false }
    #expect(details.spokenNames(.staticText).contains("Connect the volume first"))
}

/// Counts until somebody cancels it, as in a very large library.
private final class EndlessCount: MoveReadinessCatalog {
    private let state = Mutex((hasBegun: false, isOver: false))
    var hasBegun: Bool { state.withLock { $0.hasBegun } }
    var isOver: Bool { state.withLock { $0.isOver } }

    func moveReadiness(
        ofFolder folderID: Int64, at now: Int64, failures: ReadFailures
    ) async throws -> MoveReadiness {
        state.withLock { $0.hasBegun = true }
        defer { state.withLock { $0.isOver = true } }
        try await Task.sleep(for: .seconds(3_600))
        return MoveReadiness()
    }
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func countingEndsWithTheDetails() async throws {
    let count = EndlessCount()
    let library = try await Library { environment in
        var environment = environment
        environment.checkMoveReadiness = CheckMoveReadiness(
            catalog: count, indexer: environment.indexer, clock: environment.clock)
        return environment
    }
    defer { library.remove() }
    let model = library.model
    #expect(!count.hasBegun)
    let details = OffscreenWindow(LibraryDetails(model: model, snapshot: try #require(model.currentSnapshot)) { _ in })
    await waitUntil { count.hasBegun }
    #expect(!count.isOver)
    details.close()
    await waitUntil { count.isOver }
}
#endif
