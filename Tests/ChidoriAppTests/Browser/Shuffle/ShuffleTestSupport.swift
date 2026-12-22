import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriApp

/// Runs a test with settings of its own and removes them afterwards, so no test
/// sees what another one saved, and none touches the real settings.
///
/// A suite name that is a path keeps the settings in that file instead of in
/// `~/Library/Preferences`.
func withTemporaryDefaults(_ body: (UserDefaults) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: "chidori-shuffle-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let suite = directory.appending(path: "settings").path
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }
    try body(defaults)
}

func strength(_ value: Double) throws -> ShuffleStrength {
    try #require(ShuffleStrength(value))
}

func runLimit(_ value: Int) throws -> ShuffleRunLimit {
    try #require(ShuffleRunLimit(value))
}

/// Settings with every option set to something that isn't a default.
func weightedSettings() throws -> ShuffleSettings {
    ShuffleSettings(
        configuration: .weighted(
            by: .colorLabel, strength: try strength(0.3), runLimit: try runLimit(3)),
        includesSubfolders: true)
}
