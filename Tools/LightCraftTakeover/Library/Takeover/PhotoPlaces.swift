import ChidoriDomain
import Foundation

/// Finds out where in chidori's folders the photos of LightCraft would be.
///
/// LightCraft stores full paths, which begin with the place where the Mac shows the volume, such as
/// `/Volumes/photos`. chidori's begin at the volume. Both are compared as chidori compares paths:
/// without regard to case and to how accents are stored.
struct PhotoPlaces {
    enum Folder {
        /// chidori has it. `isComplete` says whether it knows everything that is in it now.
        case known(id: Int64, isComplete: Bool)
        /// chidori doesn't have it. `isGone` says whether it has the folder above completely, so
        /// that this one can't be there anymore.
        case unknown(isGone: Bool)
        /// It, or one above it, has a second name that differs only by case or by how accents are
        /// stored, and LightCraft doesn't call it exactly as chidori does. So the two programs can have
        /// read different ones.
        case secondSpelling
        case outsideRoot
        case otherVolume
        case unusable
    }

    /// A photo's file. Two records with equal keys are of the same file.
    struct Place {
        let folder: Folder
        let folderKey: String
        let name: String
        /// The folder as LightCraft writes it, if chidori doesn't write it like that, or if it has a
        /// second name.
        let respelledFolder: String?
    }

    private struct Resolved {
        let folder: Folder
        let key: String
        /// The position of the mount point that the path begins with.
        var mountPoint: Int?
        var spelling: TakeoverReport.RespelledFolder.Spelling?
    }

    private struct KnownFolder {
        let id: Int64
        let path: String
        let isComplete: Bool
        let knowsSubfolders: Bool
    }

    private let mountPoints: [[String]]
    private let rootKey: String
    private let folders: [String: KnownFolder]
    /// The folders with a second name, by their keys: the name that chidori uses.
    private let namesInUse: [String: String]
    /// Those, and all inside them.
    let doubtfulFolderIDs: [Int64]
    /// Millions of photos are in some ten thousand folders. To the last byte, because below a folder with two
    /// names the answer depends on which of them it is, and they can be the same text to Swift.
    private var places: [ExactText: Resolved] = [:]

    init(mountPoints: [String], root: RelativePath, folders: [ChidoriDomain.Folder]) throws {
        self.mountPoints = try mountPoints.map { mountPoint in
            guard mountPoint.utf8.first == UInt8(ascii: "/"), mountPoint != "/" else {
                guard mountPoint == "/" else { throw TakeoverRefusal.invalidMountPoint(mountPoint) }
                return []
            }
            guard let path = try? RelativePath(String(mountPoint.utf8.drop { $0 == UInt8(ascii: "/") })!) else {
                throw TakeoverRefusal.invalidMountPoint(mountPoint)
            }
            return RelativePath.components(of: path.canonicalKey)
        }
        rootKey = root.canonicalKey
        let namesInUse = Dictionary(uniqueKeysWithValues: folders.filter { $0.otherName != nil }
            .map { ($0.path.canonicalKey, $0.path.lastComponent) })
        self.namesInUse = namesInUse
        doubtfulFolderIDs = namesInUse.isEmpty ? [] : folders
            .filter { folder in namesInUse.keys.contains { isSameOrInside(folder.path.canonicalKey, $0) } }.map(\.id)
        self.folders = Dictionary(uniqueKeysWithValues: folders.map { folder in
            // A missing folder has nothing anymore, which is just as sure.
            let isComplete = folder.isMissing || folder.indexState == .indexed && folder.failure == nil
            return (folder.path.canonicalKey, KnownFolder(
                id: folder.id, path: folder.path.displayPath, isComplete: isComplete, knowsSubfolders: folder.isMissing || folder.subfoldersKnown))
        })
    }

    /// `nil` if the path has no name that a file could have.
    mutating func place(of path: String) -> Place? {
        // A slash is always a byte of its own in UTF-8. As a `Character`, it could be hidden by an
        // accent after it.
        guard let slash = path.utf8.lastIndex(of: UInt8(ascii: "/")),
              let name = try? RelativePath(String(path[path.utf8.index(after: slash)...])) else { return nil }
        let folderPath = String(path[..<slash])
        let key = ExactText(text: folderPath)
        let folder: Resolved
        if let known = places[key] {
            folder = known
        } else {
            folder = resolve(folderPath)
            places[key] = folder
        }
        return Place(
            folder: folder.folder, folderKey: folder.key, name: name.canonicalKey,
            respelledFolder: folder.spelling == nil ? nil : folderPath)
    }

