import Testing
@testable import ChidoriDomain

@Test func labelsAreTheFiveNamedColorsInOrder() {
    #expect(Label.allCases == [.red, .yellow, .green, .blue, .purple])
    #expect(Label.allCases.map(\.rawValue) == ["red", "yellow", "green", "blue", "purple"])
}
