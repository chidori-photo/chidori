// Covers what the window does with a check of chosen folders in features/app/check-folder.feature.
// `ChosenFolderTurnsTests` has the rules for running one.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let libraryPath = "/Volumes/Test/Library"

/// Library has Italy (with Rome inside), Spain and New. All but New are indexed.
@MainActor
private struct Library {
    let directory: URL
    let fileSystem: FakeFileSystem
    let mountResolver = MutableMountResolver("/Volumes/Test")
    let environment: AppEnvironment
    let model: AppModel

    init() async throws {
        directory = try makeTemporaryDirectory()
        fileSystem = FakeFileSystem([
            libraryPath: ["Italy", "Spain", "New"].map { FileEntry(name: $0, kind: .directory) },
            libraryPath + "/Italy": [FileEntry(name: "Rome", kind: .directory), Self.photo("i.jpg")],
            libraryPath + "/Italy/Rome": [Self.photo("r.jpg")],
            libraryPath + "/Spain": [Self.photo("s.jpg")],
            libraryPath + "/New": [Self.photo("n.jpg")],
        ])
        let environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: fileSystem,
            mountResolver: mountResolver
        )
        self.environment = environment
        try addLibraryRoot(to: environment)
        model = AppModel(
            openEnvironment: { environment },
            pollInterval: .milliseconds(5),
            scheduledRescansEnabled: false,
            pauseBeforeContinuing: { try await Task.sleep(for: .milliseconds(1)) }
        )
        await model.start()
        _ = await model.listSubfolders(of: try id("Library"))
        await model.indexFolders([try id("Library/Italy"), try id("Library/Spain")])
        model.dismissFinishedIndexing()
        fileSystem.resetCalls()
    }

    static func photo(_ name: String) -> FileEntry {
        FileEntry(name: name, kind: .regularFile, fileSize: 100, modifiedAt: 1_000)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    func id(_ path: String) throws -> Int64 {
        try #require(model.folderRows.first { $0.folder.path.displayPath == path }?.folder.id)
    }

    /// The item in the menu that a right-click on these folders opens.
    func item(_ paths: String...) throws -> OutlineMenuItem? {
        model.folderMenu(for: try paths.map(id)).first { $0.title.hasPrefix("Check") }
    }

    /// Chooses it there, and returns once the window knows that the check has started.
    func startCheck(_ path: String) async throws {
        let item = try #require(try item(path))
        try #require(item.isEnabled)
        item.action()
        await waitUntil { model.isCheckingFolders }
    }

    var menuBarItem: LibraryMenuItem? {
        model.libraryMenu.joined().first { $0.title.hasPrefix("Check") && $0.title.hasSuffix("for Changes")
            && $0.title != "Check for Changes" }
    }

    var listed: [String] {
        fileSystem.listedPaths.map { String($0.dropFirst("/Volumes/Test/".count)) }
    }

    /// Holds up each listing until the gate opens.
    func hold() -> AppTestGate {
        let gate = AppTestGate()
        fileSystem.setBeforeListing { _ in gate.blockUntilOpen() }
        return gate
    }
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func aRightClickChecksTheFolderAndSaysWhatItFound() async throws {
    let library = try await Library()
    defer { library.remove() }
    let model = library.model
    await model.selectFolder(try library.id("Library/Spain"))
    library.fileSystem.resetCalls()
    library.fileSystem.setListing(
        ["r.jpg", "1.jpg", "2.jpg"].map(Library.photo), at: libraryPath + "/Italy/Rome")
    library.fileSystem.setListing([FileEntry(name: "Rome", kind: .directory)], at: libraryPath + "/Italy")

    let item = try #require(try library.item("Library/Italy"))
    #expect(item.title == "Check Folder for Changes" && item.isEnabled && item.help == nil)
    item.action()
    await waitUntil { model.shownCheck.result != nil && !model.isCheckingFolders }
    #expect(Set(library.listed) == ["Library/Italy", "Library/Italy/Rome"])
    #expect(model.shownCheck.result?.text
        == "Checked “Italy”: 2\u{A0}new\u{A0}photos, 1\u{A0}missing. If photos were moved to another folder, check that one too.")
    #expect(model.spokenText?.text == model.shownCheck.result?.text)
    #expect(model.selectedFolderID == (try library.id("Library/Spain")))
    #expect(model.rescanError == nil)
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func theLibraryMenuChecksAllSelectedFolders() async throws {
    let library = try await Library()
    defer { library.remove() }
    let model = library.model
    await model.selectFolders([try library.id("Library/Italy"), try library.id("Library/Spain")])
    library.fileSystem.resetCalls()
    let item = try #require(library.menuBarItem)
    #expect(item.title == "Check 2 Folders for Changes")
    model.perform(try #require(item.control))
    await waitUntil { model.shownCheck.result != nil }
    #expect(Set(library.listed) == ["Library/Italy", "Library/Italy/Rome", "Library/Spain"])
    #expect(model.shownCheck.result?.text == "Checked 2\u{A0}folders: no changes.")
    #expect(model.shownCheck.result?.kind == .note)
}

@MainActor
@Test func checkingIsOnlyOfferedWhereItCanFindSomething() async throws {
    let library = try await Library()
    defer { library.remove() }
    let model = library.model
    #expect(try library.item("Library/New") == nil)
    #expect(try library.item("Library/Italy/Rome") != nil)
    // Both would do the same as checking Italy alone.
    #expect(try library.item("Library/Italy", "Library/New")?.title == "Check Folder for Changes")
    await model.selectFolder(try library.id("Library/New"))
    #expect(library.menuBarItem?.title == "Check Folder for Changes" && library.menuBarItem?.control == nil)

    // Everything is inside the root folder, so for that it is the check of all folders.
    #expect(try library.item("Library")?.title == "Check Folder for Changes")
    #expect(model.folderList.checkAction(for: [try library.id("Library"), try library.id("Library/Italy")])
        == .checkForChanges)

    library.fileSystem.setListing([FileEntry(name: "New", kind: .directory)], at: libraryPath)
    library.fileSystem.setFailure(.notFound, at: libraryPath + "/Italy")
    library.fileSystem.setFailure(.notFound, at: libraryPath + "/Italy/Rome")
    await model.checkFolders([try library.id("Library/Italy")])
    #expect(model.folderList.known([try library.id("Library/Italy")]).first?.isMissing == true)
    // It can be back. What is inside it is only looked for once it is.
    #expect(try library.item("Library/Italy") != nil)
    #expect(try library.item("Library/Italy/Rome") == nil)
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func thereIsOneCheckOfChosenFoldersAtATime() async throws {
    let library = try await Library()
    defer { library.remove() }
    let model = library.model
    let gate = library.hold()
    defer { gate.open() }
    try await library.startCheck("Library/Italy")
    await waitUntil { model.folderCheck == .folders("“Italy”") && model.isScheduledRescanning }
    #expect(model.librarySubtitle == "Checking “Italy” for changes")
    let status = try #require(model.libraryStatus)
    #expect(status.activity == "Checking “Italy” for changes")
    #expect(status.controls == [.stopFolderCheck])
    #expect(!model.canPerform(.start(.checkForChanges)))
    let item = try #require(try library.item("Library/Spain"))
    #expect(!item.isEnabled)
    #expect(item.help == "chidori is already checking “Italy” for changes. Try again when it's done.")

    model.perform(.stopFolderCheck)
    await waitUntil { !model.isCheckingFolders }
    gate.open()
    // The user knows that they stopped it.
    #expect(model.shownCheck.result == nil)
    #expect(try library.item("Library/Spain")?.isEnabled == true)
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func duringAnIndexJobTheCheckComesNext() async throws {
    let library = try await Library()
    defer { library.remove() }
    let model = library.model
    let gate = library.hold()
    defer { gate.open() }
    let new = try library.id("Library/New")
    let indexing = Task { await model.indexFolders([new]) }
    await waitUntil { model.currentSnapshot?.coverage?.activeJob?.status == .running }
    let item = try #require(try library.item("Library/Italy"))
    #expect(item.isEnabled)
    #expect(item.help == "This comes next, once indexing is done or paused.")
    item.action()
    await waitUntil { model.folderCheck == .folders("“Italy”") }
    let status = try #require(model.libraryStatus)
    #expect(status.next == "Checking “Italy” for changes comes next")
    #expect(status.controls == [.pause, .stopFolderCheck])
    #expect(library.listed.isEmpty)

    gate.open()
    await indexing.value
    await waitUntil { model.shownCheck.result != nil }
    #expect(library.listed.first == "Library/New")
    #expect(Set(library.listed.dropFirst()) == ["Library/Italy", "Library/Italy/Rome"])
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func withoutTheVolumeTheCheckSaysWhyItIsOff() async throws {
    let library = try await Library()
    defer { library.remove() }
    let model = library.model
    let gate = library.hold()
    defer { gate.open() }
    try await library.startCheck("Library/Italy")
    await waitUntil { model.isScheduledRescanning }
    library.mountResolver.setPath(nil)
    library.fileSystem.setFailure(.unavailable, at: libraryPath + "/Italy")
    gate.open()
    await waitUntil { !model.isCheckingFolders }
    #expect(model.rescanError?.isVolumeAvailabilityError == true)
    #expect(model.shownCheck.result == nil)

    await model.refreshLibrary()
    let item = try #require(try library.item("Library/Italy"))
    #expect(!item.isEnabled)
    #expect(item.help == "The volume isn't mounted. Mount it in Finder, then try again.")
}

/// Nobody looked at them, so the message doesn't say that nothing changed there.
@MainActor
@Test(.timeLimit(.minutes(5)))
func foldersThatCouldNotBeReadAreInTheMessage() async throws {
    let library = try await Library()
    defer { library.remove() }
    let model = library.model
    func check(_ path: String) async throws -> String? {
        await model.checkFolders([try library.id(path)])
        #expect(model.shownCheck.result?.kind == .problem)
        #expect(model.spokenText?.text == model.shownCheck.result.map { "Problem: " + $0.text })
        return model.shownCheck.result?.text
    }
    library.fileSystem.setFailure(.permissionDenied, at: libraryPath + "/Italy/Rome")
    #expect(try await check("Library/Italy/Rome") == "“Rome” couldn't be read.")
    #expect(try await check("Library/Italy") == "Checked “Italy”: no changes. “Rome” couldn't be read.")
    library.fileSystem.setFailure(.permissionDenied, at: libraryPath + "/Italy")
    #expect(try await check("Library/Italy") == "2\u{A0}folders couldn't be read.")
}

/// It is named also if it is gone from the list by the time that the message comes, because nothing was
/// in it.
@MainActor
@Test(.timeLimit(.minutes(5)))
func aChosenFolderThatIsMissingIsNamedInTheMessage() async throws {
    let library = try await Library()
    defer { library.remove() }
    let model = library.model
    library.fileSystem.setListing([], at: libraryPath + "/New")
    let new = try library.id("Library/New")
    let folders = model.folderList.known([new])
    await model.indexFolders([new])
    model.dismissFinishedIndexing()
    library.fileSystem.setListing(["Spain"].map { FileEntry(name: $0, kind: .directory) }, at: libraryPath)
    library.fileSystem.setFailure(.notFound, at: libraryPath + "/New")
    library.fileSystem.setFailure(.notFound, at: libraryPath + "/Italy")
    await model.checkFolders([new])
    #expect(model.folderList.known([new]).isEmpty)
    #expect(model.shownCheck.result?.text == "“New” is missing.")
    // The same if its photos were all recognized in another folder.
    var report = FolderCheckReport(folderIDs: [new], checkedFolderCount: 0)
    report.movedCount = 2
    report.missingFolders = folders
    await model.showCheck(.checkedFolders(report))
    #expect(model.shownCheck.result?.text == "Checked “New”: 2\u{A0}moved\u{A0}photos. “New” is missing.")
    await model.checkFolders([try library.id("Library/Italy")])
    #expect(model.shownCheck.result?.text
        == "“Italy” is missing. If photos were moved to another folder, check that one too.")
}

/// A paused job doesn't keep folders from being checked, unlike a running one.
@MainActor
@Test(.timeLimit(.minutes(5)))
func whileIndexingIsPausedTheCheckStartsAtOnce() async throws {
    let library = try await Library()
    defer { library.remove() }
    let model = library.model
    let jobGate = library.hold()
    let indexing = Task { await model.indexFolders([try library.id("Library/New")]) }
    await waitUntil { model.currentSnapshot?.coverage?.activeJob?.status == .running }
    model.perform(.pause)
    _ = try await indexing.value
    jobGate.open()
    let gate = library.hold()
    defer { gate.open() }
    let item = try #require(try library.item("Library/Italy"))
    #expect(item.isEnabled && item.help == nil)
    item.action()
    await waitUntil { model.isScheduledRescanning }
    #expect(model.librarySubtitle == "Checking “Italy” for changes")
    let status = try #require(model.libraryStatus)
    #expect(status.activity == "Checking “Italy” for changes" && status.obstacle == "Indexing is paused")
    #expect(status.controls == [.resume, .abandon, .stopFolderCheck])
    gate.open()
    await waitUntil { model.shownCheck.result != nil }
    #expect(model.currentSnapshot?.coverage?.activeJob?.status == .interrupted)
}

/// A new check replaces the message of the last one.
@MainActor
@Test(.timeLimit(.minutes(5)))
func theResultStaysUntilItIsDismissedOrTheNextCheckStarts() async throws {
    let library = try await Library()
    defer { library.remove() }
    let model = library.model
    await model.checkFolders([try library.id("Library/Italy")])
    let window = OffscreenWindow(
        LibraryMessages(model: model, snapshot: try #require(model.currentSnapshot)).frame(width: 720))
    defer { window.close() }
    #expect(window.spokenNames(.button).contains("Dismiss Result of the Check"))
    await model.refreshLibrary()
    #expect(model.shownCheck.result != nil)
    model.shownCheck.dismissResult()
    #expect(model.shownCheck.result == nil)

    await model.checkFolders([try library.id("Library/Italy")])
    let gate = library.hold()
    defer { gate.open() }
    try await library.startCheck("Library/Spain")
    await waitUntil { model.folderCheck == .folders("“Spain”") }
    #expect(model.shownCheck.result == nil)
    gate.open()
    await waitUntil { !model.isCheckingFolders }
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func checkForChangesTakesTheResultAway() async throws {
    let library = try await Library()
    defer { library.remove() }
    let model = library.model
    await model.checkFolders([try library.id("Library/Spain")])
    #expect(model.shownCheck.result != nil)
    #expect(await model.rescanIndexedFolders())
    #expect(model.shownCheck.result == nil)
}

/// The scenario is "Check for Changes begins with the folder I see" in
/// features/app/scheduled-rescans.feature.
@MainActor
@Test(.timeLimit(.minutes(5)), arguments: [false, true])
func checkForChangesBeginsWithTheOpenFolder(showsSubfolders: Bool) async throws {
    let library = try await Library()
    defer { library.remove() }
    let model = library.model
    // Italy and Rome in it were checked last, so without this it would be their turn after Spain.
    await model.checkFolders([try library.id("Library/Italy")])
    await model.selectFolder(try library.id("Library/Italy"))
    await model.setShowsSubfolders(showsSubfolders)
    library.fileSystem.resetCalls()
    #expect(await model.rescanIndexedFolders())
    #expect(library.listed == (showsSubfolders
        ? ["Library/Italy", "Library/Italy/Rome", "Library/Spain"]
        : ["Library/Italy", "Library/Spain", "Library/Italy/Rome"]))
}
