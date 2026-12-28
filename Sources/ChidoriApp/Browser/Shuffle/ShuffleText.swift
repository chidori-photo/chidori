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

    /// What a strategy does, in one line that tells it apart from the others.
    static func explanation(_ strategy: ShuffleStrategy) -> String {
        switch strategy {
        case .uniform:
            "Treats all photos alike. Large groups fill most of the view."
        case .stratified:
            "Goes in rounds: one photo from every group that has any left."
        case .weighted:
            "Picks a random group each time. You set how much large ones are favored."
        case .distributed:
            "Spaces each group evenly. Large ones still fill most of the view, as with Uniform."
        case .hierarchical:
            "Goes in rounds at every level of the folder tree."
        }
    }

    /// The same for the menu, where choosing is applying.
    static func explanation(_ strategy: ShuffleStrategy, turnsOnSubfolders: Bool) -> String {
        explanation(strategy) + (turnsOnSubfolders ? " Turns on Show Photos in Subfolders." : "")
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

    static let strengthExplanation =
        "0% is like Uniform. At 100%, every group has the same chance each time, nearly like Stratified."

    /// - Parameter grouping: That of the configuration, which for a hierarchical
    ///   shuffle is the folder.
    static func runLimit(_ limit: Int, grouping: ShuffleGrouping?) -> String {
        let group = switch grouping {
        case .folder: "folder"
        case .topLevelFolder: "top-level folder"
        case .captureYear: "year"
        case .captureMonth: "month"
        case .captureDay: "day"
        case .colorLabel: "label"
        case .kind: "kind"
        case nil: "group"
        }
        return "At most \(limit) in a row from one \(group)"
    }

    static let runLimitExplanation =
        "Kept where possible. If one group is much larger than the others, this can make small groups come up less often at first, or have no effect. In rare cases a run gets longer."

    static let turnsOnSubfolders =
        "Applying this also turns on Show Photos in Subfolders. Without them, there is only one folder and nothing to balance."

    /// The same for the menu, where choosing is applying.
    static let balancingTurnsOnSubfolders = "Balancing folders turns on Show Photos in Subfolders"

    static let seedExplanation =
        "The same seed and settings repeat an order while the photos stay the same. One seed counts for all folders and smart collections, until you quit chidori. To see an order again later, copy the seed and enter it again."

    /// Without separators in the number, so that it looks like what can be typed.
    static let seedProblem = "Enter a whole number from \(UInt64.min) to \(UInt64.max)."
}