    /// Where a folder of LightCraft would be, and what is to say about its name.
    func folder(at path: String) -> (folder: Folder, respelled: TakeoverReport.RespelledFolder?) {
        let resolved = resolve(path)
        return (resolved.folder, resolved.spelling.map {
            .init(path: path, chidoriPath: folders[resolved.key]?.path, spelling: $0, photos: 0)
        })
    }

    /// How a path begins, up to the volume. `nil` if it isn't on this one.
    func volume(of path: String) -> String? {
        resolve(path).mountPoint.map { position in
            path.unicodeScalars.split(separator: "/").prefix(mountPoints[position].count).map { "/" + String($0) }.joined()
        }
    }

    /// What a text means that LightCraft looks for in the full path of a photo. chidori only looks
    /// below its root folder, because the names of that and of those above it are in every path.
    enum TextMeaning: Equatable {
        /// Both find the same.
        case belowRoot
        /// Everything in this folder of chidori.
        case folder(Int64)
        /// The full path of a folder that chidori doesn't have, or that has a second name.
        case unknownFolder
        /// A folder of which LightCraft knows photos by another mount point too. It wouldn't find those,
        /// and chidori can't tell them apart.
        case severalMountPoints
        /// It begins like the full path of a folder, and could also be the beginning of the name of
        /// another one.
        case noSlashAtTheEnd
        /// It fits in the path of the root folder, or reaches from there into a folder below. Or it is
        /// the path of something outside, which would find nothing in chidori.
        case outsideRoot
    }

    /// Only right after `place(of:)` was asked about every photo of LightCraft.
    ///
    /// - Parameter text: Without spaces around it, and without two slashes in a row.
    func meaning(of text: String) -> TextMeaning {
        let slash = UInt8(ascii: "/")
        // Each name by itself, as in `RelativePath`.
        let key = text.unicodeScalars.split(separator: "/", omittingEmptySubsequences: false)
            .map { CanonicalText.folded(String($0)) }.joined(separator: "/")
        // Without a slash at its end, it would also be the beginning of the name of another folder.
        if key.utf8.last == slash, rootPaths.contains(where: { key.utf8.starts(with: ($0 + "/").utf8) }) {
            let named = resolve(text)
            // LightCraft looks for the text in any case, so it can mean both folders if there are two names.
            guard case .known(let id, _) = named.folder, named.spelling != .sameOfTwo else { return .unknownFolder }
            let isElsewhereToo = places.values.contains { $0.mountPoint != named.mountPoint && isSameOrInside($0.key, named.key) }
            return isElsewhereToo ? .severalMountPoints : .folder(id)
        }
        if rootPaths.contains(where: { key == $0 || key.utf8.starts(with: ($0 + "/").utf8) }) { return .noSlashAtTheEnd }
        let bytes = Array(key.utf8)
        for root in rootPaths.map({ Array($0.utf8) }) {
            // Such as `/volumes/`.
            let start = root.prefix((root.dropFirst().firstIndex(of: slash) ?? root.count - 1) + 1)
            let reachesIntoRoot = bytes.indices.dropFirst().contains { bytes[$0] == slash && root.reversed().starts(with: bytes[..<$0].reversed()) }
            guard !root.contains(bytes), !reachesIntoRoot, !bytes.starts(with: start) else { return .outsideRoot }
        }
        return .belowRoot
    }

    /// The root folder as it is in LightCraft's paths, for each mount point.
    private var rootPaths: [String] { mountPoints.map { ([""] + $0 + [rootKey]).joined(separator: "/") } }

    private func resolve(_ path: String) -> Resolved {
        // Such a path could lead anywhere, so nothing is compared with it.
        guard path.isEmpty || path.utf8.first == UInt8(ascii: "/") else { return Resolved(folder: .unusable, key: path) }
        let components = RelativePath.components(of: path)
        guard !components.contains("."), !components.contains(".."), !path.utf8.contains(0) else { return Resolved(folder: .unusable, key: path) }
        let keys = components.map(CanonicalText.folded)
        guard let mountPoint = mountPoints.firstIndex(where: keys.starts) else {
            return Resolved(folder: .otherVolume, key: "/" + keys.joined(separator: "/"))
        }
        // Without the mount point, because one volume can have had several.
        let key = keys.dropFirst(mountPoints[mountPoint].count).joined(separator: "/")
        func inVolume(_ folder: Folder) -> Resolved { Resolved(folder: folder, key: key, mountPoint: mountPoint) }
        guard isSameOrInside(key, rootKey) else { return inVolume(.outsideRoot) }
        let folder = folders[key]
        let names = components.dropFirst(mountPoints[mountPoint].count)
        let doubtful = namesInUse.filter { isSameOrInside(key, $0.key) }
        // The same name leads this Mac to the same folder, whichever program asks for it.
        let isSame = doubtful.allSatisfy { key, name in
            names.dropFirst(RelativePath.components(of: key).count - 1).first
                .map { $0.unicodeScalars.elementsEqual(name.unicodeScalars) } ?? false
        }
        guard isSame else { return Resolved(folder: .secondSpelling, key: key, mountPoint: mountPoint, spelling: .otherOfTwo) }
        if let folder {
            // Swift's `==` doesn't tell apart how accents are stored. That is of no interest to anybody here,
            // where there is only one name.
            let isSpelledAlike = names.joined(separator: "/") == folder.path
            return Resolved(
                folder: .known(id: folder.id, isComplete: folder.isComplete), key: key, mountPoint: mountPoint,
                spelling: !doubtful.isEmpty ? .sameOfTwo : isSpelledAlike ? nil : .otherCase)
        }
        var above = Substring(key)
        while let slash = above.utf8.lastIndex(of: UInt8(ascii: "/")) {
            above = above[..<slash]
            guard let folder = folders[String(above)] else { continue }
            return inVolume(.unknown(isGone: folder.isComplete && folder.knowsSubfolders))
        }
        return inVolume(.unknown(isGone: false))
    }
}

