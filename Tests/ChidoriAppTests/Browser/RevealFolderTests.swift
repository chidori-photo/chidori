// Covers Reveal in Finder for folders and Command-R in
// features/browsing/folder-tree.feature, and the name of the label menu in
// features/browsing/library-window.feature.
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices
@testable import ChidoriApp

private let volumeMessage = "The volume isn't mounted. Mount it in Finder, then try again."
private let stallMessage = "The NAS doesn't answer. Try again later."
private let goneMessage =
    "This folder is no longer where it was. Choose Check for Changes, or check that the volume is mounted."

private struct NoFolders: MediaItemFileProbing {
    func isPresent(atPath path: String) throws -> Bool { true }
    func isFolderPresent(atPath path: String) throws -> Bool { false }
}

/// The made-up library, whose folders are looked for as the test says. Without
/// `timeLimit`, a lookup can take forever.
@MainActor
private func makeRevealModel(
    _ performer: FakeMediaItemActionPerformer,
    volumes: any VolumeMountResolver = FakeMountResolver(path: "/Volumes/Test"),
    files: any MediaItemFileProbing = AlwaysPresentMediaFileProbe(),
    timeLimit: ActionTimeLimit = ActionTimeLimit()
) throws -> AppModel {
    var environment = try PreviewFixtures.makeEnvironment()
    environment.mediaItemActionPerformer = performer
    environment.resolveMediaItemAction = ResolveMediaItemAction(
        store: environment.catalogStore, mountResolver: volumes, fileProbe: files,
        reader: NASReader(maxReads: 1, maxThreads: 4) { timeLimit.schedule($0) },
        lookup: MountPathLookup(after: { timeLimit.schedule($1) })
    )
    return try PreviewFixtures.makeModel(using: environment)
}

@MainActor
private extension AppModel {
    func folderID(_ path: String) throws -> Int64 {
        try #require(folderRows.first { $0.folder.path.displayPath == path }?.folder.id)
    }

    /// Reveal in Finder in the menu that a right-click opens, or nil if it isn't offered.
    func revealItem(_ paths: String...) throws -> OutlineMenuItem? {
        folderMenu(for: try paths.map(folderID)).first { $0.title == "Reveal in Finder" }
    }

    func libraryItem(_ title: String) throws -> NSMenuItem {
        let menu = NSHostingMenu(rootView: LibraryMenuItems(model: self))
        menu.update()
        // The menu would go away with its items at the end of this function.
        let item = try #require(menu.items.first { $0.title == title }, "\(title)")
        item.representedObject = menu
        return item
    }
}

@MainActor
private func choose(_ item: NSMenuItem) throws {
    try #require(item.isEnabled)
    #expect(NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item))
}

private enum FolderMenuPlace: CaseIterable {
    case rightClick, menuBar
}

extension WindowTests {
    @Test(arguments: FolderMenuPlace.allCases)
    fileprivate func revealsAFolderFromItsMenus(place: FolderMenuPlace) async throws {
        let performer = FakeMediaItemActionPerformer()
        let app = await HostedApp(try makeRevealModel(performer))
        defer { app.close() }
        let model = app.model
        let videos = try model.folderID("Library/Videos")
        let open = model.selectedFolderIDs
        try #require(!open.contains(videos))
        switch place {
        case .rightClick:
            // It isn't selected, and stays so.
            let tree = try app.folderTree()
            let row = try #require((0..<tree.numberOfRows).first {
                (tree.item(atRow: $0) as? OutlineNodeBox<Int64>)?.id == videos
            })
            let controller = try #require(tree.delegate as? OutlineTreeController<Int64>)
            let menu = controller.menu(forClickedRow: row)
            try choose(try #require(menu.items.first { $0.title == "Reveal in Finder" }))
            #expect(model.selectedFolderIDs == open)
        case .menuBar:
            model.selectedSource = .folder(videos)
            model.folderContents = nil
            await app.settle()
            try choose(try model.libraryItem("Reveal Folder in Finder"))
        }
        await waitUntil { !performer.revealedFolders.isEmpty }
        #expect(performer.revealedFolders == ["/Volumes/Test/Library/Videos"])
        #expect(performer.performed.isEmpty)
        #expect(model.mediaActionMessage == nil)
    }

    @Test func commandRRevealsThePhotoWhileTheFolderTreeHasTheKeyboard() async throws {
        let performer = FakeMediaItemActionPerformer()
        let app = await HostedApp(try makeRevealModel(performer))
        defer { app.close() }
        let photo = try #require(app.model.selectedItemID)
        try #require(app.window.makeFirstResponder(try app.folderTree()))
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: app.window.windowNumber, context: nil, characters: "r",
            charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15))
        NSApplication.shared.setValue(event, forKey: "currentEvent")
        defer { NSApplication.shared.setValue(nil, forKey: "currentEvent") }
        // macOS asks the menus from left to right.
        let menus = [
            NSHostingMenu(rootView: AnyView(LibraryMenuItems(model: app.model))),
            NSHostingMenu(rootView: AnyView(PhotoMenuItems(model: app.model))),
        ]
        menus.forEach { $0.update() }
        #expect(menus.contains { $0.performKeyEquivalent(with: event) })
        await waitUntil { !performer.performed.isEmpty || !performer.revealedFolders.isEmpty }
        #expect(performer.performed.map(\.item.id) == [photo])
        #expect(performer.performed.map(\.action) == [.revealInFinder])
        #expect(performer.revealedFolders.isEmpty)
    }
}

