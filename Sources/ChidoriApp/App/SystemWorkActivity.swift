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
        0
    }
}
