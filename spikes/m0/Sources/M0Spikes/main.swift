import Foundation
import M0Bench

/// `@main` marks this type as the executable's entry point. It is a `struct`
/// only to host `static main()`; no instance is ever created.
@main
struct M0Spikes {
    /// Runs when the executable starts. It is `static` because there is no
    /// instance yet. There is no return value (implicitly `Void`).
    static func main() {
        print("chidori M0 measurement workspace")
        // `print` calls `EnvironmentInfo.description` through the
        // `CustomStringConvertible` conformance.
        print(EnvironmentInfo.current)
        // Trailing-closure syntax: the closure `{}` is the second parameter
        // of `Bench.measure`. The empty closure returns `Void`.
        // `_` discards the closure's value; `timing` is the named second tuple element.
        let (_, timing) = Bench.measure("noop") {}
        // `String(format:)` uses C-style printf formatting for fixed decimals.
        print(String(format: "Clock probe: %.6f ms", timing.milliseconds))
    }
}
