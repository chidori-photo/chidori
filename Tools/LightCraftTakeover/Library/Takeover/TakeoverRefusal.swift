import ChidoriDomain

/// Why nothing was taken over. The run's folder is gone then, and neither the library nor the
/// catalog was changed.
public enum TakeoverRefusal: Error, Equatable, Sendable {
    /// chidori or LightCraft is running.
    case programsOpen([String])
    /// Some program has the catalog open, whatever its name.
    case catalogOpen
    /// There is no file, or no catalog of chidori in it.
    case notACatalog
    /// The catalog's number isn't the one of this program. It never upgrades a catalog.
    case otherCatalogNumber(Int, expected: Int)
    case catalogDamaged
    /// The two files that SQLite has next to the catalog aren't there, so it can't be opened without
    /// writing. chidori makes them when it is started.
    case catalogWithoutLogs
    /// chidori has no root folder yet.
    case noRootFolder
    /// The mount point isn't a full path.
    case invalidMountPoint(String)
    /// Another run uses the folder.
    case anotherRun
    /// The folder for the runs is in the folder of the catalog. That one is moved aside when a run is put
    /// in place, and the runs would go along.
    case runsBesideTheCatalog
    /// The file with the keywords to leave out has lines that aren't a keyword of the library.
    case unknownKeywordsToLeaveOut([String])
    /// chidori can't have these names as they are.
    case keywordNames([KeywordProblem])
    /// The catalog comes from a run, but that run's `taken.sqlite` isn't in the folder.
    case takenIsMissing
    /// The catalog doesn't come from the run whose `taken.sqlite` is in the folder. One of them was
    /// put in place or set back without the other.
    case notTheCatalogOfTheLastRun
    /// `place` or `back` was interrupted for this run. Until the same command was started once more, the
    /// catalog and `taken.sqlite` can be of two runs.
    case interruptedMove(String, run: String)
}

/// A keyword that can't have the same name in chidori. The maintainer renames it in LightCraft, or
/// leaves it out.
public struct KeywordProblem: Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        case refused(KeywordTextError)
        /// chidori would store this name instead, without what can't be seen or with other bytes
        /// for the same accents.
        case changed(to: String)
        /// To chidori, this one has the same name, in the same place.
        case sameAs([String])
    }

    public let path: [String]
    public let reason: Reason
}
