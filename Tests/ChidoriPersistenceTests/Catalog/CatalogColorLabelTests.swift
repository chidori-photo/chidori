// Covers features/labeling/color-labels.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

@Test func colorLabelsStartEmptyAndSurviveReopeningTheCatalog() throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-color-labels-\(UUID().uuidString).sqlite")
    defer {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: url.path + suffix)
        }
    }
    let catalog = try CatalogDatabase(path: url.path)
    try catalog.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try insertMediaItem(db)
    }
    let rootBefore = try #require(try catalog.folder(id: 1))
    let itemBefore = try #require(try catalog.mediaItems(inFolder: 1).first)
    #expect(rootBefore.colorLabel == nil)
    #expect(itemBefore.colorLabel == nil)

    let labeledFolder = try catalog.setFolderColorLabel(folderID: 1, label: .red)
    #expect(labeledFolder.folder.colorLabel == .red)
    let labeledItem = try #require(try catalog.setMediaItemColorLabels([itemBefore], label: .blue).items.first)
    #expect(labeledItem.colorLabel == .blue)

    let reopened = try CatalogDatabase(path: url.path)
    #expect(try reopened.folder(id: 1)?.colorLabel == .red)
    #expect(try reopened.mediaItems(inFolder: 1).first?.colorLabel == .blue)
    _ = try reopened.setFolderColorLabel(folderID: 1, label: nil)
    _ = try reopened.setMediaItemColorLabels([itemBefore], label: nil)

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
