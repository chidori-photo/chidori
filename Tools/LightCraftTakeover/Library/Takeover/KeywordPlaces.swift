import ChidoriDomain
import ChidoriPersistence
import Foundation

/// A keyword as LightCraft compares it, so that one whose case has changed is still the same.
func comparedPath(_ levels: [String]) -> ExactText {
    ExactText(text: levels.map(lowercasedAsInLightCraft).joined(separator: "|"))
}

/// Which keywords the maintainer leaves out, by their position in `keywords`: those that the file
/// names, and all that are inside them.
///
/// The file has one keyword on each line, as the report writes it: `Places|Italy`. There are no
/// comments, because a keyword can begin with any character. What can't be seen may be written as the
/// report shows it, such as `\u{200B}`. A line that is no keyword stops the
/// run, or a typing mistake would bring along what he wanted to leave out.
func keywordsToLeaveOut(_ file: URL, among keywords: [LightCraftKeyword]) throws -> [Bool] {
    // Text that is only made of bytes, or Swift would take "\r\n" for one character.
    let lines = try String(contentsOf: file, encoding: .utf8).unicodeScalars.split { $0 == "\n" || $0 == "\r" }
        .map { keywordLevels(String($0)) }.filter { !$0.isEmpty }
    func key(_ path: [String]) -> ExactText { comparedPath(path.map(visible)) }
    var named = Set(lines.map(key))
    let known = Set(keywords.lazy.map { key($0.path) })
    let unknown = lines.filter { !known.contains(key($0)) }
    guard unknown.isEmpty else {
        throw TakeoverRefusal.unknownKeywordsToLeaveOut(unknown.map { $0.joined(separator: "|") })
    }
    return keywords.map { keyword in
        let path = key(keyword.path)
        guard named.contains(path) || keyword.parent.map({ named.contains(key(keywords[$0].path)) }) ?? false
        else { return false }
        // So those inside this one are left out too. They come later.
        named.insert(path)
        return true
    }
}

/// The names that chidori would refuse, change, or put together. Then no keyword is created.
func keywordProblems(_ keywords: [LightCraftKeyword], leftOut: [Bool]) -> [KeywordProblem] {
    struct Place: Hashable {
        let parent: Int?
        let name: String
    }
    var taken: [Place: Int] = [:]
    var problems: [KeywordProblem] = []
    for (position, keyword) in keywords.enumerated() where !leftOut[position] {
        func add(_ reason: KeywordProblem.Reason) { problems.append(KeywordProblem(path: keyword.path, reason: reason)) }
        guard let typed = keyword.path.last else { continue }
        do {
            let name = try KeywordName(typed)
            if !name.text.unicodeScalars.elementsEqual(typed.unicodeScalars) { add(.changed(to: name.text)) }
            let place = Place(parent: keyword.parent, name: name.canonicalText)
            if let other = taken[place] { add(.sameAs(keywords[other].path)) } else { taken[place] = position }
        } catch let error as KeywordTextError {
            add(.refused(error))
        } catch {
            // `KeywordName` throws nothing else.
            add(.refused(.emptyName))
        }
    }
    return problems
}

/// What became of a keyword of LightCraft.
enum KeywordPlace: Equatable {
    case chidori(id: Int64, isNew: Bool)
    /// The maintainer named it, or one that it is in.
    case leftOut
    /// An earlier run created it, or the one that it is in, and it was deleted in chidori since.
    case removedInChidori

    var id: Int64? {
        if case .chidori(let id, _) = self { id } else { nil }
    }
}

/// Finds or creates the keywords in the copy of the catalog, all of them or none, also those
/// without photos.
///
/// - Parameter before: Those of earlier runs, which may have another name or place in chidori by
///   now. Such a keyword is still the same one, and new ones go inside it where it is now.
func placeKeywords(
    _ keywords: [LightCraftKeyword], leftOut: [Bool], before: [ExactText: Int64], in catalog: CatalogDatabase
) throws -> [KeywordPlace] {
    let tree = try catalog.keywordTree()
    var places: [KeywordPlace?] = []
    /// As they are, or will be, in chidori.
    var paths: [[String]] = []
    for (position, keyword) in keywords.enumerated() {
        var place: KeywordPlace?
        var path: [String] = []
        if leftOut[position] {
            place = .leftOut
        } else if let id = before[comparedPath(keyword.path)] {
            path = tree.path(of: id).map(\.name.text)
            place = path.isEmpty ? .removedInChidori : .chidori(id: id, isNew: false)
        } else if let parent = keyword.parent, places[parent] == .removedInChidori {
            place = .removedInChidori
        } else {
            path = (keyword.parent.map { paths[$0] } ?? []) + keyword.path.suffix(1)
        }
        places.append(place)
        paths.append(path)
    }
    let missing = places.indices.filter { places[$0] == nil }
    let created = try catalog.createKeywords(missing.map { paths[$0] })
    let new = Set(created.newKeywords.map(\.id))
    for (position, id) in zip(missing, created.keywordIDs) {
        places[position] = .chidori(id: id, isNew: new.contains(id))
    }
    return places.compactMap(\.self)
}
