import ChidoriDomain

/// Names and explanations for shuffling.
enum ShuffleText {
    static func name(_ strategy: ShuffleStrategy) -> String { "" }
    static func name(_ grouping: ShuffleGrouping) -> String { "" }
    static func problem(_ problem: ShufflePresetNameProblem) -> String { "" }
    static let seedProblem = ""
}
