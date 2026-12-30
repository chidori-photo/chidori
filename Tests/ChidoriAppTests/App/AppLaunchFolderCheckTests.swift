// Covers the scenarios about launch in features/app/folder-open-rescans.feature.
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriApp
@testable import ChidoriServices

private let tripPath = "\(ShuffledBrowser.library)/Trip"

@MainActor
private extension ShuffledBrowser {
    /// Adds `new.jpg` on the NAS. The catalog doesn't know it yet.
    func addNewPhoto(toFolderAt path: String) {
        fileSystem.setListing(
            fileSystem.listing(at: path) + [
                FileEntry(name: "new.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            ],
            at: path)
    }

    func hasNewPhoto(in folder: Folder) throws -> Bool {
        try environment.catalogStore.mediaItems(inFolder: folder.id).contains { $0.displayName == "new.jpg" }
    }

    var showsNewPhoto: Bool {
        get throws {
            try environment.catalogStore.mediaItems(ids: shown).contains { $0.displayName == "new.jpg" }
        }
    }

    /// Opens chidori again and returns once it checks the folder it shows. That goes on
    /// when `gate` is released.
    func relaunchUntilChecking(_ gate: ReadGate) async throws -> Task<Void, Never> {
        try quit()
        fileSystem.resetCalls()
        fileSystem.setBeforeListing { _ in gate.pass() }
        var hasEnded = false
        let model = model
        let launch = Task {
            await model.start()
            hasEnded = true
        }
        await waitUntil { gate.didEnter || hasEnded }
        try #require(gate.didEnter, "the folder is checked")
        return launch
    }
}

/// One after another, because some hold a thread, as `FirstFolderTests` does.
@MainActor
@Suite(.serialized)
struct AppLaunchFolderCheckTests {
    @Test(arguments: [true, false])
    func aPhotoAddedWhileClosedAppearsAfterLaunch(hasSavedPlace: Bool) async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let photo = browser.shown[4]
        browser.model.selectItem(photo)
        browser.model.recordScrollAnchor(
            BrowserScrollAnchor(
                itemID: photo, itemCanonicalKey: try browser.item(photo).path.canonicalKey, offsetX: 0, offsetY: 3),
            for: .grid)
        if !hasSavedPlace {
            try browser.quit()
            browser.stateStore.clear()
        }
        let path = hasSavedPlace ? tripPath : ShuffledBrowser.library
        browser.addNewPhoto(toFolderAt: path)

        let gate = ReadGate()
        defer { gate.release() }
        let launch = try await browser.relaunchUntilChecking(gate)
        let model = browser.model
        func expectPlace() {
            #expect(model.folderContents?.folder?.path.displayPath == (hasSavedPlace ? "Library/Trip" : "Library"))
            #expect(model.selectedItemID == (hasSavedPlace ? photo : nil))
            #expect(model.gridScrollRestore?.anchor.itemID == (hasSavedPlace ? photo : nil))
        }
        // The window and its photos are there before the check has listed anything.
        guard case .ready = model.phase else {
            Issue.record("the window waits for the check")
            return
        }
        #expect(browser.shown.count == (hasSavedPlace ? 12 : 0))
        expectPlace()

        gate.release()
        await launch.value
        #expect(try browser.showsNewPhoto)
        expectPlace()
        #expect(browser.fileSystem.listedPaths == [path])
        #expect(!browser.fileSystem.listedOnMainThread)
    }

    @Test func onlyTheFolderItselfIsCheckedWhenItIncludesSubfolders() async throws {
        let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
        defer { browser.remove() }
        browser.addNewPhoto(toFolderAt: tripPath)
        browser.addNewPhoto(toFolderAt: "\(tripPath)/Day")
        try browser.quit()
        browser.fileSystem.resetCalls()

        await browser.model.start()

        #expect(browser.fileSystem.listedPaths == [tripPath])
        #expect(browser.shown.count == 12 + 5 + 1)
        #expect(try browser.showsNewPhoto)
        #expect(try !browser.hasNewPhoto(in: browser.day))
    }

    @Test func anotherFolderOpenedBeforeTheCheckStartsIsCheckedInstead() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        try await browser.relaunch()
        browser.fileSystem.resetCalls()
        let model = browser.model

        // `Task.immediate` runs each one until it first waits, so the check hasn't
        // started when the user opens a folder.
        let check = Task.immediate { await model.checkFolderShownAtLaunch(using: browser.environment) }
        let opening = Task.immediate { await model.selectFolder(browser.other.id) }
        await check.value
        await opening.value

        #expect(browser.fileSystem.listedPaths == ["\(ShuffledBrowser.library)/Other"])
    }

