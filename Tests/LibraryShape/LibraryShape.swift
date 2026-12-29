import Foundation
import ChidoriDomain

/// What the made-up libraries of benchmarks and tests look like. The default is the shape of a
/// real library (#1101), in round numbers. This is the only place that decides it: a test or
/// benchmark that needs something else says so where it asks for the shape.
///
/// For benchmarks, `CHIDORI_LIBRARY` changes single parts, separated by spaces:
/// `CHIDORI_LIBRARY="undated=3 levels=5 names=short copies=0 folders=50000"`.
public struct LibraryShape: Equatable, Sendable {
    /// How the folders and photos are called.
    public enum Names: String, Sendable {
        /// Folders such as "Walk through the old town and along the river 12", and a fifth of all
        /// names in Japanese or Chinese. That share is a guess.
        case long
        /// Folders such as "album 12", and all photos named by a camera.
        case short
    }

    /// Of 100 photos, how many have no capture date.
    public var undated = 80
    /// How many levels below the root folder nearly all folders are. A few more are above them,
    /// to hold them.
    public var levels = 6...10
    public var names = Names.long
    /// Of 100 photos, how many are an exact copy of one in another folder. Nobody has counted
    /// that, so it is a guess.
    public var copies = 10
    /// With the root folder.
    public var folderCount = 40_000

    public init() {}

    /// Changes the parts that `text` names. Nil if it has anything else in it, so that no
    /// benchmark measures another shape than somebody asked for.
    public init?(changing text: String) {
        for part in text.split(separator: " ") {
            let sides = part.split(separator: "=", omittingEmptySubsequences: false).map(String.init)
            guard sides.count == 2 else { return nil }
            let numbers = sides[1].split(separator: "-", omittingEmptySubsequences: false).map { Int($0) ?? -1 }
            let isPercent = numbers.count == 1 && (0...100).contains(numbers[0])
            switch sides[0] {
            case "undated" where isPercent: undated = numbers[0]
            case "copies" where isPercent: copies = numbers[0]
            case "folders" where numbers.count == 1: folderCount = numbers[0]
            case "levels" where numbers.count <= 2 && numbers[0] > 0 && numbers[numbers.count - 1] >= numbers[0]:
                levels = numbers[0]...numbers[numbers.count - 1]
            case "names":
                guard let names = Names(rawValue: sides[1]) else { return nil }
                self.names = names
            default: return nil
            }
        }
        // The root folder, and one on each level.
        guard folderCount > levels.upperBound else { return nil }
    }

    /// The shape that a benchmark was started with. Ends the program if nobody can tell what is meant.
    public static let ofThisRun: LibraryShape = {
        let text = ProcessInfo.processInfo.environment["CHIDORI_LIBRARY"] ?? ""
        guard let shape = LibraryShape(changing: text) else {
            FileHandle.standardError.write(Data("CHIDORI_LIBRARY isn't a shape: \(text)\n".utf8))
            exit(2)
        }
        return shape
    }()
}

/// For the first line of a benchmark's results.
extension LibraryShape: CustomStringConvertible {
    public var description: String {
        "\(folderCount) folders, \(levels.lowerBound) to \(levels.upperBound) levels below the root folder, "
            + "\(names.rawValue) names, \(undated)% of the photos without a date, \(copies)% copies"
    }
}

// MARK: - Folders

/// The made-up folders of a library. The same shape always gives the same ones.
public struct LibraryFolders: Sendable {
    public struct Folder: Sendable {
        /// Counted from 1, the root folder. A folder comes after the one it is in.
        public let id: Int64
        public let parentID: Int64?
        public let name: String
        public let path: RelativePath
        /// 0 is the root folder.
        public let level: Int
    }

    public let folders: [Folder]

    public init(_ shape: LibraryShape) throws {
        var random = SplitMix64(seed: 1_101)
        var folders = [Folder(id: 1, parentID: nil, name: "library", path: try RelativePath("library"), level: 0)]
        folders.reserveCapacity(shape.folderCount)
        var above = 0..<1
        for (index, count) in Self.sizes(of: shape).enumerated() {
            for _ in 0..<count {
                let parent = folders[Int(random.next(upperBound: UInt64(above.count))) + above.lowerBound]
                let id = folders.count + 1
                let name = MadeUpNames.folder(id, shape.names, &random)
                folders.append(Folder(
                    id: Int64(id), parentID: parent.id, name: name,
                    path: try RelativePath("\(parent.path.displayPath)/\(name)"), level: index + 1))
            }
            above = above.upperBound..<folders.count
        }
        self.folders = folders
    }

    /// How many folders each level below the root folder has. The levels of the shape share nearly
    /// all of them. Those above grow by the same factor from one to the next.
    private static func sizes(of shape: LibraryShape) -> [Int] {
        var left = shape.folderCount - 1
        let first = shape.levels.lowerBound
        let factor = pow(Double(left) / Double(shape.levels.count), 1 / Double(first))
        var sizes: [Int] = []
        for level in 1..<shape.levels.upperBound {
            let size = level < first
                ? Int(pow(factor, Double(level)).rounded()) : left / (shape.levels.upperBound - level + 1)
            // Leaves at least one for each level below, also in a tiny library.
            sizes.append(max(1, min(size, left - (shape.levels.upperBound - level))))
            left -= sizes[level - 1]
        }
        return sizes + [left]
    }

