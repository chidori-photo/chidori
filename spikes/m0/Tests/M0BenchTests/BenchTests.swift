import Testing
@testable import M0Bench

@Test func environmentReportsValues() {
    let environment = EnvironmentInfo.current
    #expect(!environment.operatingSystem.isEmpty)
    #expect(!environment.architecture.isEmpty)
    #expect(environment.processorCount > 0)
    #expect(environment.physicalMemoryBytes > 0)
}

@Test func benchReturnsValueAndNonNegativeTiming() {
    let (value, timing) = Bench.measure("addition") {
        2 + 2
    }
    #expect(value == 4)
    #expect(timing.label == "addition")
    #expect(timing.seconds >= 0)
}
