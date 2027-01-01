/// The changes that can be undone and redone, the newest last (decision 0021, section 4).
///
/// There is one for all kinds of changes, so undo always takes back what the user did last.
///
/// It exists only in memory. Undoing a change makes a new one, which redo takes back in
/// the same way. So redo restores exactly what undo changed, and never touches a photo
/// that undo left out.
public struct UndoHistory: Sendable {
    /// What the user did, for the names of the menu items.
    public enum Action: Hashable, Sendable {
        case setLabel(Label)
        case removeLabel
        /// Giving stars, rejecting, or removing the rating.
        case rate(Rating)
        /// Several keywords can be typed at once.
        case addKeywords(count: Int)
        /// Moving one, or moving some and giving them or others to photos.
        case moveKeywords(count: Int)
        case removeKeyword
        case renameKeyword
        case deleteKeyword
        /// The same for folders. Nil removes their labels. `count` is how many really changed.
        case labelFolders(Label?, count: Int)
        /// With a smart collection or a collection folder.
        case collections(CollectionAction, isFolder: Bool)
    }

    public enum CollectionAction: Hashable, CaseIterable, Sendable {
        case create, duplicate, rename, move
        /// Saving what the editor has: the rules, and with them perhaps a name and a place.
        case edit
        case delete
    }

    /// What undo and redo would take back or do again, or nil if there is nothing.
    public struct State: Hashable, Sendable {
        public let undo: Action?
        public let redo: Action?
        /// Whether the user's last change did nothing. Then both are older than what the user
        /// may want to take back.
        public let isAfterEmptyChange: Bool

        public init(undo: Action? = nil, redo: Action? = nil, isAfterEmptyChange: Bool = false) {
            self.undo = undo
            self.redo = redo
            self.isAfterEmptyChange = isAfterEmptyChange
        }
    }

    /// An undo or redo that is done.
    public struct Result: Equatable, Sendable {
        /// What was undone or done again.
        public let action: Action
        public let undone: UndoneChange
        /// The change that it was about (`record`).
        public let changeID: Int
        /// Where the photos or folders of that change were when the user made it.
        public let folder: CommonFolder?
    }

    private struct Step {
        let number: Int
        let action: Action
        let change: UndoableChange
        /// Unlike `number`, it stays the same when the step is undone and done again.
        let changeID: Int
        let folder: CommonFolder?
    }

    private let maxSteps: Int
    private let maxPhotos: Int
    private var undoSteps: [Step] = []
    private var redoSteps: [Step] = []
    private var isAfterEmptyChange = false
    /// How many steps there ever were.
    private var stepCount = 0

    /// A photo takes 32 bytes in a step, and arrays have room for up to twice as many as
    /// they hold. So a million photos take 64 MB at most. The newest step always stays,
    /// however many photos it has.
    public init(maxSteps: Int = 100, maxPhotos: Int = 1_000_000) {
        self.maxSteps = maxSteps
        self.maxPhotos = maxPhotos
    }

    public var state: State {
        State(undo: undoSteps.last?.action, redo: redoSteps.last?.action, isAfterEmptyChange: isAfterEmptyChange)
    }

    /// The number of the change that undo would take back, or nil if there is none. Each step has one
    /// of its own, also one that redo did again. So whoever offers to undo one change can tell whether
    /// it still is the newest.
    public var newestStep: Int? { undoSteps.last?.number }

    /// Adds a change that the user made, and forgets what could be redone. A change
    /// that did nothing isn't one, so it leaves both as they are. It is only remembered that
    /// it came last, because the user can take it for what undo would take back.
    ///
    /// - Parameter folder: Where the photos or folders are. Only for telling the user later.
    /// - Returns: The ID of the change, or nil if it did nothing. No other one has it until chidori quits.
    @discardableResult
    public mutating func record(_ action: Action, _ change: UndoableChange, in folder: CommonFolder? = nil) -> Int? {
        isAfterEmptyChange = change.isEmpty
        guard !change.isEmpty else { return nil }
        redoSteps = []
        stepCount += 1
        undoSteps.append(Step(number: stepCount, action: action, change: change, changeID: stepCount, folder: folder))
        var photoCount = undoSteps.reduce(0) { $0 + $1.change.photoCount }
        while undoSteps.count > 1, undoSteps.count > maxSteps || photoCount > maxPhotos {
            photoCount -= undoSteps.removeFirst().change.photoCount
        }
        return stepCount
    }

    /// Undoes the newest change, or returns nil if there is none.
    ///
    /// `restore` writes to the catalog. If it throws, the step stays where it is.
    public mutating func undo(_ restore: (UndoableChange) throws -> UndoneChange) rethrows -> Result? {
        try finish(Self.move(from: &undoSteps, to: &redoSteps, numbered: &stepCount, restore))
    }

    /// Takes back the last undo in the same way.
    public mutating func redo(_ restore: (UndoableChange) throws -> UndoneChange) rethrows -> Result? {
        try finish(Self.move(from: &redoSteps, to: &undoSteps, numbered: &stepCount, restore))
    }

    /// From now on, the undo or redo that is done is what the user did last.
    private mutating func finish(_ result: Result?) -> Result? {
        if result != nil {
            isAfterEmptyChange = false
        }
        return result
    }

    private static func move(
        from steps: inout [Step], to others: inout [Step], numbered stepCount: inout Int,
        _ restore: (UndoableChange) throws -> UndoneChange
    ) rethrows -> Result? {
        guard let step = steps.last else { return nil }
        let undone = try restore(step.change)
        steps.removeLast()
        // If everything was left out, there is nothing to take back.
        if !undone.change.isEmpty {
            stepCount += 1
            others.append(Step(
                number: stepCount, action: step.action, change: undone.change, changeID: step.changeID,
                folder: step.folder))
        }
        return Result(action: step.action, undone: undone, changeID: step.changeID, folder: step.folder)
    }
}
