// swift-tools-version: 6.0
// Production package manifest for chidori. The M0 measurement package lives
// separately in spikes/m0 and is never imported by these modules.
import PackageDescription

let package = Package(
    name: "Chidori",
    platforms: [.macOS(.v14)],
    products: [
        // Libraries for the hexagonal modules; the executable is the app target.
        .library(name: "ChidoriDomain", targets: ["ChidoriDomain"]),
        .library(name: "ChidoriServices", targets: ["ChidoriServices"]),
        .library(name: "ChidoriPersistence", targets: ["ChidoriPersistence"]),
        .library(name: "ChidoriFileSystem", targets: ["ChidoriFileSystem"]),
        .library(name: "ChidoriImaging", targets: ["ChidoriImaging"]),
        .executable(name: "Chidori", targets: ["ChidoriApp"]),
        .executable(name: "M2Bench", targets: ["M2Bench"]),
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
        // App target: AppKit/SwiftUI views, composition root and lifecycle.
        .executableTarget(
            name: "ChidoriApp",
            dependencies: [
                "ChidoriDomain",
                "ChidoriServices",
                "ChidoriPersistence",
                "ChidoriFileSystem",
                "ChidoriImaging",
            ]
        ),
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
        .testTarget(name: "ChidoriDomainTests", dependencies: ["ChidoriDomain"]),
        .testTarget(
            name: "ChidoriServicesTests",
            dependencies: ["ChidoriDomain", "ChidoriServices", "ChidoriPersistence"]
        ),
        .testTarget(
            name: "ChidoriPersistenceTests",
            dependencies: [
                "ChidoriDomain",
                "ChidoriServices",
                "ChidoriPersistence",
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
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
            name: "ChidoriAppTests",
            dependencies: ["ChidoriDomain", "ChidoriServices", "ChidoriApp"]
        ),
    ],
    // Swift 6 strict concurrency from the start.
    swiftLanguageModes: [.v6]
)
