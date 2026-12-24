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
            "Spreads each group over the whole order. A small one may first appear late."
        case .hierarchical:
            "Goes in rounds at every level of the folder tree, from the open folder down."
        }
    }

    /// What counts as a group, where the name alone leaves a question open.
    static func explanation(_ grouping: ShuffleGrouping) -> String? {
        switch grouping {
        case .folder:
            "Each folder is a group of its own, however deep it is."
        case .topLevelFolder:
            "Each folder directly in the open one is a group, with everything inside it. The open folder’s own photos are one more."
        case .captureYear, .captureMonth, .captureDay:
            "Photos without a capture date are one more group."
        case .colorLabel:
            "Photos without a label are one more group."
        case .kind:
            nil
        }
    }

    static let progress = "Shuffling photos…"

    /// Also true if the user canceled.
    static let progressEnded = "Shuffling has ended."

    static let includesSubfolders = "Includes photos from subfolders"

    /// Where a photo is, as seen from the open folder, or nil if it is directly in
    /// it. Without this, photos from different folders would look alike.
    static func subfolder(of item: MediaItem, in folder: Folder) -> String? {
        // Swift counts a "/" and an accent after it as one character, so a name that
        // starts with an accent would hide the "/". Scalars keep them apart.
        let path = item.path.displayPath.unicodeScalars.split(separator: "/")
        let depth = folder.path.displayPath.unicodeScalars.split(separator: "/").count
        let folders = path.dropLast().dropFirst(depth)
        return folders.isEmpty ? nil : folders.map { String($0) }.joined(separator: "/")
    }

    static let strengthExplanation =
        "0% treats all photos alike. 100% gives every group the same chance each time."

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
        "Kept where possible, even if that shifts the balance a little. If one group is much larger than the others, the limit can have no effect. In rare cases a run gets longer."

    static let onlyOneFolder =
        "Without subfolders there is only one folder, so there is nothing to balance. Turn this on to balance folders."

    static let seedExplanation =
        "The same seed and settings repeat an order while the photos stay the same. There is one seed for all folders. A new one also changes the others the next time you open them."

    static func problem(_ problem: ShufflePresetNameProblem) -> String {
        switch problem {
        case .empty: "Enter a name."
        case let .taken(name): "There is already a preset named “\(name)”."
        }
    }

    /// Without separators in the number, so that it looks like what can be typed.
    static let seedProblem = "Enter a whole number from \(UInt64.min) to \(UInt64.max)."
}
