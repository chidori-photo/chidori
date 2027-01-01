// Covers "A change finds the catalog damaged" in features/catalog/catalog-backup.feature, "If the
// catalog can't be changed, I read why" in features/collections/smart-collections.feature, and "A name
// that couldn't be saved" in features/labeling/own-label-names.feature.
#if DEBUG
import Foundation
import GRDB
import Observation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp
@testable import ChidoriPersistence

private let danger = "The catalog is damaged. Restore the newest backup before you go on, because it won't have what you add now."

private let texts: [OwnChangeInTheApp: String] = [
    .label: "The catalog is damaged, so no color label changed.",
    .rating: "The catalog is damaged, so no rating changed.",
    .addKeyword: "“Boats” wasn't added. The catalog is damaged.",
    .removeKeyword: "“Family” wasn't removed. The catalog is damaged.",
    .renameKeyword: "The catalog is damaged.",
    .moveKeyword: "“Family” wasn't moved. The catalog is damaged.",
    .deleteKeyword: "The catalog is damaged.",
    .undo: "Couldn't undo “Set Red Label”, because the catalog is damaged.",
    .redo: "Couldn't redo “Set Red Label”, because the catalog is damaged.",
    .folderLabel: "The catalog is damaged, so the folder's color label didn't change.",
    .saveFilter: "Couldn't save the smart collection “Red”. The catalog is damaged.",
    .newCollection: "Couldn't save the smart collection. The catalog is damaged.",
    .changeCollection: "Couldn't save the smart collection. The catalog is damaged.",
    .duplicateCollection: "Couldn't duplicate the smart collection “Winter”. The catalog is damaged.",
    .moveCollection: "“Winter” wasn't moved. The catalog is damaged.",
    .renameCollection: "Couldn't save the name. The catalog is damaged.",
    .deleteCollection: "Couldn't delete the smart collection “Winter”. The catalog is damaged.",
    .newCollectionFolder: "Couldn't make the collection folder. The catalog is damaged.",
    .moveCollectionFolder: "“Trips” wasn't moved. The catalog is damaged.",
    .renameCollectionFolder: "Couldn't save the name. The catalog is damaged.",
    .deleteCollectionFolder: "Couldn't delete the collection folder “Trips”. The catalog is damaged.",
    .labelName: "Couldn't save the name “To print” for the blue label. The catalog is damaged.",
]

@MainActor
private extension AppModel {
    /// As in the released app. A development build has no backups.
    func useBackups(of catalog: CatalogDatabase, in directory: URL) {
        environment?.catalogBackups = AppEnvironment.makeCatalogBackups(
            of: catalog, in: .inside(directory), settings: EphemeralCatalogBackupSettingsStore())
    }
}

/// The catalog of the previews, in a file that can be damaged.
@MainActor
private func withModelOnDisk(_ body: (AppModel, CatalogDatabase) async throws -> Void) async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("catalog.sqlite")
    let made = try #require(try PreviewFixtures.makeEnvironment().catalogStore as? CatalogDatabase)
    _ = try made.copyCatalog(toFileAtPath: url.path)
    let model = try PreviewFixtures.makeModel(using: makeTestEnvironment(databaseURL: url))
    let catalog = try #require(model.environment?.catalogStore as? CatalogDatabase)
    model.useBackups(of: catalog, in: directory)
    try await body(model, catalog)
}

