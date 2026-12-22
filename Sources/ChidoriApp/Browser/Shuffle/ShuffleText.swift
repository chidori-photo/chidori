import ChidoriDomain

/// Names and explanations for shuffling, for menus and the shuffle settings.
///
/// Decision 0019 says what each strategy guarantees. The texts promise no more.
enum ShuffleText {
    static func name(_ strategy: ShuffleStrategy) -> String {
        switch strategy {
        case .uniform: "Uniform"
        case .stratified: "Stratified"
        case .weighted: "Weighted"
        case .distributed: "Distributed"
        case .hierarchical: "Hierarchical"
        }
    }

    static func name(_ grouping: ShuffleGrouping) -> String {
        switch grouping {
        case .folder: "Folder"
        case .topLevelFolder: "Top-Level Folder"
        case .captureYear: "Capture Year"
        case .captureMonth: "Capture Month"
        case .captureDay: "Capture Day"
        case .colorLabel: "Color Label"
        case .kind: "Kind"
        }
    }

    /// The names of saved presets are in the presets themselves.
    static func name(_ preset: BuiltInShufflePreset) -> String {
        switch preset {
        case .uniform: "Uniform"
        case .balancedFolders: "Balanced Folders"
        case .balancedCaptureYears: "Balanced Capture Years"
        case .hierarchicalFolders: "Hierarchical Folders"
        }
    }

    static func problem(_ problem: ShufflePresetNameProblem) -> String {
        switch problem {
        case .empty: "Enter a name."
        case let .taken(name): "There is already a preset named “\(name)”."
        }
    }

    /// Without separators in the number, so that it looks like what can be typed.
    static let seedProblem = "Enter a whole number from \(UInt64.min) to \(UInt64.max)."
}
