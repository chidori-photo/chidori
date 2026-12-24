import ChidoriDomain
import ChidoriServices

/// Filtering the open folder. Not built yet: nothing here does anything.
extension AppModel {
    var showsFilterRow: Bool { false }
    var isLookingForPhotos: Bool { false }
    var filterMayLackPhotos: Bool { false }

    func toggleFilterBar() {}
    func setFilter(_ filter: MediaFilter) {}
    func clearFilter() {}
    func toggleFilterLabel(_ label: Label?) {}
    func tryFilterAgain() {}
    func filterAgain() {}
    func filterAfterChange() async {}
    func loadFilterKeywords() async {}
}