@MainActor
@Test func revealIsOnlyForOneFolderThatIsThere() throws {
    let model = try makeRevealModel(FakeMediaItemActionPerformer())
    let one = try #require(try model.revealItem("Library/Videos"))
    #expect(one.isEnabled)
    #expect(one.help == nil)
    // Also one that isn't indexed.
    let notIndexed = try #require(model.folderRows.first { $0.folder.indexState == .notIndexed })
    #expect(try model.revealItem(notIndexed.folder.path.displayPath)?.isEnabled == true)
    #expect(try model.revealItem("Library/Old Trips") == nil)
    #expect(try model.revealItem("Library/Videos", "Library/Photos") == nil)

    for (paths, isEnabled) in [
        (["Library/Videos"], true), (["Library/Old Trips"], false), (["Library/Videos", "Library/Photos"], false),
    ] {
        model.selectedFolderIDs = try paths.map(model.folderID)
        #expect(try model.libraryItem("Reveal Folder in Finder").isEnabled == isEnabled, "\(paths)")
    }
}

@MainActor
@Test func revealSaysWhyItIsOff() throws {
    let model = try makeRevealModel(FakeMediaItemActionPerformer())
    model.isPerformingMediaItemAction = true
    let busy = try #require(try model.revealItem("Library/Videos"))
    #expect(!busy.isEnabled)
    #expect(busy.help == "chidori is still busy with another file or folder.")
    model.isPerformingMediaItemAction = false

    model.selectedSource = .folder(try model.folderID("Library/Videos"))
    try #require(model.isLeavingFolder)
    let opening = try #require(try model.revealItem("Library/Videos"))
    #expect(!opening.isEnabled)
    #expect(opening.help == "A folder is still opening.")
    #expect(try !model.libraryItem("Reveal Folder in Finder").isEnabled)
}

private enum StalledPart: CaseIterable {
    case volume, folder
}

@MainActor
@Test(.timeLimit(.minutes(4)), arguments: StalledPart.allCases)
private func revealGivesUpWhenTheNASDoesNotAnswer(stalled: StalledPart) async throws {
    let performer = FakeMediaItemActionPerformer()
    let nas = StallingLookup()
    defer { nas.end() }
    let timeLimit = ActionTimeLimit()
    let model = try stalled == .volume
        ? makeRevealModel(performer, volumes: nas.mountResolver, timeLimit: timeLimit)
        : makeRevealModel(performer, files: nas, timeLimit: timeLimit)
    let videos = try model.folderID("Library/Videos")

    try #require(model.canRevealFolder([videos]))
    let first = Task { await model.revealFolder(videos) }
    await waitUntil { nas.hasStarted && timeLimit.isRunning }
    #expect(!model.canRevealFolder([videos]))
    #expect(!model.canPerformMediaItemAction(.revealInFinder))
    timeLimit.pass()
    await first.value
    #expect(model.mediaActionMessage == "“Videos”: \(stallMessage)")
    #expect(performer.revealedFolders.isEmpty)

    nas.end()
    try #require(model.canRevealFolder([videos]))
    await model.revealFolder(videos)
    #expect(performer.revealedFolders == ["/Volumes/Test/Library/Videos"])
    #expect(model.mediaActionMessage == nil)
}

