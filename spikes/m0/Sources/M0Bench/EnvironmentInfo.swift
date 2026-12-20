import Foundation

/// Snapshot of the machine running a benchmark.
///
/// `struct` makes this a value type: each instance is an independent copy.
/// `Sendable` promises that the value can safely cross concurrency domains
/// (for example, be passed to an actor) because all stored properties are
/// immutable `let` values and themselves Sendable.
public struct EnvironmentInfo: Sendable, CustomStringConvertible {
    public let operatingSystem: String
    public let architecture: String
    public let processorCount: Int
    public let physicalMemoryBytes: UInt64

    /// Memberwise initializer; `public` so other modules can build test values.
    public init(
        operatingSystem: String,
        architecture: String,
        processorCount: Int,
        physicalMemoryBytes: UInt64
    ) {
        self.operatingSystem = operatingSystem
        self.architecture = architecture
        self.processorCount = processorCount
        self.physicalMemoryBytes = physicalMemoryBytes
    }

    /// Computed static property: evaluated on each access, like a function.
    /// `ProcessInfo.processInfo` is Foundation's process metadata singleton.
    public static var current: EnvironmentInfo {
        let info = ProcessInfo.processInfo
        // `#if arch(...)` is compile-time conditional compilation. The
        // compiler keeps only the matching branch for the target architecture.
        #if arch(arm64)
        let architecture = "arm64"
        #elseif arch(x86_64)
        let architecture = "x86_64"
        #else
        let architecture = "unknown"
        #endif
        return EnvironmentInfo(
            operatingSystem: info.operatingSystemVersionString,
            architecture: architecture,
            processorCount: info.processorCount,
            physicalMemoryBytes: info.physicalMemory
        )
    }

    /// `CustomStringConvertible` lets `print(environment)` call this property.
    public var description: String {
        // UInt64 to Double is an explicit conversion; Swift never mixes
        // integer and floating-point arithmetic implicitly.
        let gib = Double(physicalMemoryBytes) / 1_073_741_824.0
        return """
        OS: \(operatingSystem)
        Architecture: \(architecture)
        CPUs: \(processorCount)
        Memory: \(String(format: "%.1f", gib)) GiB
        """
    }
}
