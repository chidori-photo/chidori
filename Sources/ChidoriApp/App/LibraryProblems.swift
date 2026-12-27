import ChidoriDomain
import ChidoriServices

/// What is wrong with the library as a whole. Nobody counts it yet.
struct LibraryProblems {
    init(coverage: IndexCoverage?, backups: String?) {}

    var count: Int { 0 }
    var badge: String? { nil }
    var backups: String? { nil }
    var summary: String? { nil }
}

extension AppModel {
    func libraryProblems(in snapshot: LibrarySnapshot?) -> LibraryProblems {
        LibraryProblems(coverage: snapshot?.coverage, backups: nil)
    }
}