    /// Then the launch ends before any folder is shown, and has nothing to check.
    @Test func anotherFolderOpenedWhileTheFirstOneLoadsIsChecked() async throws {
        let browser = try await ShuffledBrowser()
        defer { browser.remove() }
        try browser.quit(progressDelay: .milliseconds(1))
        browser.fileSystem.resetCalls()
        let launch = try await browser.startHeld { await $0.start() }
        let model = browser.model
        await waitUntil { model.orderProgress != nil }

        let opening = Task.immediate { await model.selectFolder(browser.other.id) }
        await launch.value
        #expect(model.folderContents == nil && model.isBrowserStateReady)
        browser.catalog.release()
        await opening.value

        #expect(browser.fileSystem.listedPaths == ["\(ShuffledBrowser.library)/Other"])
    }

    @Test(arguments: [false, true])
    func theFolderIsCheckedIfAnotherOneDoesNotOpenBefore(isCanceled: Bool) async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        try await browser.relaunch()
        browser.addNewPhoto(toFolderAt: tripPath)
        browser.fileSystem.resetCalls()
        let model = browser.model
        let gates = (volume: ReadGate(), page: ReadGate())
        defer { [gates.volume, gates.page].forEach { $0.release() } }
        browser.mount.setBeforeLookup { gates.volume.pass() }
        // Without a time limit. Otherwise the check goes on by itself with the last known path.
        var environment = browser.environment
        environment.getVolumeStatus = GetVolumeStatus(
            store: environment.catalogStore, mountResolver: browser.mount, lookup: MountPathLookup(after: { _, _ in }))
        let waiting = environment
        let check = Task.immediate { await model.checkFolderShownAtLaunch(using: waiting) }
        await waitUntil { gates.volume.didEnter }
        // Only the check waits for the volume now.
        browser.mount.setBeforeLookup(nil)

        if isCanceled {
            browser.pages.afterNextItemIDsRead { gates.page.pass() }
            let opening = Task { await model.selectFolder(browser.other.id) }
            await waitUntil { gates.page.didEnter }
            await model.cancelOrder()
            gates.page.release()
            await opening.value
        } else {
            browser.pages.failNextOrderRead()
            await model.selectFolder(browser.other.id)
        }
        #expect(model.browserError == (isCanceled ? nil : .loadFailed))
        #expect(model.selectedFolderID == browser.trip.id)
        #expect(browser.fileSystem.listedPaths.isEmpty)

