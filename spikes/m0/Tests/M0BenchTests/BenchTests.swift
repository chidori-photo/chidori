import Testing
// `@testable import` exposes `internal` symbols of the module under test to
// this test target. The module name matches the target name in Package.swift.
@testable import M0Bench

// `@Test` is a Swift Testing macro that registers this function as a test.
// `#expect` records a failure without aborting the test.
@Test func environmentReportsValues() {
    let environment = EnvironmentInfo.current
    #expect(!environment.operatingSystem.isEmpty)
    #expect(!environment.architecture.isEmpty)
    #expect(environment.processorCount > 0)
    #expect(environment.physicalMemoryBytes > 0)
}

@Test func benchReturnsValueAndNonNegativeTiming() {
    // `Bench.measure` is `rethrows`; with a non-throwing closure no `try` is
    // needed. The result is a labelled tuple `(value, timing)`.
    let (value, timing) = Bench.measure("addition") {
        2 + 2
    }
    #expect(value == 4)
    #expect(timing.label == "addition")
    #expect(timing.seconds >= 0)
}
