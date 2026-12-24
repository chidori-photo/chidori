import ChidoriDomain

/// What the window says about the filter. Not built yet.
enum FilterText {
    static let failed = "failed"
    static let mayLackPhotos = "mayLackPhotos"
    static let nothingFound = "nothingFound"

    static func found(_ count: Int, of total: Int) -> String { "" }
    static func keyword(_ id: Int64, in keywords: KeywordTree?) -> String { "" }
    static func summary(_ filter: MediaFilter, in keywords: KeywordTree?) -> String { "" }
}
