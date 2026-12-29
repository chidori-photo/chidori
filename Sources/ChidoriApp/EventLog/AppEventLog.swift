import Foundation
import os
import ChidoriDomain
import ChidoriPersistence
import ChidoriServices

private let logger = Logger(subsystem: "photo.chidori", category: "event-log")

/// The event log of the running app (decision 0030).
///
/// `Chidori` makes it before everything else and hands it to whoever needs it. `AppModel` doesn't
/// keep it, because the log has to work without a catalog and without a window.
public final class AppEventLog: Sendable {
    let log: EventLog
    private let longestWait: DispatchTimeInterval

    /// The log of this build, beside its catalog. Nothing is opened before the first event.
    public convenience init() {
        self.init(directory: {
            try AppCatalogLocation.defaultEventLogDirectoryURL(build: .current, fileManager: .default)
        })
    }

    /// - Parameter directory: Tests have to name one of their own.
    convenience init(directory: @escaping @Sendable () throws -> URL, clock: any CatalogClock = SystemCatalogClock()) {
        self.init(log: EventLog(
            clock: clock,
            // The error has a code, but no path and nothing of an entry.
            failed: { logger.error("The event log doesn't work: \(String(describing: $0), privacy: .public)") },
            openStore: { replacing in
                if replacing { logger.error("Replacing a damaged event log") }
                return try EventLogDatabase(directory: directory(), replacing: replacing)
            }))
    }

    /// - Parameter longestWait: How long quitting waits for the log at most.
    init(log: EventLog, longestWait: DispatchTimeInterval = .seconds(1)) {
        self.log = log
        self.longestWait = longestWait
    }

    func didOpen(version: String?) {
        log.record(.opened(ChidoriStart(version: version, catalogNumber: AppEnvironment.catalogNumber)))
    }

    /// For the last moment before chidori is gone. It holds up the main thread, but only for a moment,
    /// so that nothing can be changed anymore: such a change would be lost.
    func willQuit() {
        log.finish(within: longestWait)
    }
}
