// Covers features/browsing/shuffle.feature: the options of the strategies, and
// how they and the seed are saved.
import Foundation
import Testing
import ChidoriDomain

private func json(_ value: some Encodable) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return String(decoding: try encoder.encode(value), as: UTF8.self)
}

private func configuration(_ json: String) throws -> ShuffleConfiguration {
    try JSONDecoder().decode(ShuffleConfiguration.self, from: Data(json.utf8))
}

@Test func strengthIsBetweenZeroAndOne() {
    for valid in [0, 0.5, 1] {
        #expect(ShuffleStrength(valid)?.value == valid)
    }
    for invalid in [-0.001, 1.001, .infinity, -.infinity, .nan] {
        #expect(ShuffleStrength(invalid) == nil)
    }
}

@Test func runLimitIsAtLeastOne() {
    #expect(ShuffleRunLimit(1)?.value == 1)
    #expect(ShuffleRunLimit(0) == nil)
    #expect(ShuffleRunLimit(-1) == nil)
}

/// The saved form is a contract with settings already on disk, so these texts
/// only ever get new lines.
@Test func configurationsKeepTheirSavedForm() throws {
    let half = try #require(ShuffleStrength(0.5))
    let two = try #require(ShuffleRunLimit(2))
    let saved: [(ShuffleConfiguration, String)] = [
        (.uniform, #"{"algorithmVersion":1,"strategy":"uniform"}"#),
        (
            .stratified(by: .folder),
            #"{"algorithmVersion":1,"grouping":"folder","strategy":"stratified"}"#
        ),
        (
            .weighted(by: .captureYear, strength: half, runLimit: two),
            #"{"algorithmVersion":1,"grouping":"captureYear","runLimit":2,"strategy":"weighted","strength":0.5}"#
        ),
        (
            .distributed(by: .colorLabel, runLimit: two),
            #"{"algorithmVersion":1,"grouping":"colorLabel","runLimit":2,"strategy":"distributed"}"#
        ),
        (
            .hierarchical(runLimit: two),
            #"{"algorithmVersion":1,"runLimit":2,"strategy":"hierarchical"}"#
        ),
    ]
    for (value, text) in saved {
        #expect(try json(value) == text)
        #expect(try configuration(text) == value)
    }
    #expect(
        ShuffleGrouping.allCases.map(\.rawValue) == [
            "folder", "topLevelFolder", "captureYear", "captureMonth", "captureDay",
            "colorLabel", "kind",
        ])
}

@Test func savedOptionsThisVersionDoesNotKnowAreIgnored() throws {
    let text = #"{"algorithmVersion":1,"strategy":"uniform","somethingNew":true}"#
    #expect(try configuration(text) == .uniform)
}

@Test(arguments: [
    // Options the strategy doesn't have.
    #"{"algorithmVersion":1,"strategy":"uniform","grouping":"folder"}"#,
    #"{"algorithmVersion":1,"strategy":"uniform","strength":0.5}"#,
    #"{"algorithmVersion":1,"strategy":"uniform","runLimit":2}"#,
    #"{"algorithmVersion":1,"strategy":"stratified","grouping":"folder","strength":0.5}"#,
    #"{"algorithmVersion":1,"strategy":"distributed","grouping":"folder","strength":0.5}"#,
    #"{"algorithmVersion":1,"strategy":"hierarchical","grouping":"folder"}"#,
    #"{"algorithmVersion":1,"strategy":"hierarchical","strength":0.5}"#,
    // Options that are missing or out of range.
    #"{"algorithmVersion":1,"strategy":"stratified"}"#,
    #"{"algorithmVersion":1,"strategy":"weighted","grouping":"folder"}"#,
    #"{"algorithmVersion":1,"strategy":"weighted","grouping":"folder","strength":1.5}"#,
    #"{"algorithmVersion":1,"strategy":"stratified","grouping":"folder","runLimit":0}"#,
    // Names and versions that this version doesn't know.
    #"{"algorithmVersion":1,"strategy":"sorted"}"#,
    #"{"algorithmVersion":1,"strategy":"stratified","grouping":"camera"}"#,
    #"{"algorithmVersion":2,"strategy":"uniform"}"#,
    #"{"algorithmVersion":0,"strategy":"uniform"}"#,
    #"{"strategy":"uniform"}"#,
])
func savedConfigurationsWithoutAMeaningAreRefused(text: String) {
    #expect(throws: DecodingError.self) { try configuration(text) }
}

@Test func seedsAreSavedAsPlainNumbers() throws {
    let seed = ShuffleSeed(rawValue: .max)
    #expect(try json([seed]) == "[18446744073709551615]")
    let read = try JSONDecoder().decode([ShuffleSeed].self, from: Data("[18446744073709551615]".utf8))
    #expect(read == [seed])
}

@Test func configurationsNameTheGroupingTheyNeed() throws {
    let strength = try #require(ShuffleStrength(0.5))
    #expect(ShuffleConfiguration.uniform.grouping == nil)
    #expect(ShuffleConfiguration.stratified(by: .kind).grouping == .kind)
    #expect(ShuffleConfiguration.weighted(by: .kind, strength: strength).grouping == .kind)
    #expect(ShuffleConfiguration.distributed(by: .kind).grouping == .kind)
    // Every level of the tree starts from each item's own folder.
    #expect(ShuffleConfiguration.hierarchical().grouping == .folder)
}
