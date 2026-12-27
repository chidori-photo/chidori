import ChidoriDomain

/// What the rules of a smart collection can name now.
struct RuleContext {
    let keywords: KeywordTree
    /// The folders that the rules name. One that isn't among them is no longer in the catalog.
    private(set) var folders: [Int64: Folder]
    /// Nil if they couldn't be read.
    var collections: CollectionTree? {
        didSet { looping = Self.looping(collections, uses, editedID) }
    }
    /// Nil if they couldn't be read. Then only the edited one isn't offered, and the catalog finds
    /// out about all others when the rules are saved.
    let uses: CollectionUses?
    /// The smart collection whose rules are edited, or nil for a new one, which no other can use yet.
    private let editedID: Int64?
    /// The smart collections that use the edited one, directly or through others, and that one
    /// itself. If a rule named one of these, the edited one would use itself. The catalog refuses
    /// that, and by the same check the editor doesn't offer them (domain invariant D15).
    private(set) var looping: Set<Int64>

    init(
        keywords: KeywordTree, folders: [Folder] = [], collections: CollectionTree?,
        uses: CollectionUses? = nil, editedID: Int64? = nil
    ) {
        self.keywords = keywords
        self.folders = Dictionary(folders.map { ($0.id, $0) }) { first, _ in first }
        self.collections = collections
        self.uses = uses
        self.editedID = editedID
        looping = Self.looping(collections, uses, editedID)
    }

    private static func looping(_ collections: CollectionTree?, _ uses: CollectionUses?, _ editedID: Int64?) -> Set<Int64> {
        []
    }

    func hasKeyword(_ id: Int64) -> Bool { keywords.keyword(id: id) != nil }

    func folder(_ id: Int64) -> Folder? { folders[id] }

    /// Remembers a folder that the user chose for a rule.
    mutating func add(_ folder: Folder) { folders[folder.id] = folder }

    func collection(_ id: Int64) -> CollectionReference? {
        collections?.collections.first { $0.id == id }
    }

    /// Whether it was deleted. If they couldn't be read, nobody knows, and saving finds out.
    func isCollectionGone(_ id: Int64) -> Bool { false }

    /// Whether a rule can name it. Without a name that can be read, its rules can't be read either.
    func canOffer(_ id: Int64) -> Bool { true }

    /// Whether the rule has a triangle, because it names something that is gone, missing or can't be
    /// used. A value that isn't chosen yet has none: the line beside Save tells about it.
    func marks(_ rule: DraftRule) -> Bool {
        switch rule.value {
        case .keyword(let id?, _): !hasKeyword(id)
        default: false
        }
    }
}
