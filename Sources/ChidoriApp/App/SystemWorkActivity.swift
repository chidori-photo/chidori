import Foundation
import ChidoriServices

/// Tells macOS that chidori is at work.
struct SystemWorkActivity: WorkActivity {
    private let process: ProcessInfo

    /// Tests pass an object of their own, which only notes what it is told.
    init(process: ProcessInfo = .processInfo) {
        self.process = process
    }

    func begin() -> any Sendable {
        Activity(process)
    }

    /// `deinit` runs as soon as nothing holds the object anymore, and ends the activity.
    private final class Activity: Sendable {
        private let process: ProcessInfo
        /// What macOS wants back at the end. Swift doesn't know that any thread may use it, but
        /// nothing here changes it or calls it.
        private nonisolated(unsafe) let token: any NSObjectProtocol

        init(_ process: ProcessInfo) {
            self.process = process
            // `.userInitiated` alone would also keep the Mac awake. Without `.latencyCritical`, macOS
            // still slows all files and threads down 30 seconds after the last part of the window
            // is covered, whatever priority they have (decision 0026).
            token = process.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                reason: "Indexing, checking for changes or backing up the catalog")
        }

        deinit {
            process.endActivity(token)
        }
    }
}
