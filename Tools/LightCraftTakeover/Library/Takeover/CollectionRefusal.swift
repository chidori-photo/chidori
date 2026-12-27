/// How many albums LightCraft follows when each uses the next one, the first included
/// (`MAX_ALBUM_DEPTH` in its `rules.rs`).
let maxChain = 32

/// Why a smart collection isn't taken over. One that finds other photos than in LightCraft would be
/// worse than none, because nobody would notice.
public enum CollectionRefusal: Error, Encodable, Equatable, Sendable {
    // The rules
    /// chidori has nothing for this field, or something else than in LightCraft.
    case field(String)
    /// The same for a choice outside of the rules, such as stars in the filter bar.
    case filter(String)
    case comparison(field: String, String)
    /// chidori has nothing for this value, or it means nothing in LightCraft either.
    case value(field: String, String)
    /// chidori only knows whether a photo has any keyword.
    case keywordCount(String, String)
    /// A group without rules finds everything or nothing.
    case emptyGroup
    /// More than `RuleTree` takes, in number or in depth.
    case tooManyRules
    /// chidori can't open it, because it needs too many others.
    case tooLarge
    /// LightCraft gives up after 32 albums that use each other in a row, and takes the next one for empty.
    case tooDeep

    // What it would find
    /// Its rules don't say the same in chidori, for photos that both programs have. The numbers are
    /// against LightCraft's rules for what chidori knows about these photos, so no other label, keyword
    /// or date counts. The paths are those of a few of them.
    case findsOthers(more: Int, fewer: Int, paths: [String])
    /// It uses one that an earlier run took over, and that has other rules in LightCraft by now, which
    /// this program doesn't know.
    case notComparable

    // What the rules name
    case noKeyword(String)
    /// It fits, but was left out, or was deleted in chidori since an earlier run.
    case missingKeyword([String])
    /// LightCraft finds it in the path of the root folder too, which chidori doesn't look at. Or it
    /// is a folder outside of that.
    case outsideRoot(String)
    /// It ends in the middle of a full path below the root folder, so it can be the beginning of the names
    /// of several folders.
    case noSlashAtTheEnd(String)
    /// The full path of a folder that chidori doesn't have, at least not yet.
    case unknownFolder(String)
    /// The full path of a folder with photos that LightCraft knows by another mount point.
    case severalMountPoints(String)
    case usesRefused([String])
    /// A collection that photos were put in by hand.
    case usesNormal([String])
    case usesFolder([String])
    case usesDeleted(UInt64)
    /// An earlier run took it over, and it was deleted in chidori since.
    case usesRemoved([String])
    /// It uses one that an earlier run took over, and that chidori can't open, because a keyword or
    /// folder in its rules was deleted since.
    case usesBroken
    /// It uses itself, directly or through others. It is empty in LightCraft.
    case loop

    // Its place
    /// Its name, or that of a folder that it is in, has nothing that can be seen.
    case name
    /// An earlier run took over a folder that it is in, which was deleted in chidori since.
    case folderRemoved
}

extension CollectionRefusal {
    var text: String {
        func shown(_ path: [String]) -> String { "“\(path.joined(separator: " > "))”" }
        return switch self {
        case .field(let field): "chidori has no rule like “\(field)”"
        case .filter(let name): "it has a filter “\(name)” outside of its rules, which chidori doesn't have"
        case .comparison(let field, let comparison): "chidori can't compare “\(field)” with “\(comparison)”"
        case .value(let field, let value): "chidori has nothing for “\(value)” in “\(field)”"
        case .keywordCount(let comparison, let number):
            "chidori doesn't count keywords, so it has nothing for “keywordCount \(comparison) \(number)”. It only knows whether a photo has any"
        case .emptyGroup: "it has no rules, or a group without any"
        case .tooManyRules: "it has too many rules, or too many levels of them"
        case .tooLarge: "it uses too many other collections"
        case .tooDeep: "it uses more than \(maxChain - 1) collections in a row, and LightCraft takes the last ones for empty"
        case .findsOthers(let more, let fewer, let paths):
            "its rules would find other photos in chidori than LightCraft's rules do for the same labels, keywords and dates (\(more) more, \(fewer) fewer), such as \(paths.joined(separator: ", "))"
        case .notComparable: "it uses a collection whose rules in LightCraft are others by now, which this program doesn't know"
        case .noKeyword(let text): "no keyword fits “\(text)”"
        case .missingKeyword(let path): "it names the keyword “\(path.joined(separator: "|"))”, which was left out or deleted in chidori"
        case .outsideRoot(let text): "“\(text)” can be part of the path of chidori's root folder, or is outside of it"
        case .noSlashAtTheEnd(let text): "“\(text)” ends in the middle of the path of a folder. With a “/” at its end, it means that folder"
        case .unknownFolder(let text): "chidori doesn't know the folder “\(text)” for sure"
        case .severalMountPoints(let text): "LightCraft knows photos in “\(text)” by another mount point too, and doesn't find them"
        case .usesRefused(let path): "it uses \(shown(path)), which is refused"
        case .usesNormal(let path): "it uses \(shown(path)), a collection without rules"
        case .usesFolder(let path): "it uses \(shown(path)), a folder"
        case .usesDeleted(let id): "it uses a collection that was deleted in LightCraft (number \(id))"
        case .usesRemoved(let path): "it uses \(shown(path)), which was deleted in chidori"
        case .usesBroken: "it uses a collection that chidori can't open, because a keyword or folder in its rules was deleted"
        case .loop: "it uses itself, so it is empty in LightCraft"
        case .name: "its name, or that of its folder, has nothing that can be seen"
        case .folderRemoved: "its folder was deleted in chidori"
        }
    }
}
