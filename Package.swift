// swift-tools-version: 6.2
// Package manifest for chidori.
import PackageDescription

let package = Package(
    name: "Chidori",
    platforms: [.macOS(.v26)],
    products: [
        // Libraries for the hexagonal modules and the app UI; Chidori is a thin executable.
        .library(name: "ChidoriDomain", targets: ["ChidoriDomain"]),
        .library(name: "ChidoriServices", targets: ["ChidoriServices"]),
        .library(name: "ChidoriPersistence", targets: ["ChidoriPersistence"]),
        .library(name: "ChidoriFileSystem", targets: ["ChidoriFileSystem"]),
        .library(name: "ChidoriImaging", targets: ["ChidoriImaging"]),
        // The app's views, model and previews are a library target so Xcode
        // previews run in a supported host; the executable only owns @main.
        .library(name: "ChidoriApp", targets: ["ChidoriApp"]),
        .executable(name: "Chidori", targets: ["Chidori"]),
        .executable(name: "CatalogNumber", targets: ["CatalogNumber"]),
        .executable(name: "M2Bench", targets: ["M2Bench"]),
        .executable(name: "IndexReadBench", targets: ["IndexReadBench"]),
        .executable(name: "ShuffleBench", targets: ["ShuffleBench"]),
        .executable(name: "ProgressBench", targets: ["ProgressBench"]),
        .executable(name: "LoadedItemsBench", targets: ["LoadedItemsBench"]),
        .executable(name: "ShuffleSessionBench", targets: ["ShuffleSessionBench"]),
        .executable(name: "OriginalReads", targets: ["OriginalReads"]),
        .executable(name: "LargePhotoBench", targets: ["LargePhotoBench"]),
        .executable(name: "WaitingThumbnailsBench", targets: ["WaitingThumbnailsBench"]),
        .executable(name: "KeywordBench", targets: ["KeywordBench"]),
        .executable(name: "SmartCollectionBench", targets: ["SmartCollectionBench"]),
        .executable(name: "MoveMatchingBench", targets: ["MoveMatchingBench"]),
        .executable(name: "ReadLightCraft", targets: ["ReadLightCraft"]),
        .executable(name: "TakeOverFromLightCraft", targets: ["TakeOverFromLightCraft"]),
        .executable(name: "CleanNamesInCatalog", targets: ["CleanNamesInCatalog"]),
    ],
    dependencies: [
        // SQLite catalog wrapper; approved for the M1 schema and catalog store.
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.12.1"),
    ],
    targets: [
        // Pure rules and value types: no I/O, SQL, async, clock or randomness.
        .target(name: "ChidoriDomain"),
        // Use cases, actors and the port protocols they call.
        .target(name: "ChidoriServices", dependencies: ["ChidoriDomain"]),
        // Adapters depend on the core ports and domain types, never on each other.
        .target(
            name: "ChidoriPersistence",
            dependencies: [
                "ChidoriDomain",
                "ChidoriServices",
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
        .target(name: "ChidoriFileSystem", dependencies: ["ChidoriDomain", "ChidoriServices"]),
        .target(name: "ChidoriImaging", dependencies: ["ChidoriDomain", "ChidoriServices"]),
        // App library: AppKit/SwiftUI views, composition root and preview
        // fixtures. Keeping these in a library target lets Xcode previews run
        // without executable debug-dylib build settings.
        .target(
            name: "ChidoriApp",
            dependencies: [
                "ChidoriDomain",
                "ChidoriServices",
                "ChidoriPersistence",
                "ChidoriFileSystem",
                "ChidoriImaging",
            ]
        ),
        // Thin executable entry point that owns only the SwiftUI App scene.
        .executableTarget(
            name: "Chidori",
            dependencies: ["ChidoriApp"],
            path: "Sources/Chidori"
        ),
        // Prints the catalog number for `just release`, without starting the app.
        .executableTarget(name: "CatalogNumber", dependencies: ["ChidoriPersistence"]),
        // Standalone M2 thumbnail pipeline benchmark; not imported by production modules.
        .executableTarget(
            name: "M2Bench",
            dependencies: [
                "ChidoriDomain",
                "ChidoriServices",
                "ChidoriPersistence",
                "ChidoriFileSystem",
                "ChidoriImaging",
            ],
            path: "Benchmarks/M2Bench"
        ),
        // Standalone benchmark of indexing's NAS reads (#130); not imported by production modules.
        .executableTarget(
            name: "IndexReadBench",
            dependencies: [
                "ChidoriDomain",
                "ChidoriServices",
                "ChidoriPersistence",
                "ChidoriFileSystem",
                "ChidoriImaging",
            ],
            path: "Benchmarks/IndexReadBench"
        ),
        // Standalone benchmark of the shuffle strategies; not imported by production modules.
        .executableTarget(
            name: "ShuffleBench",
            dependencies: ["ChidoriDomain"],
            path: "Benchmarks/ShuffleBench"
        ),
        // Standalone benchmark of progress updates (#107, #123); not imported by production modules.
        .executableTarget(
            name: "ProgressBench",
            dependencies: [
                "ChidoriDomain",
                "ChidoriServices",
                "ChidoriPersistence",
                "ChidoriApp",
            ],
            path: "Benchmarks/ProgressBench"
        ),
        // Standalone benchmark of scrolling and refreshing a huge folder (#137);
        // not imported by production modules.
        .executableTarget(
            name: "LoadedItemsBench",
            dependencies: ["ChidoriDomain", "ChidoriServices", "ChidoriApp", "CatalogDefaults"],
            path: "Benchmarks/LoadedItemsBench"
        ),
        // Standalone benchmark of ordering sessions on a synthetic catalog, which it
        // fills with GRDB; not imported by production modules.
        .executableTarget(
            name: "ShuffleSessionBench",
            dependencies: [
                "ChidoriDomain",
                "ChidoriServices",
                "ChidoriPersistence",
                .product(name: "GRDB", package: "GRDB.swift"),
            ],
            path: "Benchmarks/ShuffleSessionBench"
        ),
        // Standalone benchmark of keywords in a large catalog (#248); not imported
        // by production modules.
        .executableTarget(
            name: "KeywordBench",
            dependencies: [
                "ChidoriDomain",
                "ChidoriServices",
                "ChidoriPersistence",
                .product(name: "GRDB", package: "GRDB.swift"),
            ],
            path: "Benchmarks/KeywordBench"
        ),
        // Standalone benchmark of finding the photos of smart collections (#300); not
        // imported by production modules.
        .executableTarget(
            name: "SmartCollectionBench",
            dependencies: [
                "ChidoriDomain",
                "ChidoriServices",
                "ChidoriPersistence",
                .product(name: "GRDB", package: "GRDB.swift"),
            ],
            path: "Benchmarks/SmartCollectionBench"
        ),
        // Standalone benchmark of matching moved files after a first index (#455); not
        // imported by production modules.
        .executableTarget(
            name: "MoveMatchingBench",
            dependencies: [
                "ChidoriDomain",
                "ChidoriServices",
                "ChidoriPersistence",
                .product(name: "GRDB", package: "GRDB.swift"),
            ],
            path: "Benchmarks/MoveMatchingBench"
        ),
        // Standalone benchmark of reading and decoding large photos (#207); not
        // imported by production modules.
        .executableTarget(
            name: "LargePhotoBench",
            dependencies: ["ChidoriServices", "ChidoriImaging"],
            path: "Benchmarks/LargePhotoBench"
        ),
        // Shows which ways of reading change a file's status time, and measures them (#1004); not
        // imported by production modules.
        .executableTarget(
            name: "OriginalReads",
            dependencies: ["ChidoriDomain", "ChidoriServices", "ChidoriFileSystem", "ChidoriImaging"],
            path: "Benchmarks/OriginalReads"
        ),
        // Standalone benchmark of thumbnails in view beside indexing (#901), and of reading
        // fingerprints (#147); not imported by production modules.
        .executableTarget(
            name: "WaitingThumbnailsBench",
            dependencies: ["ChidoriDomain", "ChidoriServices", "ChidoriPersistence", "ChidoriImaging"],
            path: "Benchmarks/WaitingThumbnailsBench"
        ),
        // Takes over keywords, labels and collections from LightCraft once (#470). Not part of
        // the app or a release; both are deleted afterwards.
        .target(
            name: "LightCraftTakeover",
            dependencies: [
                "ChidoriDomain",
                "ChidoriPersistence",
                .product(name: "GRDB", package: "GRDB.swift"),
            ],
            path: "Tools/LightCraftTakeover/Library"
        ),
        .executableTarget(
            name: "TakeOverFromLightCraft",
            dependencies: ["LightCraftTakeover"],
            path: "Tools/LightCraftTakeover/TakeOver"
        ),
        .executableTarget(
            name: "ReadLightCraft",
            dependencies: ["LightCraftTakeover"],
            path: "Tools/LightCraftTakeover/Program"
        ),
        // Gives the files on the NAS that have clean names now the same names in the catalog, once
        // (#970). Not part of the app or a release; it is deleted afterwards.
        .target(
            name: "CleanNames",
            dependencies: [
                "ChidoriDomain", "ChidoriPersistence", "LightCraftTakeover",
                .product(name: "GRDB", package: "GRDB.swift"),
            ],
            path: "Tools/CleanNames/Library"
        ),
        .executableTarget(
            name: "CleanNamesInCatalog", dependencies: ["CleanNames", "LightCraftTakeover"], path: "Tools/CleanNames/Program"),
        // Keeps the tests away from the real home folder (docs/CI.md).
        .target(name: "TestHome", path: "Tests/TestHome"),
        // What small catalog stores in tests and benchmarks answer. Never for the app.
        .target(
            name: "CatalogDefaults",
            dependencies: ["ChidoriDomain", "ChidoriServices"],
            path: "Tests/CatalogDefaults"
        ),
        .testTarget(name: "ChidoriDomainTests", dependencies: ["ChidoriDomain"]),
        .testTarget(
            name: "ChidoriServicesTests",
            dependencies: [
                "ChidoriDomain", "ChidoriServices", "ChidoriPersistence", "ChidoriFileSystem",
                "ChidoriImaging", "CatalogDefaults",
            ]
        ),
        .testTarget(
            name: "ChidoriPersistenceTests",
            dependencies: [
                "ChidoriDomain",
                "ChidoriServices",
                "ChidoriPersistence",
                .product(name: "GRDB", package: "GRDB.swift"),
            ],
            resources: [.copy("Catalog/RecordedCatalogs")]
        ),
        .testTarget(
            name: "ChidoriFileSystemTests",
            dependencies: ["ChidoriDomain", "ChidoriServices", "ChidoriFileSystem"]
        ),
        .testTarget(
            name: "ChidoriImagingTests",
            dependencies: ["ChidoriDomain", "ChidoriServices", "ChidoriImaging"]
        ),
        .testTarget(
            name: "LightCraftTakeoverTests",
            // The program too, so that it is built before a test runs it.
            dependencies: [
                "ChidoriDomain", "ChidoriPersistence", "LightCraftTakeover", "ReadLightCraft",
                .product(name: "GRDB", package: "GRDB.swift"),
            ],
            resources: [.copy("Libraries")]
        ),
        .testTarget(
            name: "CleanNamesTests",
            dependencies: [
                "ChidoriDomain", "ChidoriPersistence", "CleanNames", "LightCraftTakeover",
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
        .testTarget(
            name: "ChidoriAppTests",
            dependencies: [
                "ChidoriDomain", "ChidoriServices", "ChidoriFileSystem", "ChidoriApp", "CatalogDefaults",
            ]
        ),
    ],
    // Swift 6 strict concurrency from the start.
    swiftLanguageModes: [.v6]
)

// Here, so that no test target can forget it. Each one runs in a process of its own.
for target in package.targets where target.type == .test {
    target.dependencies.append("TestHome")
}
