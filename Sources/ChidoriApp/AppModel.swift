import Foundation
import Observation

/// Main-actor startup state for the app shell.
///
/// `start()` opens the local catalog once on a detached task, then publishes
/// either the wired environment or a typed startup failure for the view.
@MainActor
@Observable
final class AppModel {
    enum Phase {
        case opening
        case ready(AppEnvironment)
        case failed(AppStartupError)
    }

    typealias Opener = @Sendable () throws -> AppEnvironment

    private(set) var phase: Phase = .opening
    private let openEnvironment: Opener
    private var hasStarted = false

    init(openEnvironment: @escaping Opener = { try AppEnvironment.openDefault() }) {
        self.openEnvironment = openEnvironment
    }

    /// Starts the one-time catalog open; later calls are no-ops.
    func start() async {
        guard !hasStarted else {
            return
        }
        hasStarted = true
        let opener = openEnvironment
        do {
            let environment = try await Task.detached(priority: .userInitiated) {
                try opener()
            }.value
            phase = .ready(environment)
        } catch let error as AppStartupError {
            phase = .failed(error)
        } catch {
            phase = .failed(.unexpected)
        }
    }
}
