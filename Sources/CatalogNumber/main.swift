import ChidoriPersistence

// Prints the catalog number of this build, such as 8. `just release` writes it
// into the app's Info.plist and the GitHub release.
//
// This is its own small program because the release script must never start the
// app: that could open the real catalog. Code in a file named `main.swift` runs
// directly, without an `@main` type.
print(CatalogDatabase.catalogNumber)
