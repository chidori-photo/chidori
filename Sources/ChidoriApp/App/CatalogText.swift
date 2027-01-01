/// What messages about a change to the catalog that failed have in common. `AppModel.whyNotChanged(_:)`
/// chooses one.
enum CatalogText {
    static let macFull =
        "There isn't enough space on this Mac to save the change. Free some space, then try again."
    static let damaged = "The catalog is damaged."
    static let tryAgain = "Try again."
}
