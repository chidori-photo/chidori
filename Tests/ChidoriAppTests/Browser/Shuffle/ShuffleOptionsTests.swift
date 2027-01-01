// Covers features/browsing/shuffle-settings.feature: what I chose last is still there after another
// strategy. And the texts of the menu in features/browsing/grid-toolbar.feature.
import Testing
import ChidoriDomain
@testable import ChidoriApp

private func chosen(_ configurations: ShuffleConfiguration...) -> ShuffleOptions {
    var options = ShuffleOptions()
    configurations.forEach { options.remember(ShuffleSettings(configuration: $0)) }
    return options
}

@Test func atFirstEachStrategyBalancesFoldersWithoutALimit() throws {
    #expect(ShuffleStrategy.allCases.map { ShuffleOptions().settings(for: $0).configuration } == [
        .uniform, .stratified(by: .folder), .weighted(by: .folder, strength: try strength(0.5)),
        .distributed(by: .folder), .hierarchical(),
    ])
}

@Test func eachStrategyStartsWithTheOptionsChosenLast() throws {
    let options = chosen(try weightedSettings().configuration)
    let three = try runLimit(3)
    #expect(ShuffleStrategy.allCases.map { options.settings(for: $0).configuration } == [
        .uniform, .stratified(by: .colorLabel, runLimit: three),
        .weighted(by: .colorLabel, strength: try strength(0.3), runLimit: three),
        .distributed(by: .colorLabel, runLimit: three), .hierarchical(runLimit: three),
    ])
}

@Test func strategiesWithFewerOptionsLeaveTheOthersAlone() throws {
    let weighted = try weightedSettings()
    let three = try runLimit(3)
    #expect(chosen(weighted.configuration, .uniform).settings(for: .weighted) == weighted)
    // Hierarchical takes the folder tree, but nobody chose folders for the other strategies.
    #expect(chosen(weighted.configuration, .hierarchical(runLimit: three)).settings(for: .weighted) == weighted)
    #expect(chosen(weighted.configuration, .distributed(by: .kind, runLimit: three)).settings(for: .weighted)
        .configuration == .weighted(by: .kind, strength: try strength(0.3), runLimit: three))
}

@Test func turningTheLimitOffKeepsItsNumberForLater() throws {
    for without in [ShuffleConfiguration.stratified(by: .kind), .hierarchical()] {
        var options = chosen(.stratified(by: .kind, runLimit: try runLimit(3)), without)
        #expect(options.settings(for: .stratified).configuration == .stratified(by: .kind))
        options.limitsRuns = true
        #expect(options.settings(for: .stratified).configuration == .stratified(by: .kind, runLimit: try runLimit(3)))
    }
}

// MARK: - Texts

@Test func menuNamesTellEveryChoiceApart() {
    #expect(ShuffleStrategy.allCases.map(ShuffleText.name) == [
        "Uniform", "Stratified", "Weighted", "Distributed", "Hierarchical",
    ])
    #expect(ShuffleGrouping.allCases.map(ShuffleText.name) == [
        "Folder", "Top-Level Folder", "Capture Year", "Capture Month", "Capture Day",
        "Color Label", "Kind",
    ])
}

@Test func theToolbarSaysWhatIsBalanced() throws {
    func text(_ configuration: ShuffleConfiguration) -> String {
        ShuffleText.inUse(ShuffleSettings(configuration: configuration))
    }
    #expect(text(.uniform) == "Uniform")
    #expect(text(.stratified(by: .topLevelFolder)) == "Stratified by top-level folder")
    #expect(text(.weighted(by: .folder, strength: try strength(0.5))) == "Weighted by folder")
    #expect(text(.distributed(by: .captureYear)) == "Distributed by capture year")
    #expect(text(.hierarchical()) == "Hierarchical by folder tree")
}

/// It spaces them evenly, but a large group still has as many of the first photos as in Uniform.
@Test(arguments: ShuffleGrouping.allCases)
func distributedDoesNotPromiseSmallGroupsMoreRoom(grouping: ShuffleGrouping) {
    let isFolder = [.folder, .topLevelFolder].contains(grouping)
    for strategy in [ShuffleStrategy.uniform, .distributed] {
        #expect(ShuffleText.explanation(strategy, by: grouping)
            .contains(isFolder ? "show up most" : "with more photos show up more"))
    }
}

/// They are a group of their own, and often the largest.
@Test func photosWithoutADateOrLabelGetTheirTurnToo() {
    func text(_ grouping: ShuffleGrouping) -> String { ShuffleText.explanation(.stratified, by: grouping) }
    for grouping in [ShuffleGrouping.captureYear, .captureMonth, .captureDay] {
        #expect(text(grouping).contains("photos without a date"))
    }
    #expect(text(.colorLabel).contains("photos without a label"))
    // Every photo has a folder and a kind.
    for grouping in [ShuffleGrouping.folder, .topLevelFolder, .kind] {
        #expect(!text(grouping).contains("without"))
    }
}

/// Whatever the other strategies balance. The tree starts elsewhere in a smart collection.
@Test func hierarchicalIsAlwaysAboutFolders() {
    let texts = Set(ShuffleGrouping.allCases.map { ShuffleText.explanation(.hierarchical, by: $0) })
    #expect(texts.count == 1)
    #expect(texts.allSatisfy { $0.hasPrefix("Folders") && !$0.contains("open folder") })
}

@Test func theStrengthIsComparedWithTheOtherStrategies() {
    #expect(ShuffleText.strengthExplanation == "0% is like Uniform, and 100% nearly like Stratified.")
    #expect(ShuffleText.weakest(by: .folder) == "Large folders more often")
    #expect(ShuffleText.weakest(by: .captureYear) == "Years with many photos more often")
    #expect(ShuffleText.strongest == "All equally often")
}

@Test func theLimitOnRunsSaysWhatItCosts() {
    #expect(ShuffleText.runLimitExplanation.contains("small groups come up less often at first"))
    #expect(ShuffleText.runLimitExplanation.contains("no effect"))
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