/// Overwrites where a table begins in the file, so that SQLite can't read it anymore.
///
/// - Returns: What `repair` needs.
private func damage(_ table: String, of catalog: CatalogDatabase) throws -> OverwrittenPage {
    let pool = try #require(catalog.dbQueue as? DatabasePool)
    let (page, size) = try pool.read { db in
        (try #require(try UInt64.fetchOne(db, sql: "SELECT rootpage FROM sqlite_schema WHERE name = ?", arguments: [table])),
         try #require(try UInt64.fetchOne(db, sql: "PRAGMA page_size")))
    }
    // Moves everything into the catalog file itself.
    try pool.writeWithoutTransaction { _ = try $0.checkpoint(.truncate) }
    let damage = try OverwrittenPage(page, ofSize: size, inFileAtPath: pool.path)
    try forgetReadPages(of: pool)
    return damage
}

/// Ends the damage. Only then can `ownWork` read the damaged table too.
private func repair(_ damage: OverwrittenPage, of catalog: CatalogDatabase) throws {
    try damage.repair()
    try forgetReadPages(of: #require(catalog.dbQueue as? DatabasePool))
}

/// After a change by another connection, the open ones read everything from the file again.
private func forgetReadPages(of pool: DatabasePool) throws {
    try DatabaseQueue(path: pool.path).write {
        try $0.execute(sql: "CREATE TABLE IF NOT EXISTS test_change (id); INSERT INTO test_change VALUES (1)")
    }
}

@MainActor
@Test(arguments: OwnChangeInTheApp.allCases)
func aChangeThatFindsDamageSaysSoAtOnceAndChangesNothing(change: OwnChangeInTheApp) async throws {
    try await withModelOnDisk { model, catalog in
        let scene = try await ModelToChange(for: change, model)
        try #require(!model.isCatalogDamaged)
        let before = try ownWork(catalog)
        let damage = try damage(change.table, of: catalog)

        try await change.make(in: scene)
        #expect(change.problem(in: model) == texts[change])
        #expect(model.isCatalogDamaged)
        #expect(model.catalogBackupNotice == danger)

        try repair(damage, of: catalog)
        #expect(try ownWork(catalog) == before)
    }
}

/// The first folder keeps its label, so this isn't one of the changes above, which change nothing.
@MainActor
@Test func damageFoundAfterSomeFoldersHaveTheirLabelIsNamed() async throws {
    try await withModelOnDisk { model, catalog in
        let first = try #require(model.folderContents?.folder).id
        let second = try #require(model.folderList.rows.map(\.folder.id).last { $0 != first })
        let before = try #require(try catalog.folder(id: second)).colorLabel
        // Only the write to the second folder reads the damaged table.
        try catalog.write {
            try $0.execute(sql: """
                CREATE TRIGGER test_second AFTER UPDATE ON folders WHEN NEW.id = \(second)
                BEGIN DELETE FROM label_names; END
                """)
        }
        let damage = try damage("label_names", of: catalog)

        #expect(await model.setFolderLabel(.green, for: [first, second]) == 1)
        #expect(model.folderLabelError?.userMessage == texts[.folderLabel])
        #expect(model.isCatalogDamaged)
        #expect(model.catalogBackupNotice == danger)

        try repair(damage, of: catalog)
        #expect(try catalog.folder(id: first)?.colorLabel == .green)
        #expect(try catalog.folder(id: second)?.colorLabel == before)
    }
}

/// Why a change can fail in a catalog that is fine.
enum PassingFault: CaseIterable, Sendable {
    case fullMac
    /// Stands for all that is a `storageFailure`. SQLite then refuses to write.
    case readOnly

    /// SQL for the connection that writes.
    var begin: String {
        switch self {
        case .fullMac: FullMac.begin
        case .readOnly: "PRAGMA query_only = 1"
        }
    }

    /// A part of each message about it.
    var text: String {
        switch self {
        case .fullMac: "There isn't enough space on this Mac"
        case .readOnly: "Try again."
        }
    }
}

/// The message about damage would send the user to a backup that is older than what he has.
@MainActor
@Test(arguments: OwnChangeInTheApp.allCases, PassingFault.allCases)
func aChangeThatFailsInASoundCatalogIsNoDamage(change: OwnChangeInTheApp, fault: PassingFault) async throws {
    try await withModelOnDisk { model, catalog in
        let scene = try await ModelToChange(for: change, model)
        let before = (work: try ownWork(catalog), notice: model.catalogBackupNotice)
        try catalog.write { try $0.execute(sql: fault.begin) }

        try await change.make(in: scene)
        let problem = change.problem(in: model)
        #expect(problem?.localizedStandardContains(fault.text) == true, "\(problem ?? "no message")")
        #expect(try ownWork(catalog) == before.work)
        try await expectNoDamage(in: model)
        #expect(model.catalogBackupNotice == before.notice)
    }
}

/// The name and the rules. They are saved as soon as the catalog can be changed again.
@MainActor
@Test(arguments: [OwnChangeInTheApp.newCollection, .changeCollection], [true, false])
func whatITypedInTheEditorIsStillThere(change: OwnChangeInTheApp, isDamaged: Bool) async throws {
    try await withModelOnDisk { model, catalog in
        let scene = try await ModelToChange(for: change, model)
        let editor = try #require(model.collections.editor)
        let rules = try editor.draft.rules(in: editor.context)
        let damage = isDamaged ? try damage(change.table, of: catalog) : nil
        if !isDamaged { try catalog.write { try $0.execute(sql: FullMac.begin) } }

        try await change.make(in: scene)
        let problem = change.problem(in: model)
        #expect(problem?.contains(isDamaged ? "The catalog is damaged" : "There isn't enough space") == true)
        #expect(model.collections.editor === editor && !editor.isSaving)
        #expect(editor.name == "Videos")
        #expect(try editor.draft.rules(in: editor.context) == rules)

        if let damage {
            try repair(damage, of: catalog)
        } else {
            try catalog.write { try $0.execute(sql: FullMac.end) }
        }
        try await change.make(in: scene)
        #expect(model.collections.editor == nil)
        let saved = try #require(try catalog.smartCollections().first { $0.name?.text == "Videos" })
        #expect(try catalog.smartCollection(id: saved.id).rules == rules)
    }
}

/// In the field in Settings. Damage is news even if the user typed something else meanwhile.
@MainActor
@Test(arguments: [false, true])
func whatITypedAsTheNameOfALabelIsStillThere(goesOnTyping: Bool) async throws {
    try await withModelOnDisk { model, catalog in
        let change = OwnChangeInTheApp.labelName
        let scene = try await ModelToChange(for: change, model)
        let naming = model.labelNaming
        let damage = try damage(change.table, of: catalog)

        if goesOnTyping {
            model.saveLabelName(.blue)
            naming.type("Later", for: .blue)
            await model.newestChange?.value
        } else {
            try await change.make(in: scene)
        }
        let typed = goesOnTyping ? "Later" : "To print"
        #expect(naming.fieldText(for: .blue) == typed)
        #expect((naming.problem(with: .blue) == nil) == goesOnTyping, "the message is about the other name")
        #expect(model.isCatalogDamaged)

        try repair(damage, of: catalog)
        try await change.make(in: scene)
        #expect(naming.problem(with: .blue) == nil)
        #expect(try catalog.labelNames()[.blue]?.text == typed)
    }
}

/// The message would name something that nobody tried to save.
@MainActor
@Test func aNameTypedWhileTheDamageIsBeingShownHasNoMessage() async throws {
    try await withModelOnDisk { model, catalog in
        let change = OwnChangeInTheApp.labelName
        _ = try await ModelToChange(for: change, model)
        let naming = model.labelNaming
        let damage = try damage(change.table, of: catalog)

        // Runs right before the damage is shown, so after the change has failed.
        withObservationTracking {
            _ = model.isCatalogDamaged
        } onChange: {
            MainActor.assumeIsolated { naming.type("Later", for: .blue) }
        }
        model.saveLabelName(.blue)
        await model.newestChange?.value
        #expect(model.isCatalogDamaged)
        #expect(naming.fieldText(for: .blue) == "Later")
        #expect(naming.problem(with: .blue) == nil)
        try repair(damage, of: catalog)
    }
}

/// Neither shown nor remembered for the next status or launch.
@MainActor
private func expectNoDamage(in model: AppModel) async throws {
    #expect(!model.isCatalogDamaged)
    #expect(model.catalogBackupNotice != danger)
    let backups = try #require(model.environment?.catalogBackups)
    #expect(await !backups.status().isCatalogDamaged)
}

/// The panel reads the keywords of the photos for the boxes. Without them, a box can't change
/// anything.
@MainActor
@Test(arguments: [true, false], [true, false])
func aBoxSaysWhyTheKeywordListCouldNotBeRead(isRemoving: Bool, isDamaged: Bool) async throws {
    try await withModelOnDisk { model, catalog in
        let scene = try await ModelToChange(for: .label, model)
        await model.readKeywords(of: model.itemsForKeywords)
        let keyword = isRemoving ? scene.family : scene.italy
        try #require((model.keywordList.marks?.mark(of: keyword) == .onAll) == isRemoving)
        let before = try ownWork(catalog)

        // The box is on when the press begins, and the read ends before the press does.
        let endPress = model.startPress(on: keyword)
        let damage = isDamaged ? try damage("media_item_keywords", of: catalog) : nil
        if !isDamaged {
            try catalog.write { try $0.execute(sql: "ALTER TABLE media_item_keywords RENAME TO test_links") }
        }
        await model.readKeywords(of: model.itemsForKeywords)
        try #require(model.shownKeywords != nil && model.keywordList.marks == nil)
        endPress()
        await model.newestChange?.value

        if let damage {
            #expect(model.keywordError?.userMessage == "The catalog is damaged.")
            #expect(model.isCatalogDamaged)
            #expect(model.catalogBackupNotice == danger)
            try repair(damage, of: catalog)
        } else {
            #expect(model.keywordError?.userMessage == "The catalog couldn't be read or changed. Try again.")
            try await expectNoDamage(in: model)
            try catalog.write { try $0.execute(sql: "ALTER TABLE test_links RENAME TO media_item_keywords") }
        }
        #expect(try ownWork(catalog) == before)
    }
}

/// These read the catalog before they know what to change.
@MainActor
@Test(arguments: ["a typed keyword", "a keyword to choose", "the chosen keyword", "the keywords of the active photo"])
func whatReadsTheKeywordsForAChangeSaysSoToo(what: String) async throws {
    try await withModelOnDisk { model, catalog in
        _ = try await ModelToChange(for: .label, model)
        if what == "the chosen keyword" {
            model.startChoosingKeyword()
            await model.addKeywords("Rome")
            try #require(model.chosenKeyword != nil)
        }
        let before = try ownWork(catalog)
        let damage = try damage("keywords", of: catalog)

        var expected = "The catalog is damaged."
        switch what {
        case "a typed keyword":
            await model.addKeywords("Boats")
            expected = "“Boats” wasn't added. \(expected)"
        case "a keyword to choose":
            model.startChoosingKeyword()
            await model.addKeywords("Boats")
        case "the chosen keyword": model.toggleChosenKeyword()
        default: model.addKeywordsOfActivePhoto(to: model.photosNow)
        }
        await model.newestChange?.value
        #expect(model.keywordError?.userMessage == expected)
        #expect(model.isCatalogDamaged)

        try repair(damage, of: catalog)
        #expect(try ownWork(catalog) == before)
    }
}

/// Their details are read when they are selected. Without them, the photos would seem to have moved.
@MainActor
@Test(arguments: [OwnChangeInTheApp.label, .rating, .removeKeyword])
func damageFoundWhileReadingPhotosOutOfViewIsNamed(change: OwnChangeInTheApp) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let catalog = try #require(browser.store.base as? CatalogDatabase)
    model.useBackups(of: catalog, in: browser.directory)
    let photo = try #require(browser.shown.last { model.folderContents?.loadedItems[$0] == nil })
    let before = try ownWork(catalog)
    let damage = try damage("media_items", of: catalog)

    model.selectItem(photo)
    switch change {
    case .label: await model.setSelectedItemLabel(.red)
    case .rating: await model.rate(.stars(.four))
    default: model.changeSelectedKeyword(.remove(1))
    }
    await model.newestChange?.value
    #expect(change.problem(in: model)?.contains("The catalog is damaged") == true)
    #expect(model.isCatalogDamaged)

    try repair(damage, of: catalog)
    #expect(try ownWork(catalog) == before)
}
#endif
