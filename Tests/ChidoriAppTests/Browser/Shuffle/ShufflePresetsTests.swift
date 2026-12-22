// Covers features/browsing/shuffle-settings.feature: presets and their names.
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriApp

@Test func presetsThatComeWithChidori() {
    let presets = ShufflePresets()
    #expect(presets.all.map(\.name) == [
        "Uniform", "Balanced Folders", "Balanced Capture Years", "Hierarchical Folders",
    ])
    #expect(presets.all.map(\.settings) == [
        ShuffleSettings(configuration: .uniform, includesSubfolders: false),
        ShuffleSettings(configuration: .stratified(by: .folder), includesSubfolders: true),
        ShuffleSettings(configuration: .stratified(by: .captureYear), includesSubfolders: false),
        ShuffleSettings(configuration: .hierarchical(), includesSubfolders: true),
    ])
    // Each of them has something to balance.
    #expect(!presets.all.contains { $0.settings.hasOnlyOneFolderToBalance })
}

@Test func savedPresetsFollowInTheOrderTheyWereSaved() throws {
    var presets = ShufflePresets()
    let trips = try presets.save(try weightedSettings(), as: "  Trips \n")
    let labels = try presets.save(.uniform, as: "Labels")

    #expect(trips.name.rawValue == "Trips")
    #expect(presets.named == [trips, labels])
    #expect(presets.all.suffix(2).map(\.name) == ["Trips", "Labels"])
    #expect(presets.named.first?.settings == (try weightedSettings()))
}

@Test func emptyPresetNamesAreRefused() {
    var presets = ShufflePresets()
    for name in ["", "   ", "\n\t"] {
        #expect(throws: ShufflePresetNameProblem.empty) {
            try presets.save(.uniform, as: name)
        }
    }
    #expect(presets.named.isEmpty)
}

@Test(arguments: [
    // Another case, spaces around it, and an accent stored as its own character.
    ("trips", "Trips"), (" TRIPS ", "Trips"), ("cafe\u{301}", "CAFÉ"),
    // Built-in names are taken too.
    ("uniform", "Uniform"), ("BALANCED FOLDERS", "Balanced Folders"),
])
func presetNamesAreUniqueWithoutRegardToCase(name: String, existing: String) throws {
    var presets = ShufflePresets()
    try presets.save(.uniform, as: "Trips")
    try presets.save(.uniform, as: "CAFÉ")
    let other = try presets.save(.uniform, as: "Other")
    let before = presets

    #expect(throws: ShufflePresetNameProblem.taken(by: existing)) {
        try presets.save(.uniform, as: name)
    }
    #expect(throws: ShufflePresetNameProblem.taken(by: existing)) {
        try presets.rename(other.id, to: name)
    }
    #expect(presets == before)
}

@Test func renamingKeepsThePlaceAndSettings() throws {
    var presets = ShufflePresets()
    let trips = try presets.save(try weightedSettings(), as: "trips")
    let labels = try presets.save(.uniform, as: "Labels")

    // Its own name doesn't count as taken, so only the case can change.
    try presets.rename(trips.id, to: " Trips ")

    #expect(presets.named.map(\.name.rawValue) == ["Trips", "Labels"])
    #expect(presets.named.map(\.id) == [trips.id, labels.id])
    #expect(presets.named.first?.settings == (try weightedSettings()))
    #expect(throws: ShufflePresetNameProblem.empty) { try presets.rename(trips.id, to: " ") }
}

@Test func deletingAPresetLeavesTheOthersAndFreesItsName() throws {
    var presets = ShufflePresets()
    let trips = try presets.save(.uniform, as: "Trips")
    let labels = try presets.save(.uniform, as: "Labels")

    presets.delete(trips.id)

    #expect(presets.named == [labels])
    #expect(presets.nameProblem("Trips") == nil)
}

@Test func presetsAreFoundByTheirSettings() throws {
    var presets = ShufflePresets()
    let trips = try presets.save(try weightedSettings(), as: "Trips")

    #expect(presets.preset(matching: try weightedSettings())?.id == .named(trips.id))
    #expect(presets.preset(matching: .uniform)?.id == .builtIn(.uniform))
    // The choice of subfolders is part of a preset.
    #expect(presets.preset(
        matching: ShuffleSettings(configuration: .uniform, includesSubfolders: true)) == nil)
}

@Test func onlyFolderGroupingsNeedSubfolders() throws {
    let half = try strength(0.5)
    func hasOnlyOne(_ configuration: ShuffleConfiguration, _ includesSubfolders: Bool) -> Bool {
        ShuffleSettings(configuration: configuration, includesSubfolders: includesSubfolders)
            .hasOnlyOneFolderToBalance
    }
    let folderShuffles: [ShuffleConfiguration] = [
        .stratified(by: .folder), .weighted(by: .topLevelFolder, strength: half),
        .distributed(by: .folder), .hierarchical(),
    ]
    let others: [ShuffleConfiguration] = [
        .uniform, .stratified(by: .captureDay), .weighted(by: .kind, strength: half),
        .distributed(by: .colorLabel),
    ]
    for configuration in folderShuffles {
        #expect(hasOnlyOne(configuration, false))
        #expect(!hasOnlyOne(configuration, true))
    }
    for configuration in others {
        #expect(!hasOnlyOne(configuration, false))
    }
}

@Test func menuNamesTellEveryChoiceApart() {
    #expect(ShuffleStrategy.allCases.map(ShuffleText.name) == [
        "Uniform", "Stratified", "Weighted", "Distributed", "Hierarchical",
    ])
    #expect(ShuffleGrouping.allCases.map(ShuffleText.name) == [
        "Folder", "Top-Level Folder", "Capture Year", "Capture Month", "Capture Day",
        "Color Label", "Kind",
    ])
    #expect(ShuffleText.problem(.empty) == "Enter a name.")
    #expect(
        ShuffleText.problem(.taken(by: "Trips")) == "There is already a preset named “Trips”.")
}

@Test func theLimitOnRunsNamesWhatIsBalanced() {
    func text(_ configuration: ShuffleConfiguration) -> String {
        ShuffleText.runLimit(3, grouping: configuration.grouping)
    }
    #expect(text(.stratified(by: .captureYear)) == "At most 3 in a row from one year")
    #expect(text(.distributed(by: .topLevelFolder))
        == "At most 3 in a row from one top-level folder")
    // The limit of a hierarchical shuffle counts each photo's own folder.
    #expect(text(.hierarchical()) == "At most 3 in a row from one folder")
}

@Test func unreadablePresetsAreCounted() {
    #expect(ShuffleText.unreadablePresets(count: 1).hasPrefix("1 saved preset can’t"))
    #expect(ShuffleText.unreadablePresets(count: 2).hasPrefix("2 saved presets can’t"))
}
