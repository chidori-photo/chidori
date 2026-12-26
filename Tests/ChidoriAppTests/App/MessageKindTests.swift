// Rule: Each message says what kind it is in features/browsing/library-window.feature.
#if DEBUG
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@Test func eachKindHasASymbolOfItsOwn() {
    #expect(MessageKind.allCases.map(\.symbol) == [
        "exclamationmark.octagon", "externaldrive.badge.xmark", "exclamationmark.triangle", "clock", "info.circle",
        "checkmark.circle",
    ])
}

@Test func voiceOverAlwaysSaysThatItIsAProblemOrANote() {
    #expect(MessageKind.danger.spoken("The catalog is damaged.") == "Urgent: The catalog is damaged.")
    #expect(MessageKind.problem.spoken("Couldn't sort the photos.") == "Problem: Couldn't sort the photos.")
    #expect(MessageKind.note.spoken("Nothing changed, because it has no label.")
        == "Note: Nothing changed, because it has no label.")
    #expect(MessageKind.problem.spoken("3 names exist in two spellings") == "Problem: 3 names exist in two spellings")
    #expect(MessageKind.problem.spoken("Nothing was undone, because the change before failed.")
        == "Problem: Nothing was undone, because the change before failed.")
    // A name can have any words and quotation marks in it.
    #expect(MessageKind.problem.spoken("No permission to open “12” singles, don't sell”.")
        == "Problem: No permission to open “12” singles, don't sell”.")
    #expect(MessageKind.note.spoken("This folder isn't indexed yet.") == "Note: This folder isn't indexed yet.")
    #expect(MessageKind.done.spoken("Indexing is done: 1 folder.") == "Indexing is done: 1 folder.")
}

/// What VoiceOver reads for each message, from the first to the last one.
@MainActor
private func spokenMessages(_ model: AppModel) throws -> [String] {
    let window = OffscreenWindow(LibraryMessages(model: model, snapshot: try #require(model.currentSnapshot)))
    defer { window.close() }
    return window.spokenNames(.staticText)
}

private let damaged = CatalogBackupStatus(folder: nil, isCatalogDamaged: true)

@MainActor
@Test func theMostImportantMessageComesFirst() throws {
    let away = PreviewFixtures.makeNotIndexedModel(volume: .unavailable)
    away.finishedIndexing = IndexingReport(jobID: 1, processedFolderCount: 1, indexedMediaCount: 0, photoAndVideoCount: 0)
    away.labelError = .failed
    away.sortError = .notChanged(.sorting)
    away.catalogBackupStatus = damaged
    #expect(try spokenMessages(away) == [
        "Urgent: \(CatalogBackupText.damaged(damaged))",
        LibrarySummaryText.volumeText(.unavailable),
        "Problem: \(AppModel.LabelActionError.failed.userMessage)",
        "Problem: \(AppModel.SortActionError.notChanged(.sorting).userMessage)",
        "Note: Not indexed yet.",
        "Indexing is done: 1 folder without photos or videos.",
    ])

    let indexing = PreviewFixtures.makeNotIndexedModel(job: .running)
    indexing.isIndexing = true
    indexing.labelError = .failed
    let texts = try spokenMessages(indexing)
    #expect(texts.count == 3)
    #expect(texts.first == "Problem: \(AppModel.LabelActionError.failed.userMessage)")
    #expect(texts.dropFirst().first == LibrarySummaryText.waitForJobText(isIndexing: true, hasFailed: false))
    #expect(texts.last?.hasPrefix("Note: Not indexed yet.") == true)
}

/// It goes on by itself too, but has a spinner in place of the symbol.
@MainActor
@Test func anOrderThatTakesAWhileComesAfterProblems() async throws {
    let model = PreviewFixtures.makeModel()
    model.finishedIndexing = IndexingReport(jobID: 1, processedFolderCount: 1, indexedMediaCount: 0, photoAndVideoCount: 0)
    model.labelError = .failed
    model.orderProgress = .shuffling
    let window = OffscreenWindow(LibraryMessages(model: model, snapshot: try #require(model.currentSnapshot)))
    defer { window.close() }
    // It shows itself only after a moment.
    await waitUntil { window.spokenNames(.button).contains(OrderProgress.shuffling.cancel) }
    #expect(window.spokenNames(.button)
        == ["Dismiss Label Message", OrderProgress.shuffling.cancel, "Dismiss Indexing Message"])
}

@MainActor
@Test func aRequestThatWasAlreadyMetIsANoteAndNotAProblem() throws {
    let model = PreviewFixtures.makeModel()
    model.indexingError = .jobAlreadyActive
    model.rootFolderError = .rootAlreadyExists
    model.labelError = .failed
    let running = "Note: Indexing is already queued or running."
    let texts = try spokenMessages(model)
    #expect(texts.first == "Problem: \(AppModel.LabelActionError.failed.userMessage)")
    #expect(texts.contains(running))
    #expect(texts.contains("Note: \(AppModel.RootFolderActionError.rootAlreadyExists.userMessage)"))
    model.indexingError = .busy
    #expect(try spokenMessages(model).contains("Problem: \(AppModel.IndexingActionError.busy.userMessage)"))
}

@MainActor
@Test func aDamagedCatalogCantBeDismissed() throws {
    let model = PreviewFixtures.makeModel()
    model.catalogBackupStatus = damaged
    let window = OffscreenWindow(LibraryMessages(model: model, snapshot: try #require(model.currentSnapshot)))
    defer { window.close() }
    #expect(window.spokenNames(.staticText).first?.hasPrefix("Urgent: ") == true)
    #expect(window.spokenNames(.button) == ["Show Backups in Finder", "How to Restore"])
    #expect(!window.press(.escape))
}

extension WindowTests {
    @Test func voiceOverSaysTheDangerBeforeOtherNews() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel())
        defer { app.close() }
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        _ = await announcements.said(in: app)
        let danger = "Urgent: \(CatalogBackupText.damaged(damaged))"

        app.model.say("Sorted by capture date")
        await app.settle()
        app.model.labelError = .failed
        app.model.labelErrorSequence += 1
        await app.settle()
        app.model.catalogBackupStatus = damaged
        #expect(await announcements.said(in: app)
            == ["\(danger) Sorted by capture date. Problem: \(AppModel.LabelActionError.failed.userMessage)"])

        // It is known by now, also if another backup is the newest.
        app.model.catalogBackupStatus?.lastBackup = .now
        #expect(await announcements.said(in: app) == [])
    }

    @Test func voiceOverSaysOnlyWhatIsNewAboutTheBackups() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel())
        defer { app.close() }
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        _ = await announcements.said(in: app)
        let full = "The catalog couldn't be backed up. There isn't enough space on the NAS. Free some space, then try again."
        var status = CatalogBackupStatus(folder: PreviewFixtures.backupFolder, failure: .nasFull)
        app.model.catalogBackupStatus = status
        #expect(await announcements.said(in: app) == ["Problem: \(full)"])

        status.iCloud = ICloudCopyStatus(isOn: true, lastCopy: .now, upload: .iCloudFull)
        app.model.catalogBackupStatus = status
        #expect(await announcements.said(in: app) == ["Problem: \(try #require(CatalogBackupText.iCloudProblem(status.iCloud)))"])
        #expect(app.model.catalogBackupNotice?.hasPrefix(full) == true, "both are still shown")

        status.iCloud = ICloudCopyStatus()
        app.model.catalogBackupStatus = status
        #expect(await announcements.said(in: app) == [])
    }
}
#endif
