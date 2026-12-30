// No feature file: this is about how the code is built (docs/decisions/0028-state-in-small-parts.md).
// just quick always runs this file.
import Testing
@testable import ChidoriApp

@MainActor
struct AppModelSizeTests {
    /// The stored values that `AppModel` has today. Never raise this number, only lower it.
    private static let limit = 213

    /// `Mirror` lists what an object stores while the program runs, whatever file or macro it comes
    /// from. Computed values aren't in it.
    @Test func theAppModelStoresNoMoreValuesThanToday() {
        let model = AppModel(openEnvironment: { throw CancellationError() })
        let count = Mirror(reflecting: model).children.count
        #expect(count <= Self.limit, """
            AppModel must not get more stored values. Give the new state a small type of its own in the \
            folder of its feature, or put it into a part that is there already: \
            docs/decisions/0028-state-in-small-parts.md
            """)
        #expect(count >= Self.limit, "AppModel got smaller, so set `limit` to \(count). It only goes down.")
    }
}
