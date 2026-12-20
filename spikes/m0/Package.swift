// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "M0Spikes",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "M0Spikes", targets: ["M0Spikes"]),
    ],
    targets: [
        .target(name: "M0Bench"),
        .executableTarget(name: "M0Spikes", dependencies: ["M0Bench"]),
        .testTarget(name: "M0BenchTests", dependencies: ["M0Bench"]),
    ],
    swiftLanguageModes: [.v6]
)