        gates.volume.release()
        await check.value
        #expect(browser.fileSystem.listedPaths == [tripPath])
        #expect(try browser.showsNewPhoto)
    }

    @Test func anotherSortOrderWhileTheFirstFolderLoadsChecksItOnce() async throws {
        let browser = try await ShuffledBrowser()
        defer { browser.remove() }
        browser.addNewPhoto(toFolderAt: tripPath)
        try browser.quit(progressDelay: .milliseconds(1))
        browser.fileSystem.resetCalls()
        let launch = try await browser.startHeld { await $0.start() }
        let model = browser.model
        await waitUntil { model.orderProgress != nil }

        let sorting = Task.immediate { await model.setFolderSortOrder(.captureDate) }
        browser.catalog.release()
        await launch.value
        await sorting.value
        await model.launchCheck?.value

        #expect(browser.fileSystem.listedPaths == [tripPath])
        #expect(try browser.showsNewPhoto)
    }

    /// The new order and the launch both end by showing the folder. Which comes first is up
    /// to chance above, so this runs the end of each in both orders.
    @Test(arguments: [false, true])
    func whicheverShowsTheFirstFolderLastDoesNotCheckItAgain(isLaunchLast: Bool) async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        if !isLaunchLast {
            try await browser.relaunch()
        }
        browser.fileSystem.resetCalls()
        let model = browser.model

        if isLaunchLast {
            // Trip was opened and checked, and nothing was opened since.
            model.unfinishedLaunch = UnfinishedLaunch(
                savedState: nil, orderAtLaunch: .filename, savedFolder: .unknown,
                selectionGeneration: model.selectionGeneration)
            await model.finishLaunch(using: browser.environment)
            await model.launchCheck?.value
        } else {
            await model.finishOpening(using: browser.environment)
        }

        #expect(browser.fileSystem.listedPaths.isEmpty)
    }

    @Test func aFolderThatAppearsDuringACheckOfAllFoldersIsCheckedAtOnce() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        browser.addNewPhoto(toFolderAt: tripPath)
        try browser.quit()
        let model = browser.model
        browser.pages.failNextOrderRead()
        await model.start()
        try #require(model.browserError == .loadFailed)
        browser.fileSystem.resetCalls()

        // The root folder comes first, and the check doesn't get past it.
        let gate = ReadGate()
        defer { gate.release() }
        browser.fileSystem.setBeforeListing { if $0 == ShuffledBrowser.library { gate.pass() } }
        let check = Task { await model.rescanIndexedFolders() }
        await waitUntil { gate.didEnter }
        await model.loadLibrary(using: browser.environment, refreshing: .folderList)
        #expect(model.folderContents?.folder?.id == browser.trip.id)

        await waitUntil { (try? browser.showsNewPhoto) == true }
        #expect(browser.fileSystem.listedPaths == [tripPath])
        #expect(model.changeChecks?.status != .idle, "the check goes on")

        await model.changeChecks?.stop(.allFolders)
        _ = await check.value
    }

    @Test(arguments: [false, true])
    func aVolumeThatIsNotThereMakesNoFolderStale(goesAwayDuringLaunch: Bool) async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        browser.addNewPhoto(toFolderAt: tripPath)
        // A check that still runs when the volume is back can miss that. The next one finds it.
        try browser.quit(connectionCheckInterval: .milliseconds(5))
        browser.fileSystem.resetCalls()
        let mount = browser.mount
        if goesAwayDuringLaunch {
            // By then, chidori has seen that it is there.
            browser.pages.afterNextItemIDsRead { mount.setPath(nil) }
        } else {
            mount.setPath(nil)
        }
        let model = browser.model
        await model.start()

        #expect(browser.shown.count == 12)
        #expect(browser.fileSystem.listedPaths.isEmpty)
        #expect(try browser.environment.catalogStore.folders().allSatisfy { $0.indexState == .indexed })
        #expect(model.rescanError == nil)

        mount.setPath("/Volumes/Test")
        await model.refreshLibrary()
        await waitUntil { model.recovery == nil }
        #expect(browser.fileSystem.listedPaths == [tripPath])
        #expect(try browser.showsNewPhoto)
    }

    @Test func closingTheWindowDuringTheCheckMakesNoFolderStale() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        browser.addNewPhoto(toFolderAt: tripPath)
        let gate = ReadGate()
        defer { gate.release() }
        let launch = try await browser.relaunchUntilChecking(gate)

        // SwiftUI cancels the window's task.
        launch.cancel()
        gate.release()
        await launch.value

        #expect(try browser.showsNewPhoto)
        #expect(browser.model.folderContents?.folder?.indexState == .indexed)
    }
}
