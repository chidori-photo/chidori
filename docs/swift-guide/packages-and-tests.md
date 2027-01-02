# Packages and tests

## Swift Package Manager

`Package.swift` is the manifest. Its concepts:

| Manifest term | Meaning |
|---|---|
| `swift-tools-version` | Minimum SwiftPM manifest version |
| `Package(...)` | Package definition |
| `platforms` | Minimum Apple platform versions |
| `products` | Executables/libraries other packages can consume |
| `dependencies` | External packages (GRDB) |
| `targets` | Build units: `.target`, `.executableTarget`, `.testTarget` |
| `swiftLanguageModes` | Swift language version per target (`.v6` here) |
| `Package.resolved` | Pinned dependency versions; commit it |

Commands: `just build`, `just test` and `just run` call `swift build`, `swift test` and `swift run`. Benchmarks add `-c release`; `-c debug` (the default) adds runtime checks and is much slower.

SwiftPM compiles every `.swift` file recursively under `Sources/<Target>` and `Tests/<Target>Tests`, so subfolders organize files without changing targets, imports or `Package.swift`. The production subfolder layout is in [docs/ARCHITECTURE.md](../ARCHITECTURE.md#source-layout).

## Testing with Swift Testing

```swift
import Testing
@testable import M0Bench

@Test func environmentReportsValues() {
    let environment = EnvironmentInfo.current
    #expect(environment.processorCount > 0)
}
```

`@Test` marks a test function; `#expect(...)` records a failure without stopping the test. `throws` on a test allows `try`. Production tests will also use BDD scenarios, contract suites for ports and property tests as described in `AGENTS.md` and `docs/ROADMAP.md`.

## Tests of the app

- **Hold up a thread only with `AppTestGate` or `ReadGate`,** never with a semaphore of your own: [too many blocked threads stop the whole run](../CI.md#few-tests-at-once).
- **Find controls by accessibility role and label,** so a control without text gets a short label. That is what labels are for here.
- **A window that a test puts on the screen is a `PretendWindow`,** which nobody sees: the maintainer works on the same Mac.
