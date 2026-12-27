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
        /// stored. Nobody knows which of the two each program has read.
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
    }

    private struct KnownFolder {
        let id: Int64
        let isComplete: Bool
        let knowsSubfolders: Bool
    }

    private let mountPoints: [[String]]
    private let rootKey: String
    private let folders: [String: KnownFolder]
    private let secondSpellings: [String]
    /// Every folder that is `secondSpelling`.
    let doubtfulFolderIDs: [Int64]
    /// Millions of photos are in some ten thousand folders.
    private var places: [String: (folder: Folder, key: String)] = [:]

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
        let secondSpellings = folders.filter { $0.otherName != nil }.map(\.path.canonicalKey)
        self.secondSpellings = secondSpellings
        doubtfulFolderIDs = secondSpellings.isEmpty ? [] : folders
            .filter { folder in secondSpellings.contains { isSameOrInside(folder.path.canonicalKey, $0) } }.map(\.id)
        self.folders = Dictionary(uniqueKeysWithValues: folders.map { folder in
            // A missing folder has nothing anymore, which is just as sure.
            let isComplete = folder.isMissing || folder.indexState == .indexed && folder.failure == nil
            return (folder.path.canonicalKey, KnownFolder(
                id: folder.id, isComplete: isComplete, knowsSubfolders: folder.isMissing || folder.subfoldersKnown))
        })
    }

    /// `nil` if the path has no name that a file could have.
    mutating func place(of path: String) -> Place? {
        // A slash is always a byte of its own in UTF-8. As a `Character`, it could be hidden by an
        // accent after it.
        guard let slash = path.utf8.lastIndex(of: UInt8(ascii: "/")),
              let name = try? RelativePath(String(path[path.utf8.index(after: slash)...])) else { return nil }
        let folderPath = String(path[..<slash])
        let folder: (folder: Folder, key: String)
        if let known = places[folderPath] {
            folder = known
        } else {
            folder = resolve(folderPath)
            places[folderPath] = folder
        }
        return Place(folder: folder.folder, folderKey: folder.key, name: name.canonicalKey)
    }

    private func resolve(_ path: String) -> (Folder, String) {
        // Such a path could lead anywhere, so nothing is compared with it.
        guard path.isEmpty || path.utf8.first == UInt8(ascii: "/") else { return (.unusable, path) }
        let components = RelativePath.components(of: path)
        guard !components.contains("."), !components.contains(".."), !path.utf8.contains(0) else { return (.unusable, path) }
        let keys = components.map(CanonicalText.folded)
        guard let mountPoint = mountPoints.first(where: keys.starts) else {
            return (.otherVolume, "/" + keys.joined(separator: "/"))
        }
        // Without the mount point, because one volume can have had several.
        let key = keys.dropFirst(mountPoint.count).joined(separator: "/")
        guard isSameOrInside(key, rootKey) else { return (.outsideRoot, key) }
        guard !secondSpellings.contains(where: { isSameOrInside(key, $0) }) else { return (.secondSpelling, key) }
        if let folder = folders[key] { return (.known(id: folder.id, isComplete: folder.isComplete), key) }
        var above = Substring(key)
        while let slash = above.utf8.lastIndex(of: UInt8(ascii: "/")) {
            above = above[..<slash]
            guard let folder = folders[String(above)] else { continue }
            return (.unknown(isGone: folder.isComplete && folder.knowsSubfolders), key)
        }
        return (.unknown(isGone: false), key)
    }
}

private func isSameOrInside(_ key: String, _ folder: String) -> Bool {
    key == folder || key.utf8.starts(with: (folder + "/").utf8)
}

/// The seconds since 1970 of a time as LightCraft writes it, as if the camera's clock had shown
/// UTC. chidori has them like that too. `nil` for anything that isn't such a time.
func secondsOfCapture(_ text: String?) -> Int64? {
    guard let bytes = text.map({ Array($0.utf8.prefix(19)) }), bytes.count == 19 else { return nil }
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
    // Days in the calendar that starts in March, so that a leap day is the last of its year. No
    // `Calendar`, because this runs for millions of photos.
    let marchYear = month > 2 ? year : year - 1
    let yearDay = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
    let days = marchYear * 365 + marchYear / 4 - marchYear / 100 + marchYear / 400 + yearDay - 719_468
    return Int64(((days * 24 + hour) * 60 + minute) * 60 + second)
}

/// A capture time of chidori as LightCraft writes it, the opposite of `secondsOfCapture`. Not yet.
func captureText(_ milliseconds: Int64) -> String { "" }
