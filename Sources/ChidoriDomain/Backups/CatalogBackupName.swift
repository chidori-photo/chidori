import Foundation

/// The file name of one catalog backup, such as
/// `chidori-20270105T190000Z-catalog-v1-1234-annotations.sqlite`.
///
/// It holds when the copy was made, in UTC, the catalog number, and how much the user has added to
/// it, as one number. The time comes first, so sorting by name sorts by time.
///
/// chidori only ever removes files whose names this type recognizes, so it is
/// strict: a name counts only if chidori would write exactly the same one.
public struct CatalogBackupName: Hashable, Sendable {
    /// Whole seconds, because the name holds no more than that.
    public let time: Date
    public let catalogNumber: Int
    /// How many labels, ratings, keywords, smart collections and the like it has. Nil for backups
    /// from before the names said it. In the first names with a number, that counts only labels,
    /// ratings and keywords, so it is a little lower (decision 0014).
    public let annotationCount: Int?

    private static let format = Date.ISO8601FormatStyle(
        dateSeparator: .omitted, timeSeparator: .omitted, timeZone: .gmt
    )
    private static let prefix = "chidori-"
    private static let middle = "-catalog-v"
    private static let annotationsEnding = "-annotations"
    private static let suffix = ".sqlite"
    private static let unfinishedSuffix = ".unfinished"

    public init(time: Date, catalogNumber: Int, annotationCount: Int? = nil) {
        self.time = Date(timeIntervalSince1970: time.timeIntervalSince1970.rounded(.down))
        self.catalogNumber = catalogNumber
        self.annotationCount = annotationCount
    }

    /// The name for a new backup. Two backups in the same second would share a
    /// name, so the second one takes the next free second.
    public init(time: Date, catalogNumber: Int, annotationCount: Int? = nil, notUsedIn existing: [CatalogBackupName]) {
        let used = Set(existing.map(\.time))
        var name = CatalogBackupName(time: time, catalogNumber: catalogNumber, annotationCount: annotationCount)
        while used.contains(name.time) {
            name = CatalogBackupName(
                time: name.time + 1, catalogNumber: catalogNumber, annotationCount: annotationCount)
        }
        self = name
    }

    /// Returns nil unless `fileName` is the name of a complete backup.
    public init?(fileName: String) {
        guard fileName.hasPrefix(Self.prefix), fileName.hasSuffix(Self.suffix) else {
            return nil
        }
        let parts = fileName.dropFirst(Self.prefix.count).dropLast(Self.suffix.count)
            .components(separatedBy: Self.middle)
        guard parts.count == 2, let time = try? Self.format.parse(parts[0]) else {
            return nil
        }
        if parts[1].hasSuffix(Self.annotationsEnding) {
            let numbers = parts[1].dropLast(Self.annotationsEnding.count).split(separator: "-", maxSplits: 1)
            guard numbers.count == 2, let number = Int(numbers[0]), let count = Int(numbers[1]), count >= 0 else {
                return nil
            }
            self.init(time: time, catalogNumber: number, annotationCount: count)
        } else {
            guard let number = Int(parts[1]) else {
                return nil
            }
            self.init(time: time, catalogNumber: number)
        }
        // Rules out other spellings of the same values, such as "v01". Compares
        // bytes, because `==` on strings ignores some differences.
        guard self.fileName.utf8.elementsEqual(fileName.utf8) else {
            return nil
        }
    }

    public var fileName: String {
        Self.prefix + time.formatted(Self.format) + Self.middle + "\(catalogNumber)"
            + (annotationCount.map { "-\($0)" + Self.annotationsEnding } ?? "") + Self.suffix
    }

    /// The name of a copy that hasn't fully arrived yet. Each attempt has an
    /// `id` of its own, so a write that got stuck in an earlier one can never
    /// end up in a newer copy.
    public func unfinishedFileName(id: UUID) -> String {
        "\(fileName).\(id.uuidString)\(Self.unfinishedSuffix)"
    }

    /// Whether chidori gave this name to a copy that hadn't fully arrived.
    public static func isUnfinished(fileName: String) -> Bool {
        // Counted from the end: ".unfinished", a UUID of 36 characters and a dot.
        let ending = 1 + 36 + unfinishedSuffix.count
        guard fileName.hasSuffix(unfinishedSuffix), fileName.count > ending,
              let name = CatalogBackupName(fileName: String(fileName.dropLast(ending))),
              let id = UUID(uuidString: String(fileName.dropLast(unfinishedSuffix.count).suffix(36))) else {
            return false
        }
        return name.unfinishedFileName(id: id).utf8.elementsEqual(fileName.utf8)
    }

    /// The backups to remove now that `new` is complete. Of each day only the newest one counts, so
    /// that several on one day don't push out those of earlier days. Those of the five newest days
    /// are left, and besides them:
    ///
    /// - All others from the day of `new`. A mistake that changes many photos soon leads to another
    ///   backup, and the ones from before it would otherwise go with that.
    /// - The one with the most labels, ratings, keywords and smart collections; the newest of
    ///   them if several have as many. Otherwise the backups of a catalog that lost some would push
    ///   out the last good one. While the catalog grows, that is `new` itself.
    /// - The newest from before the names said how many there are. Nobody knows what is in it,
    ///   so only the user can decide that it is no longer needed.
    ///
    /// `new` always stays. A backup that claims to be from later than `new` was
    /// made before the Mac's clock was set back. How old it really is can't be
    /// known, so those go first. Otherwise they would count as the newest until
    /// the clock catches up, and push out every backup made since.
    ///
    /// - Parameter calendar: The user's, which knows when a day begins for him. A day in UTC, as in
    ///   the names, can begin in his evening. The last backup of that evening would then count as
    ///   an earlier one of the next day, and go.
    public static func outdated(
        among existing: [CatalogBackupName],
        after new: CatalogBackupName,
        in calendar: Calendar,
        keepingDays count: Int = 5
    ) -> [CatalogBackupName] {
        let byTime = existing.filter { $0 != new }.sorted { $0.time > $1.time }
        let newestFirst = [new] + byTime.filter { $0.time <= new.time } + byTime.filter { $0.time > new.time }
        let most = newestFirst.compactMap(\.annotationCount).max()
        let fullest = newestFirst.first { $0.annotationCount != nil && $0.annotationCount == most }
        // By time alone, so that it stays the same one whatever happens to the clock.
        let uncounted = byTime.first { $0.annotationCount == nil }
        var days: Set<Date> = []
        let newestOfEachDay = newestFirst.filter { days.insert(calendar.startOfDay(for: $0.time)).inserted }
        let ofTheSameDay = byTime.filter {
            $0.time <= new.time && calendar.isDate($0.time, inSameDayAs: new.time)
        }
        let kept = newestOfEachDay.prefix(count) + ofTheSameDay + [fullest, uncounted].compactMap(\.self)
        return newestFirst.filter { !kept.contains($0) }
    }
}
