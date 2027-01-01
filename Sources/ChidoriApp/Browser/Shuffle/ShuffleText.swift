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

    /// The strategy in use and what it balances, such as "Weighted by folder".
    static func inUse(_ settings: ShuffleSettings) -> String {
        let strategy = ShuffleStrategy(settings.configuration)
        return switch settings.configuration.grouping {
        case nil: name(strategy)
        case _ where strategy == .hierarchical: "\(name(strategy)) by folder tree"
        case let grouping?: "\(name(strategy)) by \(name(grouping).lowercased())"
        }
    }

    /// Why nobody can choose what this strategy balances, or nil if one can.
    static func whyNothingToBalance(_ strategy: ShuffleStrategy) -> String? {
        switch strategy {
        case .uniform: "Uniform treats all photos alike, without groups."
        case .hierarchical: "Hierarchical always follows the folder tree."
        case .stratified, .weighted, .distributed: nil
        }
    }

    /// What one sees with a strategy, in words that tell it apart from the others.
    ///
    /// Folders are large or small. Years, labels and kinds aren't, so they have many or few photos.
    /// Most photos may have no date or label, so these texts never say that one year or label
    /// shows up most.
    ///
    /// - Parameter grouping: What is balanced, or would be with another strategy. Uniform is
    ///   described with it too, to compare. Hierarchical always has folders.
    static func explanation(_ strategy: ShuffleStrategy, by grouping: ShuffleGrouping) -> String {
        let one = noun(grouping)
        let isFolder = grouping == .folder || grouping == .topLevelFolder
        switch strategy {
        case .uniform:
            return isFolder
                ? "Every photo has the same chance. Large \(one)s show up most."
                : "Every photo has the same chance. \(one.capitalized)s with more photos show up more."
        case .stratified:
            if isFolder {
                return "Every \(one) gets its turn. Small ones show up early; the end is only large ones."
            }
            let others = switch grouping {
            case .captureYear, .captureMonth, .captureDay: ", and so do photos without a date"
            case .colorLabel: ", and so do photos without a label"
            case .folder, .topLevelFolder, .kind: ""
            }
            return "Every \(one) gets its turn\(others). What has few photos shows up early; the end is only what has many."
        case .weighted:
            return isFolder
                ? "In between: you decide how much a \(one)’s size counts."
                : "In between: you decide how much the number of photos per \(one) counts."
        case .distributed:
            return isFolder
                ? "Large \(one)s show up most, but each is spread from start to end."
                : "\(one.capitalized)s with more photos show up more, but each is spread from start to end."
        case .hierarchical:
            return "Folders take turns, and so do the subfolders inside each one."
        }
    }

    /// The same for the menu, where choosing is applying.
    static func explanation(
        _ strategy: ShuffleStrategy, by grouping: ShuffleGrouping, turnsOnSubfolders: Bool
    ) -> String {
        explanation(strategy, by: grouping) + (turnsOnSubfolders ? " Turns on Show Photos in Subfolders." : "")
    }

    /// Which strategy balances, for the menu that only has what is balanced. While photos are
    /// sorted, no strategy has a check mark.
    static func shuffles(with strategy: ShuffleStrategy) -> String {
        "Shuffles with \(name(strategy))"
    }

    /// What counts as a group, where the name alone leaves a question open.
    ///
    /// - Parameter inCollection: Whether a smart collection is open. It has photos from
    ///   anywhere, so its folder tree starts at the root folder.
    static func explanation(_ grouping: ShuffleGrouping, inCollection: Bool) -> String? {
        switch grouping {
        case .folder:
            "Each folder is a group of its own, however deep it is."
        case .topLevelFolder:
            inCollection
                ? "Each folder directly in the root folder is a group, with everything inside it. The root folder’s own photos are one more."
                : "Each folder directly in the open one is a group, with everything inside it. The open folder’s own photos are one more."
        case .captureYear, .captureMonth, .captureDay:
            "Photos without a capture date are one more group."
        case .colorLabel:
            "Photos without a label are one more group."
        case .kind:
            nil
        }
    }

    /// What the slider does toward 0%.
    static func weakest(by grouping: ShuffleGrouping) -> String {
        switch grouping {
        case .folder, .topLevelFolder: "Large \(noun(grouping))s more often"
        case .captureYear, .captureMonth, .captureDay, .colorLabel, .kind:
            "\(noun(grouping).capitalized)s with many photos more often"
        }
    }

    /// What the slider does toward 100%.
    static let strongest = "All equally often"

    static let strengthExplanation = "0% is like Uniform, and 100% nearly like Stratified."

    /// - Parameter grouping: That of the configuration, which for a hierarchical
    ///   shuffle is the folder.
    static func runLimit(_ limit: Int, grouping: ShuffleGrouping?) -> String {
        "At most \(limit) in a row from one \(grouping.map(noun) ?? "group")"
    }

    /// One of what is balanced, within a sentence.
    private static func noun(_ grouping: ShuffleGrouping) -> String {
        switch grouping {
        case .folder: "folder"
        case .topLevelFolder: "top-level folder"
        case .captureYear: "year"
        case .captureMonth: "month"
        case .captureDay: "day"
        case .colorLabel: "label"
        case .kind: "kind"
        }
    }

    static let runLimitExplanation =
        "Kept where possible. If one group is much larger than the others, this can make small groups come up less often at first, or have no effect."

    static let turnsOnSubfolders =
        "Applying this also turns on Show Photos in Subfolders. Without them, there is only one folder and nothing to balance."

    /// The same for the menu, where choosing is applying.
    static let balancingTurnsOnSubfolders = "Balancing folders turns on Show Photos in Subfolders"

    static let seedExplanation =
        "The same seed and settings repeat an order while the photos stay the same. One seed counts for all folders and smart collections, until you quit chidori. To see an order again later, copy the seed and enter it again."

    /// Without separators in the number, so that it looks like what can be typed.
    static let seedProblem = "Enter a whole number from \(UInt64.min) to \(UInt64.max)."
}
