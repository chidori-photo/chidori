import Foundation

public struct EnvironmentInfo: Sendable, CustomStringConvertible {
    public let operatingSystem: String
    public let architecture: String
    public let processorCount: Int
    public let physicalMemoryBytes: UInt64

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

    public static var current: EnvironmentInfo {
        let info = ProcessInfo.processInfo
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

    public var description: String {
        let gib = Double(physicalMemoryBytes) / 1_073_741_824.0
        return """
        OS: \(operatingSystem)
        Architecture: \(architecture)
        CPUs: \(processorCount)
        Memory: \(String(format: "%.1f", gib)) GiB
        """
    }
}
