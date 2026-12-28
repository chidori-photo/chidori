import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// The user's names for the color labels (decision 0027).
extension CatalogDatabase: LabelNameCatalog {
    public func labelNames() throws -> LabelNames {
        do {
            return try dbQueue.read(Self.fetchLabelNames)
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    public func setLabelName(_ name: LabelName?, for label: Label) throws -> LabelNames {
        do {
            return try dbQueue.write { db in
                let names = try Self.fetchLabelNames(db).naming(label, name)
                // A damaged row could keep a name for itself that nobody can see, and `UNIQUE` would
                // refuse it to every other label. `OR REPLACE` removes such a row, and only if it is
                // in the way: a newer version may have written it.
                try db.execute(sql: "DELETE FROM label_names WHERE label = ?", arguments: [label.rawValue])
                for label in Label.allCases {
                    guard let own = names[label] else { continue }
                    try db.execute(
                        sql: "INSERT OR REPLACE INTO label_names (label, name, canonical_name) VALUES (?, ?, ?)",
                        arguments: [label.rawValue, own.text, own.canonicalText])
                }
                noteWork(db)
                return names
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Only a change by hand can leave a name that chidori wouldn't write. That label is then called
    /// by its color, and the damaged name goes when it is in the way of another one.
    private static func fetchLabelNames(_ db: Database) throws -> LabelNames {
        // As bytes, because GRDB stops the app at a text that isn't valid UTF-8.
        try Row.fetchAll(db, sql: "SELECT label, CAST(name AS BLOB) FROM label_names").reduce(LabelNames()) { names, row in
            let stored: Data = row[1]
            guard let label = Label(rawValue: row[0]),
                  let name = try? LabelName(String(decoding: stored, as: UTF8.self)),
                  name.text.utf8.elementsEqual(stored) else {
                return names
            }
            return (try? names.naming(label, name)) ?? names
        }
    }
}
