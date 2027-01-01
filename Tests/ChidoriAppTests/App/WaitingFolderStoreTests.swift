// Covers what chidori remembers about folders in which others got new names outside chidori (#643). Its feature file
// comes with the checks that use this.
import Foundation
import Testing
import ChidoriServices
import TestSupport
@testable import ChidoriApp

/// Settings in a file of their own, so that the test stays out of the real ones.
private func makeDefaults(in directory: URL) throws -> UserDefaults {
    try #require(UserDefaults(suiteName: directory.appendingPathComponent("settings").path))
}

/// What the indexer needs from every store.
@Test(arguments: [true, false])
func waitingFoldersAreRememberedAndForgotten(inSettings: Bool) throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store: any WaitingFolderStore = inSettings
        ? UserDefaultsWaitingFolderStore(defaults: try makeDefaults(in: directory)) : EphemeralWaitingFolderStore()
    #expect(store.load() == [:])
    for times in [[3: 1_000, Int64.max: Int64.max], [3: 1_000], [:]] as [[Int64: Int64]] {
        store.save(times)
        #expect(store.load() == times)
    }
}

@Test(arguments: [#""text""#, #"[3]"#, #"{"text": 3}"#, #"{"3": "text"}"#])
func damagedSettingsHaveNoWaitingFolders(json: String) throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let defaults = try makeDefaults(in: directory)
    let stored = try JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)
    defaults.set(stored, forKey: UserDefaultsWaitingFolderStore.key)
    #expect(UserDefaultsWaitingFolderStore(defaults: defaults).load() == [:])
}
