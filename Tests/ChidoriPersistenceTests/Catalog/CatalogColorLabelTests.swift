import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

@Test func migratingVersionFiveCatalogAddsColorLabelsWithoutLosingRows() throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-color-label-migration-\(UUID().uuidString).sqlite")
    defer {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: url.path + suffix)
        }
    }
    do {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        let queue = try DatabaseQueue(path: url.path, configuration: configuration)
        try CatalogDatabase.migrator.migrate(queue, upTo: "v5_media_item_folder_canonical_index")
        try queue.write { db in
            try insertVolume(db)
            try insertRootFolder(db)
            try insertMediaItem(db)
        }
        try queue.close()
    }

    let migrated = try CatalogDatabase(path: url.path)
    let rootBefore = try #require(try migrated.folder(id: 1))
    let itemBefore = try #require(try migrated.mediaItems(inFolder: 1).first)
    #expect(rootBefore.colorLabel == nil)
    #expect(itemBefore.colorLabel == nil)

    let labeledFolder = try migrated.setFolderColorLabel(folderID: 1, label: .red)
    #expect(labeledFolder.colorLabel == .red)
    let labeledItem = try migrated.setMediaItemColorLabel(itemID: itemBefore.id, label: .blue)
    #expect(labeledItem.colorLabel == .blue)

    let reopened = try CatalogDatabase(path: url.path)
    #expect(try reopened.folder(id: 1)?.colorLabel == .red)
    #expect(try reopened.mediaItems(inFolder: 1).first?.colorLabel == .blue)
    try reopened.setFolderColorLabel(folderID: 1, label: nil)
    try reopened.setMediaItemColorLabel(itemID: itemBefore.id, label: nil)

    let cleared = try CatalogDatabase(path: url.path)
    #expect(try cleared.folder(id: 1)?.colorLabel == nil)
    #expect(try cleared.mediaItems(inFolder: 1).first?.colorLabel == nil)
}

@Test func catalogRejectsUnknownAndCorruptColorLabels() throws {
    let database = try makeDatabase()
    try database.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try insertMediaItem(db)
    }

    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try db.execute(sql: "UPDATE folders SET color_label = 'orange' WHERE id = 1")
        }
    }
    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try db.execute(sql: "UPDATE media_items SET color_label = 'orange' WHERE id = 1")
        }
    }
    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try db.execute(sql: "UPDATE folders SET color_label = '' WHERE id = 1")
        }
    }

    try database.write { db in
        try db.execute(sql: "PRAGMA ignore_check_constraints = ON")
        try db.execute(sql: "UPDATE folders SET color_label = 'orange' WHERE id = 1")
        try db.execute(sql: "UPDATE media_items SET color_label = 'orange' WHERE id = 1")
        try db.execute(sql: "PRAGMA ignore_check_constraints = OFF")
    }
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try database.folders()
    }
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try database.mediaItems(inFolder: 1)
    }
}
