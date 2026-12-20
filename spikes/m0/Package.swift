// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "M0Spikes",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "M0Spikes", targets: ["M0Spikes"]),
        .executable(name: "GRDBSpike", targets: ["GRDBSpike"]),
        .executable(name: "ThumbnailSpike", targets: ["ThumbnailSpike"]),
        .executable(name: "GridSpike", targets: ["GridSpike"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.12.1"),
    ],
    targets: [
        .target(name: "M0Bench"),
        .executableTarget(name: "M0Spikes", dependencies: ["M0Bench"]),
        .executableTarget(
            name: "GRDBSpike",
            dependencies: [
                "M0Bench",
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
        .executableTarget(name: "ThumbnailSpike", dependencies: ["M0Bench"]),
        .executableTarget(name: "GridSpike", dependencies: ["M0Bench"]),
        .testTarget(name: "M0BenchTests", dependencies: ["M0Bench"]),
    ],
    swiftLanguageModes: [.v6]
)
