// Scenarios: features/app/startup-shell.feature
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let updating = "Updating your catalog…"
private let opening = "Opening your library…"

/// The window while chidori opens. Nothing goes on until the test lets it.
@MainActor
private final class SlowStart {
    enum Upgrade { case none, atOnce, late }

    let model: AppModel
    let app: HostedApp
    private let launched: LaunchedApp
    private let directory: URL
    private let announcements = RecordedAnnouncements()
    private let second = AppTestGate()
    private let lateUpgrade = AppTestGate()
    private let catalog = AppTestGate()
    private let library = ReadGate()
    private let reported = OpenCounter()
    private let opensOnMainThread = OpenCounter()

    init(_ upgrade: Upgrade) async throws {
        directory = try makeTemporaryDirectory()
        var environment = try makeTestEnvironment(databaseURL: directory.appendingPathComponent("catalog.sqlite"))
        try addLibraryRoot(to: environment)
        let folders = BrowserReadProbe(base: environment.catalogStore)
        folders.afterNextFolderListRead { [library] in library.pass() }
        environment.getLibraryFolders = GetLibraryFolders(store: folders)

        let passed = OpenCounter()
        self.passed = passed
        model = AppModel(
            pauseBeforeOpeningText: { @MainActor [second] in
                await second.wait()
                passed.increment()
            },
            scheduledRescansEnabled: false)
        model.openEnvironment = { [environment, lateUpgrade, catalog, reported, opensOnMainThread] willUpgrade in
            guard !Thread.isMainThread else {
                // Waiting here would stop the test for good.
                opensOnMainThread.increment()
                return environment
            }
            if upgrade == .late { lateUpgrade.blockUntilOpen() }
            if upgrade != .none { willUpgrade() }
            reported.increment()
            catalog.blockUntilOpen()
            return environment
        }
        app = await HostedApp(model)
        launched = LaunchedApp(model)
        if upgrade != .late { await waitForReport() }
        #expect(opensOnMainThread.value == 0, "the window couldn't be moved")
    }

    private let passed: OpenCounter

    private func waitForReport() async {
        await waitUntil { [reported, opensOnMainThread] in reported.value + opensOnMainThread.value > 0 }
        await app.settle()
    }

    func close() {
        [second, lateUpgrade, catalog].forEach { $0.open() }
        library.release()
        app.close()
        launched.quit()
        announcements.stop()
        try? FileManager.default.removeItem(at: directory)
    }

    func letASecondPass() async {
        second.open()
        await waitUntil { [passed] in passed.value == 1 }
        await app.settle()
    }

    func beginLateUpgrade() async {
        lateUpgrade.open()
        await waitForReport()
    }

    /// Returns while the library is being read.
    func finishCatalog() async {
        catalog.open()
        await waitUntil { [library] in library.didEnter }
        await app.settle()
    }

    func finishLibrary() async {
        library.release()
        await waitUntil { [model] in model.isCatalogOpen }
        await app.settle()
    }

    /// What VoiceOver finds in the window, from element to element.
    func names() throws -> [String] { try app.namesInVoiceOverOrder() }

    func said() async -> [String] { await announcements.said(in: app) }

    func spinner() throws -> NSRect {
        let spinner = try #require(app.views(NSProgressIndicator.self).first)
        return spinner.convert(spinner.bounds, to: nil)
    }
}

extension WindowTests {
    @MainActor @Suite struct OpeningTextTests {
        @Test(arguments: [(SlowStart.Upgrade.atOnce, updating), (.none, opening)])
        fileprivate func aSlowStartSaysWhatItDoesUntilTheLibraryIsThere(
            upgrade: SlowStart.Upgrade, text: String
        ) async throws {
            let start = try await SlowStart(upgrade)
            defer { start.close() }
            let spinner = try start.spinner()
            #expect(try !start.names().contains(text), "not in the first second")
            #expect(await start.said() == [])

            await start.letASecondPass()
            #expect(try start.names() == [text], "and nothing else about the spinner")
            #expect(try start.spinner() == spinner)
            #expect(await start.said() == [text])
            #expect(start.model.canQuit { _ in })

            await start.finishCatalog()
            #expect(try start.names() == [text], "while the library is read")
            #expect(try start.spinner() == spinner)

            await start.finishLibrary()
            #expect(try !start.names().contains(text))
            #expect(await !start.said().contains { $0.contains(text) }, "once is enough")
        }

        @Test func aFastStartShowsNoText() async throws {
            let start = try await SlowStart(.atOnce)
            defer { start.close() }
            await start.finishCatalog()
            await start.finishLibrary()
            await start.letASecondPass()
            #expect(start.model.openingText == nil)
            #expect(await !start.said().contains { $0.contains(updating) || $0.contains(opening) })
        }

        @Test func anUpgradeThatIsDoneIsNotNamed() async throws {
            let start = try await SlowStart(.atOnce)
            defer { start.close() }
            await start.finishCatalog()
            await start.letASecondPass()
            #expect(try start.names() == [opening])
        }

        @Test func aLateUpgradeChangesTheTextOnlyOnce() async throws {
            let start = try await SlowStart(.late)
            defer { start.close() }
            await start.letASecondPass()
            #expect(try start.names() == [opening])
            #expect(await start.said() == [opening])
            await start.beginLateUpgrade()
            #expect(try start.names() == [updating])
            #expect(await start.said() == [updating])
            await start.finishCatalog()
            #expect(try start.names() == [updating])
            #expect(await start.said() == [])
        }

        /// The fade stops right after it began, so without Reduce Motion there is no text yet.
        @Test(
            .enabled("macOS draws no windows while the display sleeps") { PretendWindow.canBePictured },
            .timeLimit(.minutes(5)), arguments: [false, true]
        )
        func theTextFadesInUnlessMotionIsReduced(isReduced: Bool) async throws {
            let start = try await SlowStart(.atOnce)
            defer { start.close() }
            let before = (Motion.timeScale, Motion.isReduced)
            defer { (Motion.timeScale, Motion.isReduced) = before }
            (Motion.timeScale, Motion.isReduced) = ((Motion.stopped, Motion.stopped), { isReduced })
            await start.letASecondPass()
            let spinner = try start.spinner()
            let window = start.app.window
            var picture = try await window.picture(showing: [])
            // A new window is empty at first.
            while picture.contrast(in: spinner) < 1.2 {
                picture = try await window.picture(showing: [])
            }
            // All of the window's middle below the spinner.
            let text = NSRect(x: spinner.midX - 100, y: spinner.minY - 40, width: 200, height: 38)
            #expect((picture.contrast(in: text) > 4.5) == isReduced)
        }
    }
}
#endif
