import Foundation
import ChidoriServices

/// The event log in a small SQLite file of its own (decision 0030).
public final class EventLogDatabase: EventLogStore {
    public init(directory: URL, replacing: Bool) throws {}

    public func save(_ events: [EventToSave]) async throws -> [Int64] { throw EventLogStoreError.failed(code: "none") }
    public func rows(matching query: EventQuery, before id: Int64?, limit: Int) async throws -> [EventLogRow] { [] }
    public func cleanUp(lastBefore time: Int64, limit: Int, target: Int) async throws -> Int { 0 }
    public func close() async {}
}