@MainActor
@Test func revealSaysWhyAFolderIsNotFound() async throws {
    let performer = FakeMediaItemActionPerformer()
    let unmounted = try makeRevealModel(performer, volumes: FakeMountResolver(path: nil))
    await unmounted.revealFolder(try unmounted.folderID("Library/Videos"))
    #expect(unmounted.mediaActionMessage == "“Videos”: \(volumeMessage)")

    let gone = try makeRevealModel(performer, files: NoFolders())
    await gone.revealFolder(try gone.folderID("Library/Videos"))
    #expect(gone.mediaActionMessage == "“Videos”: \(goneMessage)")
    #expect(performer.revealedFolders.isEmpty)
}

private enum GoingOn: CaseIterable {
    case openFolder, selectPhoto
}

@MainActor
@Test(.timeLimit(.minutes(4)), arguments: GoingOn.allCases)
private func revealEndsWhenIGoOn(how: GoingOn) async throws {
    let performer = FakeMediaItemActionPerformer()
    let nas = StallingLookup()
    defer { nas.end() }
    let model = try makeRevealModel(performer, files: nas)
    let (videos, photos) = (try model.folderID("Library/Videos"), try model.folderID("Library/Photos"))

    try #require(model.canRevealFolder([videos]))
    let command = Task { await model.revealFolder(videos) }
    await waitUntil { nas.hasStarted }
    #expect(!model.canRevealFolder([photos]))
    switch how {
    case .openFolder:
        await model.selectFolder(videos)
    case .selectPhoto:
        let other = try #require(model.folderContents?.snapshot.itemIDs.first { $0 != model.selectedItemID })
        model.selectItem(other)
    }
    try #require(model.canRevealFolder([photos]))
    await model.revealFolder(photos)
    nas.end()
    await command.value
    #expect(performer.revealedFolders == ["/Volumes/Test/Library/Photos"])
    #expect(model.mediaActionMessage == nil)
}

@MainActor
@Test(.timeLimit(.minutes(4))) func revealGoesOnWhenAFilterHidesTheActivePhoto() async throws {
    let performer = FakeMediaItemActionPerformer()
    let nas = StallingLookup()
    defer { nas.end() }
    let model = try makeRevealModel(performer, files: nas)
    let videos = try model.folderID("Library/Videos")
    let active = model.selectedItemID

    let command = Task { await model.revealFolder(videos) }
    await waitUntil { nas.hasStarted }
    model.setFilter(MediaFilter(labels: [.purple]))
    await waitUntil { model.selectedItemID != active }
    try #require(model.selectedItemID != active)
    nas.end()
    await command.value
    #expect(performer.revealedFolders == ["/Volumes/Test/Library/Videos"])
}

@MainActor
@Test func labelMenuSaysWhatItIsAbout() throws {
    let model = try makeRevealModel(FakeMediaItemActionPerformer())
    let one = [try model.folderID("Library/Videos")]
    let three = try ["Library/Photos", "Library/Videos", "Library/Archive"].map(model.folderID)
    for (ids, inContextMenu, inLibraryMenu) in [
        (one, "Color Label", "Folder Color Label"),
        (three, "Color Label for 3 Folders", "Color Label for 3 Folders"),
    ] {
        #expect(model.folderMenu(for: ids).contains { $0.title == inContextMenu && !$0.submenu.isEmpty })
        model.selectedFolderIDs = ids
        #expect(try model.libraryItem(inLibraryMenu).submenu != nil)
    }
    model.isUpdatingLabel = true
    let saving = try #require(model.folderMenu(for: one).first { $0.title == "Color Label" })
    #expect(!saving.isEnabled)
    #expect(saving.help == "Another color label is still being saved.")
}
#endif
