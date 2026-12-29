import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Volume identity and root-folder creation for `CatalogDatabase`.
extension CatalogDatabase {
    /// Reads the volume with this catalog ID, validating its stored identity.
    public func volume(id: Int64) throws -> Volume? {
        do {
            return try dbQueue.read { db in
                guard let row = try Row.fetchOne(
                    db,
                    sql: "SELECT id, identity_key, kind FROM volumes WHERE id = ? LIMIT 1",
                    arguments: [id]
                ) else {
                    return nil
                }
                let storedID: Int64 = row["id"]
                let key: String = row["identity_key"]
                let kindRaw: String = row["kind"]
                guard storedID > 0 else {
                    throw CatalogError.invalidStoredData
                }
                let identity = try Self.decodeIdentity(kindRaw: kindRaw, key: key)
                return Volume(id: storedID, identity: identity)
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw Self.meansDamage(error) ? CatalogError.damaged : .storageFailure
        }
    }

    /// Finds a volume by its normalized identity, matching across case and
    /// Unicode spelling variants because both sides are canonical keys.
    public func volume(matching identity: VolumeIdentity) throws -> Volume? {
        do {
            return try dbQueue.read { db in
                let row = try Row.fetchOne(
                    db,
                    sql: "SELECT id, identity_key, kind FROM volumes WHERE identity_key = ? LIMIT 1",
                    arguments: [identity.canonicalKey]
                )
                guard let row else {
                    return nil
                }
                let id: Int64 = row["id"]
                let key: String = row["identity_key"]
                let kindRaw: String = row["kind"]
                let storedIdentity = try Self.decodeIdentity(kindRaw: kindRaw, key: key)
                return Volume(id: id, identity: storedIdentity)
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Returns when the last scheduled rescan finished or reached its hashing
    /// limit, or nil if none has finished yet.
    public func lastScheduledRescanAt(volumeID: Int64) throws -> Int64? {
        do {
            return try dbQueue.read { db in
                guard let row = try Row.fetchOne(
                    db,
                    sql: "SELECT last_rescan_at FROM volumes WHERE id = ? LIMIT 1",
                    arguments: [volumeID]
                ) else {
                    return nil
                }
                let value: Int64? = row["last_rescan_at"]
                return value
            }
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Returns when the last scheduled rescan ended that had read everything it wanted to, or nil if none
    /// did yet.
    public func lastCompleteRescanAt(volumeID: Int64) throws -> Int64? {
        do {
            return try dbQueue.read { db in
                try Int64.fetchOne(
                    db, sql: "SELECT last_full_rescan_at FROM volumes WHERE id = ?", arguments: [volumeID])
            }
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Saves when the last scheduled rescan finished or reached its hashing limit.
    ///
    /// The end of a complete one is saved by this catalog's own clock, like the times at which
    /// items go missing (`markMediaItemsMissing`), because the two are compared. It is later
    /// than the one before, so that items which went missing after that count as followed,
    /// also if the clock was set back.
    public func recordScheduledRescan(volumeID: Int64, at time: Int64, isComplete: Bool) throws {
        do {
            try dbQueue.write { db in
                try db.execute(
                    sql: "UPDATE volumes SET last_rescan_at = ? WHERE id = ?",
                    arguments: [time, volumeID]
                )
                if isComplete {
                    try db.execute(
                        sql: """
                            UPDATE volumes SET last_full_rescan_at = max(?, ifnull(last_full_rescan_at + 1, 0))
                            WHERE id = ?
                            """,
                        arguments: [clock.nowMilliseconds(), volumeID]
                    )
                }
            }
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Adds the single root folder atomically: reuses a matching volume or
    /// creates it, then inserts the root folder in `notIndexed` state.
    public func addRootFolder(_ command: AddRootFolderCommand) throws -> RootFolder {
        do {
            return try dbQueue.write { db in
                let existingRootID = try Int64.fetchOne(
                    db,
                    sql: "SELECT id FROM folders WHERE parent_id IS NULL LIMIT 1"
                )
                if existingRootID != nil {
                    throw CatalogError.rootFolderAlreadyExists
                }

                let volumeID: Int64
                if let existingVolumeID = try Int64.fetchOne(
                    db,
                    sql: "SELECT id FROM volumes WHERE identity_key = ? LIMIT 1",
                    arguments: [command.volumeIdentity.canonicalKey]
                ) {
                    volumeID = existingVolumeID
                } else {
                    try db.execute(
                        sql: "INSERT INTO volumes (identity_key, kind) VALUES (?, ?)",
                        arguments: [
                            command.volumeIdentity.canonicalKey,
                            command.volumeIdentity.kind.rawValue,
                        ]
                    )
                    volumeID = db.lastInsertedRowID
                }

                try db.execute(
                    sql: """
                        INSERT INTO folders
                            (volume_id, parent_id, display_name, display_path,
                             canonical_key, index_state)
                        VALUES (?, NULL, ?, ?, ?, ?)
                        """,
                    arguments: [
                        volumeID,
                        command.rootPath.lastComponent,
                        command.rootPath.displayPath,
                        command.rootPath.canonicalKey,
                        IndexState.notIndexed.rawValue,
                    ]
                )
                let rootID = db.lastInsertedRowID
                return RootFolder(
                    id: rootID,
                    volumeID: volumeID,
                    path: command.rootPath,
                    indexState: .notIndexed
                )
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    private static func decodeIdentity(kindRaw: String, key: String) throws -> VolumeIdentity {
        guard let kind = VolumeIdentity.Kind(rawValue: kindRaw) else {
            throw CatalogError.invalidStoredData
        }
        let identity: VolumeIdentity
        switch kind {
        case .network:
            guard let parts = splitNetworkKey(key),
                  let decoded = VolumeIdentity(networkServer: parts.server, share: parts.share) else {
                throw CatalogError.invalidStoredData
            }
            identity = decoded
        case .local:
            guard let decoded = VolumeIdentity(localUUID: key) else {
                throw CatalogError.invalidStoredData
            }
            identity = decoded
        }
        // Stored keys must already be in canonical form (decision 0007/0013).
        guard identity.canonicalKey == key else {
            throw CatalogError.invalidStoredData
        }
        return identity
    }

    /// Splits `server/share` on the `/` scalar without grapheme clustering.
    private static func splitNetworkKey(_ key: String) -> (server: String, share: String)? {
        let slash: Unicode.Scalar = "/"
        var server = ""
        var share = ""
        var seenSlash = false
        for scalar in key.unicodeScalars {
            if scalar == slash {
                if seenSlash {
                    return nil
                }
                seenSlash = true
            } else if seenSlash {
                share.unicodeScalars.append(scalar)
            } else {
                server.unicodeScalars.append(scalar)
            }
        }
        guard seenSlash, !server.isEmpty, !share.isEmpty else {
            return nil
        }
        return (server, share)
    }

}