    /// The folder below the root folder that has, together with everything inside it, about this
    /// share of the photos.
    ///
    /// - Parameter photoCounts: How many photos are directly in each folder, by its ID.
    public func folder(withShare share: Double, of photoCounts: [Int64: Int]) -> Folder {
        var totals = folders.map { photoCounts[$0.id] ?? 0 }
        // Backwards, so that a folder is complete before it is added to the one it is in.
        for folder in folders.reversed() {
            if let parentID = folder.parentID { totals[Int(parentID) - 1] += totals[Int(folder.id) - 1] }
        }
        let wanted = Double(totals[0]) * share
        func distance(_ folder: Folder) -> Double { abs(Double(totals[Int(folder.id) - 1]) - wanted) }
        return folders.dropFirst().min { distance($0) < distance($1) } ?? folders[0]
    }
}

// MARK: - Photos

/// What a made-up photo has because of the library's shape. Its kind, label and so on are up to
/// whoever asks for it.
public struct LibraryPhoto: Sendable {
    /// Also its canonical name, so nobody has to work that out for millions of photos.
    public var name: String
    public let captureDate: Int64?
    public let modifiedAt: Int64
    public let fileSize: Int64
    /// 32 bytes.
    public let contentHash: Data
}

/// Makes the photos of a library one after the other.
public struct LibraryPhotos: Sendable {
    private let shape: LibraryShape
    private var random: SplitMix64
    /// The last photos that aren't copies. A copy is one of them, so it is mostly in another folder.
    private var originals: [LibraryPhoto] = []
    private var oldest = 0
    private static let mostOriginals = 10_000

    public init(_ shape: LibraryShape, seed: UInt64) {
        self.shape = shape
        random = SplitMix64(seed: seed)
    }

    /// - Parameters:
    ///   - number: Goes into the name. No two photos of a folder can have the same.
    ///   - takenAt: In milliseconds. The capture date, if the photo has one, and the time of the
    ///     file. A copy has those of its original.
    public mutating func next(number: Int, takenAt: Int64) -> LibraryPhoto {
        let name = MadeUpNames.photo(number, shape.names, &random)
        let dice = random.next()
        if dice % 100 < UInt64(shape.copies), !originals.isEmpty {
            var copy = originals[Int((dice >> 16) % UInt64(originals.count))]
            copy.name = name
            return copy
        }
        var hash = Data(capacity: 32)
        for _ in 0..<4 { withUnsafeBytes(of: random.next()) { hash.append(contentsOf: $0) } }
        let photo = LibraryPhoto(
            name: name, captureDate: (dice >> 8) % 100 < UInt64(shape.undated) ? nil : takenAt,
            modifiedAt: takenAt, fileSize: Int64(1_000_000 + (dice >> 16) % 9_000_000), contentHash: hash)
        if originals.count < Self.mostOriginals {
            originals.append(photo)
        } else {
            originals[oldest] = photo
            oldest = (oldest + 1) % Self.mostOriginals
        }
        return photo
    }
}

// MARK: - Names

/// All of them are made up.
private enum MadeUpNames {
    private static let english = [
        "Summer holiday at the lake with the whole family", "Walk through the old town and along the river",
        "Birthday party in the garden, sorted and edited", "Scans from the green album, not sorted yet",
        "Long weekend in the mountains, second part", "Flowers and insects behind the house, close up",
        "Concert in the park, from the first row", "Trains, bridges and stations on the way north",
    ]
    private static let japaneseAndChinese = [
        "京都で見た秋の紅葉と古いお寺の写真", "夏祭りと花火大会の思い出をまとめたもの",
        "冬天去北方看雪的旅行照片", "老城区的街道和夜市照片整理",
    ]

    /// Ends with the folder's ID, so that no two folders have the same name.
    static func folder(_ id: Int, _ names: LibraryShape.Names, _ random: inout SplitMix64) -> String {
        guard names == .long else { return "album \(id)" }
        return "\(phrase(from: isFifth(&random) ? japaneseAndChinese : english, &random)) \(id)"
    }

    static func photo(_ number: Int, _ names: LibraryShape.Names, _ random: inout SplitMix64) -> String {
        guard names == .long, isFifth(&random) else { return "img_20190304_\(number).jpg" }
        return "\(phrase(from: japaneseAndChinese, &random))_\(number).jpg"
    }

    private static func isFifth(_ random: inout SplitMix64) -> Bool { random.next().isMultiple(of: 5) }

    private static func phrase(from phrases: [String], _ random: inout SplitMix64) -> String {
        phrases[Int(random.next() % UInt64(phrases.count))]
    }
}