private func isSameOrInside(_ key: String, _ folder: String) -> Bool {
    key == folder || key.utf8.starts(with: (folder + "/").utf8)
}

/// The seconds since 1970 of a time as LightCraft writes it, as if the camera's clock had shown
/// UTC. chidori has them like that too. `nil` for anything that isn't such a time.
///
/// Also `nil` for one that ends in `Z`: LightCraft has it from a video that only says when it was
/// made in UTC, and chidori has the time that a clock beside the camera showed (`model.rs`).
func secondsOfCapture(_ text: String?) -> Int64? {
    guard text?.utf8.last != UInt8(ascii: "Z"), text?.utf8.last != UInt8(ascii: "z"), let bytes = text.map({ Array($0.utf8.prefix(19)) }), bytes.count == 19 else { return nil }
    func number(_ range: Range<Int>) -> Int? {
        bytes[range].reduce(0 as Int?) { number, byte in
            guard let number, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) else { return nil }
            return number * 10 + Int(byte - UInt8(ascii: "0"))
        }
    }
    guard bytes[4] == UInt8(ascii: "-"), bytes[7] == UInt8(ascii: "-"), bytes[13] == UInt8(ascii: ":"), bytes[16] == UInt8(ascii: ":"),
          bytes[10] == UInt8(ascii: "T") || bytes[10] == UInt8(ascii: " "),
          let year = number(0..<4), let month = number(5..<7), let day = number(8..<10),
          let hour = number(11..<13), let minute = number(14..<16), let second = number(17..<19),
          (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60, second < 61 else { return nil }
    return secondsSince1970(year: year, month: month, day: day) + Int64((hour * 60 + minute) * 60 + second)
}

/// The start of a day in the year 1 or later.
func secondsSince1970(year: Int, month: Int, day: Int) -> Int64 {
    // Days in the calendar that starts in March, so that a leap day is the last of its year. No
    // `Calendar`, because this runs for millions of photos.
    let marchYear = month > 2 ? year : year - 1
    let yearDay = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
    let days = marchYear * 365 + marchYear / 4 - marchYear / 100 + marchYear / 400 + yearDay - 719_468
    return Int64(days) * 86_400
}

/// A capture time of chidori as LightCraft writes it, the opposite of `secondsOfCapture`.
func captureText(_ milliseconds: Int64) -> String {
    let seconds = KnownFile.second(of: milliseconds), rest = milliseconds - seconds * 1_000
    let day = (Double(seconds) / 86_400).rounded(.down), time = Int(seconds - Int64(day) * 86_400)
    // As in `secondsSince1970`: years that begin in March, in groups of 400 with the same number of days.
    let days = Int(day) + 719_468, era = (days >= 0 ? days : days - 146_096) / 146_097, dayOfEra = days - era * 146_097
    let yearOfEra = (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
    let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100), march = (5 * dayOfYear + 2) / 153
    let month = march < 10 ? march + 3 : march - 9
    func digits(_ number: Int, _ count: Int = 2) -> String {
        let text = String(number)
        return String(repeating: "0", count: max(0, count - text.utf8.count)) + text
    }
    let date = "\(digits(yearOfEra + era * 400 + (month < 3 ? 1 : 0), 4))-\(digits(month))-\(digits(dayOfYear - (153 * march + 2) / 5 + 1))"
    return date + "T\(digits(time / 3_600)):\(digits(time / 60 % 60)):\(digits(time % 60))" + (rest == 0 ? "" : ".\(digits(Int(rest), 3))")
}
