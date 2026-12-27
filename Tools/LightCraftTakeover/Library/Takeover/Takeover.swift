import Foundation

/// Nothing is taken over yet.
struct NotBuilt: Error {}

/// The one-time takeover of keywords, labels and rejected photos from LightCraft (#470).
///
/// It only writes to its own folder: into a copy of the catalog, which nobody uses until the
/// maintainer has read the report and wants it. So a trial and the real run are the same.
public struct Takeover {
    public enum Step: Equatable, Sendable {
        case readingLibrary, copyingCatalog, matching, writing, finishing
    }

    /// The names in a run's folder.
    public enum File {
        /// The catalog as it was.
        public static let before = "before.sqlite"
        /// The same with everything that was taken over.
        public static let after = "after.sqlite"
        public static let photos = "photos.sqlite"
        public static let reportData = "report.json"
        public static let reportText = "report.txt"
        /// What was decided. It goes beside the runs when `after` is put in place, and away again when
        /// the catalog from before comes back. The next run checks that the two belong together.
        public static let taken = "taken.sqlite"
        /// LightCraft's files, as they were read.
        public static let library = "library"
    }

    public let library: URL
    public let catalog: URL
    /// For all runs. It needs to be on the same disk as the library, which is cloned into it.
    public let folder: URL
    /// Where the Mac shows the volume of chidori's root folder, such as `/Volumes/photos`. More
    /// than one if LightCraft knows it by several names.
    public let mountPoints: [String]
    /// Whether photos that aren't at their path anymore get what they had, too.
    public let includesMoved: Bool

    public init(library: URL, catalog: URL, folder: URL, mountPoints: [String], includesMoved: Bool = false) {
        self.library = library
        self.catalog = catalog
        self.folder = folder
        self.mountPoints = mountPoints
        self.includesMoved = includesMoved
    }

    /// Returns the folder of the run and its report, or throws and leaves nothing.
    ///
    /// - Parameters:
    ///   - openPrograms: The names of chidori and LightCraft if they are running.
    ///   - progress: Called at the start of each step, and after each batch that was written. The run
    ///     ends if it throws.
    public func run(
        openPrograms: () -> [String], progress: (Step) throws -> Void = { _ in }
    ) throws -> (folder: URL, report: TakeoverReport) {
        throw NotBuilt()
    }
}

public func copyCatalog(_ catalog: URL, to copy: URL) throws { throw NotBuilt() }

func copyCatalog(_ catalog: URL, to copy: URL, pagesPerStep: CInt, afterStep: @escaping () throws -> Void) throws { throw NotBuilt() }

func secondsOfCapture(_ text: String?) -> Int64? { nil }
