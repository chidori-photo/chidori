/// What the user gave one photo: a color label and keywords, by ID.
public struct Annotations: Equatable, Sendable {
    public var label: Label?
    public var keywordIDs: Set<Int64>

    public init(label: Label? = nil, keywordIDs: Set<Int64> = []) {
        self.label = label
        self.keywordIDs = keywordIDs
    }

    public var isEmpty: Bool { label == nil && keywordIDs.isEmpty }
}

/// What the user gave an item since its file was last read (`MediaItem.unreadChange`).
///
/// If another photo turns out to be in the item's place, this tells what belongs to which of
/// the two (decision 0017, section 8): what was given since then is for the photo in the file,
/// and everything else is for the one that the item had before.
///
/// Undo takes a gift back, and redo gives it again. So a label or keyword that undo brings back
/// belongs to the same photo as before, although only its value comes back.
public struct GivenAnnotations: Hashable, Sendable {
    public struct GivenLabel: Hashable, Sendable {
        public let label: Label
        /// The label that the first photo had until then. It gets that back.
        public let replaced: Label?

        public init(_ label: Label, replacing replaced: Label?) {
            self.label = label
            self.replaced = replaced
        }
    }

    /// Whether the item had anything when its file was last read. Then the item belongs to its
    /// first photo, also if the user took all of that away since.
    public let hadAny: Bool
    /// The labels that were given and not taken back by undo, the newest last. Only the newest
    /// can be on the item, or one that it had before.
    public private(set) var labels: [GivenLabel]
    /// How often each keyword was given and not taken back by undo. The user can remove one and
    /// give it again.
    public private(set) var keywordCounts: [Int64: Int]

    public init(hadAny: Bool, labels: [GivenLabel] = [], keywordCounts: [Int64: Int] = [:]) {
        self.hadAny = hadAny
        self.labels = labels
        self.keywordCounts = keywordCounts
    }

    private func isGiven(_ label: Label) -> Bool { labels.last?.label == label }

    /// The user gave a label in place of `old`.
    public mutating func give(_ label: Label, replacing old: Label?) {
        let replaced = old.flatMap { isGiven($0) ? labels.last?.replaced : $0 }
        labels.append(GivenLabel(label, replacing: replaced))
    }

    public mutating func give(keywordIDs: [Int64]) {
        for id in keywordIDs { keywordCounts[id, default: 0] += 1 }
    }

    /// Undo took a label back. It does nothing if that was given before the file was last read.
    public mutating func takeBack(_ label: Label) {
        if isGiven(label) { labels.removeLast() }
    }

    public mutating func takeBack(keywordIDs: [Int64]) {
        for id in keywordIDs {
            let count = keywordCounts[id] ?? 0
            keywordCounts[id] = count > 1 ? count - 1 : nil
        }
    }

    /// Divides what an item has now between its first photo and the one in its file.
    ///
    /// A label that was replaced goes back to the first photo, because the user saw the other
    /// one when they replaced it. What the user took away, neither has.
    public func divide(_ now: Annotations) -> (first: Annotations, inFile: Annotations) {
        let given = now.keywordIDs.filter { keywordCounts[$0] != nil }
        let hasGivenLabel = now.label.map(isGiven) ?? false
        return (
            first: Annotations(
                label: hasGivenLabel ? labels.last?.replaced : now.label, keywordIDs: now.keywordIDs.subtracting(given)
            ),
            inFile: Annotations(label: hasGivenLabel ? now.label : nil, keywordIDs: given)
        )
    }
}
