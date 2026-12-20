// swift-tools-version: 6.0
// SwiftPM reads this file as the package manifest. Each `target` is a
// compilation unit; `products` make some of them runnable or importable.
import PackageDescription

let package = Package(
    name: "M0Spikes",
    // Minimum Apple platforms this package builds for. Foundation/AppKit
    // APIs used here are available on macOS 14 and later.
    platforms: [.macOS(.v14)],
    products: [
        // Executable targets are exposed as `swift run ... <name>` products.
        .executable(name: "M0Spikes", targets: ["M0Spikes"]),
        .executable(name: "GRDBSpike", targets: ["GRDBSpike"]),
        .executable(name: "ThumbnailSpike", targets: ["ThumbnailSpike"]),
        .executable(name: "GridSpike", targets: ["GridSpike"]),
    ],
    dependencies: [
        // GRDB wraps SQLite for the catalog spike. `from:` means "this
        // version or newer within the same major version". The exact
        // resolved version is pinned in Package.resolved.
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.12.1"),
    ],
    targets: [
        // A plain library target: testable shared helpers, not an executable.
        .target(name: "M0Bench"),
        // Executable targets; `dependencies` lists modules they may import.
        .executableTarget(name: "M0Spikes", dependencies: ["M0Bench"]),
        .executableTarget(
            name: "GRDBSpike",
            dependencies: [
                "M0Bench",
                // Import the GRDB product from the external package above.
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
        .executableTarget(name: "ThumbnailSpike", dependencies: ["M0Bench"]),
        .executableTarget(name: "GridSpike", dependencies: ["M0Bench"]),
        // Tests are discovered by `swift test` and may use `@testable import`.
        .testTarget(name: "M0BenchTests", dependencies: ["M0Bench"]),
    ],
    // Compile every target in Swift 6 language mode: data races across
    // concurrency domains are compile-time errors, not runtime surprises.
    swiftLanguageModes: [.v6]
)
