import Foundation
import Observation

/// Main-actor startup state for the app shell.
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

    init(openEnvironment: @escaping Opener) {
        self.openEnvironment = openEnvironment
    }

    func start() async {
        phase = .failed(.unexpected)
    }
}
