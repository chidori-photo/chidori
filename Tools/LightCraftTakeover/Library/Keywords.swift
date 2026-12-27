/// The levels of a keyword such as `Italy|Rome`. Like LightCraft, it leaves out empty ones and
/// the spaces around each.
func keywordLevels(_ keyword: String) -> [String] {
    // Scalars instead of characters: `|` followed by a combining accent is another `Character`.
    keyword.unicodeScalars.split(separator: "|").compactMap { trimmedAsInLightCraft(String($0)) }
}

/// Without the spaces around it, or `nil` if there is nothing else.
func trimmedAsInLightCraft(_ name: String) -> String? {
    let scalars = name.unicodeScalars
    guard let first = scalars.firstIndex(where: { !$0.properties.isWhitespace }),
          let last = scalars.lastIndex(where: { !$0.properties.isWhitespace }) else { return nil }
    return String(scalars[first...last])
}

/// In lower case as Rust does it, which LightCraft compares keywords with: a capital sigma at the
/// end of a word becomes "ς". Swift's `lowercased()` always makes it "σ", and then "ΟΔΟΣ" and
/// "Οδος" would be two keywords.
func lowercasedAsInLightCraft(_ name: String) -> String {
    let scalars = name.unicodeScalars
    guard scalars.contains("Σ") else { return name.lowercased() }
    /// Whether the nearest scalar that isn't an accent, an apostrophe or the like is a letter with a case.
    func startsWithLetter(_ scalars: some Sequence<Unicode.Scalar>) -> Bool {
        scalars.first { !$0.properties.isCaseIgnorable }?.properties.isCased ?? false
    }
    return scalars.indices.map { index in
        guard scalars[index] == "Σ" else { return scalars[index].properties.lowercaseMapping }
        let isLast = startsWithLetter(scalars[..<index].reversed())
            && !startsWithLetter(scalars[scalars.index(after: index)...])
        return isLast ? "ς" : "σ"
    }.joined()
}

/// Text that is only equal to the same Unicode scalars, as in LightCraft.
///
/// To Swift's `==`, an "é" is the same whether it is one scalar or an "e" with an accent after
/// it. LightCraft has two keywords then, and the report has to say so before chidori makes one
/// of them.
struct ExactText: Hashable, Sendable {
    let text: String

    static func == (one: Self, other: Self) -> Bool { one.text.utf8.elementsEqual(other.text.utf8) }

    func hash(into hasher: inout Hasher) {
        var text = text
        text.withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
    }
}

/// Puts the keywords of the list and of the photos together as LightCraft shows them: names that
/// differ only by case are one keyword under the same parent, spelled as where it comes first.
/// The list comes first, then the photos by ID.
///
/// LightCraft's own tree ends after 64 levels. This one doesn't, so that nothing is left out
/// without a word.
struct KeywordTreeBuilder {
    private struct Place: Hashable {
        /// The position of the parent, or -1 at the top.
        let parent: Int
        let lowercased: ExactText
    }

    private struct Entry {
        let parent: Int
        var name: String
        /// Only seen on photos that LightCraft's tree leaves out: browsed and deleted ones.
        var isHidden: Bool
        var info = KeywordInfo()
    }

    private var entries: [Entry] = []
    private var positions: [Place: Int] = [:]
    /// Where the last of the levels is that were added already, and whether by a photo that the
    /// tree leaves out.
    private var added: [[ExactText]: (position: Int, isHidden: Bool)] = [:]

    mutating func add(_ keyword: ListedKeyword) {
        guard let position = add(keyword.levels, isHidden: false) else { return }
        entries[position].info = keyword.info
    }

    mutating func add(_ photo: LightCraftPhoto) {
        for levels in photo.keywords { add(levels, isHidden: photo.isDeleted || photo.isBrowsed) }
    }

    /// Returns the position of the last level.
    @discardableResult
    private mutating func add(_ levels: [String], isHidden: Bool) -> Int? {
        // Millions of photos share a few thousand keywords.
        let key = levels.map(ExactText.init)
        if let before = added[key], !before.isHidden || isHidden { return before.position }
        var parent = -1
        for name in levels {
            let place = Place(parent: parent, lowercased: ExactText(text: lowercasedAsInLightCraft(name)))
            if let position = positions[place] {
                if entries[position].isHidden, !isHidden {
                    entries[position].name = name
                    entries[position].isHidden = false
                }
                parent = position
            } else {
                entries.append(Entry(parent: parent, name: name, isHidden: isHidden))
                parent = entries.count - 1
                positions[place] = parent
            }
        }
        guard parent >= 0 else { return nil }
        added[key] = (parent, isHidden)
        return parent
    }

    /// Where each spelling that was added is in `keywords`.
    var positionsBySpelling: [[ExactText]: Int] { added.mapValues(\.position) }

    /// Each one after its parent.
    var keywords: [LightCraftKeyword] {
        var keywords: [LightCraftKeyword] = []
        for entry in entries {
            let parent = entry.parent < 0 ? nil : entry.parent
            keywords.append(LightCraftKeyword(
                path: (parent.map { keywords[$0].path } ?? []) + [entry.name], parent: parent,
                synonymCount: entry.info.synonymCount, hasExportOptions: entry.info.hasExportOptions, isPerson: entry.info.isPerson))
        }
        return keywords
    }
}

/// What LightCraft's keyword list says about a keyword.
struct KeywordInfo {
    var synonymCount = 0
    var hasExportOptions = false
    var isPerson = false
}

struct ListedKeyword {
    let levels: [String]
    let info: KeywordInfo
}

/// The keywords that were created on their own, or have options, by their path as LightCraft
/// compares it.
func readKeywordList(_ snapshot: Snapshot) throws -> [ExactText: ListedKeyword] {
    var list: [ExactText: ListedKeyword] = [:]
    try snapshot.readPart("keyword_list") { reader in
        try reader.members { reader, key in
            var path = ""
            var info = KeywordInfo()
            try reader.members(.listedKeyword) { reader, key in
                switch key {
                case "path": path = try reader.string()
                default: info = try readKeywordInfo(&reader)
                }
            }
            let keyword = ListedKeyword(levels: keywordLevels(path), info: info)
            guard list.updateValue(keyword, forKey: ExactText(text: try key.text())) == nil else {
                throw LibraryRefusal.repeatedKey(file: reader.file, key.source)
            }
        }
    }
    return list
}

func readKeywordInfo(_ reader: inout JSONReader) throws -> KeywordInfo {
    var info = KeywordInfo()
    try reader.members(.keywordInfo) { reader, key in
        switch key {
        case "synonyms":
            try reader.elements { reader in
                _ = try reader.string()
                info.synonymCount += 1
            }
        case "includeOnExport", "exportContaining", "exportSynonyms":
            // On, unless he turned it off.
            if try !reader.bool() { info.hasExportOptions = true }
        case "person": info.isPerson = try reader.bool()
        default: try reader.skipValue()
        }
    }
    return info
}
