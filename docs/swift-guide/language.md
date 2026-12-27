# The Swift language

## How a Swift file reads

A Swift file is compiled as one module. Imports come first (`import Foundation`, `import AppKit`). There is no header file and no `package` or `namespace` keyword: a folder of files in one SwiftPM target shares a namespace.

```swift
import Foundation

struct Counter {          // value type: copied when assigned or passed
    var value: Int = 0    // `var` is mutable; `let` is a constant
    mutating func bump() { value += 1 }
}

let counter = Counter()
var mutableCounter = counter
mutableCounter.bump()     // `counter.value` is still 0 (value semantics)
```

- `let` declares a binding that cannot be reassigned; `var` declares one that can. Prefer `let`.
- `struct` and `enum` are value types (copy on assignment, like Python tuples/records or Rust `Copy` values). `class` is a reference type (shared identity, like Python objects). `actor` is a reference type that serializes access to its mutable state.
- Types are `UpperCamelCase`; methods, properties and variables are `lowerCamelCase`.
- Access control: `private` (file/type scope), `internal` (default, whole module), `public` (outside the module). `private(set)` means "readable anywhere, settable only here."
- Type inference is strong: `let count = 0` is an `Int`; write annotations when the compiler needs help, especially for empty collections or numeric conversions.
- **`didSet` without `oldValue`:** with `oldValue`, Swift keeps a copy of the old value for each change. `AppModel.selection` can have a million IDs, so its `didSet` does without.

### Optionals

Swift has no silent `nil`/`None` propagation. An optional is `T?`:

```swift
var name: String? = nil           // either a String or nil
let length = name?.count ?? 0     // optional chaining + nil-coalescing

if let name {                     // unwraps if non-nil
    print(name)
}
guard let name else { return }    // early exit if nil; `name` is non-optional afterwards
```

- Never force-unwrap (`name!`) unless the value is provably present. In production code, use `guard let`, `if let`, or throw an error.
- `try` marks a call that can throw; `try?` turns a thrown error into `nil`; `try!` crashes on error and is not allowed in production code. `throws` marks a function that may throw; `rethrows` means it only throws if its closure argument throws.

### Closures

Functions are values. A closure is `{ ... }`; when it is the last argument it can be written after the call as a **trailing closure**:

```swift
let (value, timing) = Bench.measure("addition") {
    2 + 2
}
```

- `$0` is shorthand for the first closure argument; `[weak self]` or `[unowned self]` breaks reference cycles when a closure is stored by an object it references.
- `@escaping` means a closure is stored or called after the function returns.
- `@Sendable` means a closure can safely cross concurrency boundaries.

### Enums and pattern matching

```swift
enum MediaKind: String, Sendable {
    case photo, video, unsupported
}

switch kind {
case .photo: print("photo")
case .video: print("video")
case .unsupported: print("unsupported")
}
```

Enums can have associated values (like Rust enums); `switch` must be exhaustive.

### Protocols, extensions and generics

A `protocol` is an interface (like a Python `Protocol`/ABC or Rust trait). `extension` adds methods to an existing type, even one from a framework. Generic functions use angle brackets:

```swift
protocol Clock { var now: Date { get } }
extension Date { var isToday: Bool { Calendar.current.isDateInToday(self) } }
func measure<T>(_ body: () throws -> T) rethrows -> T { try body() }
```

The architecture's *ports* (`FileSystem`, `CatalogStore`, `ImageDecoder`, ...) are protocols; adapters are types that conform to them.

### Attributes and macros

- `@main` marks the program entry point; `static func main()` runs it.
- `@MainActor` marks code that must run on the main thread (UI work). The compiler enforces this under Swift 6 concurrency checking.
- `@objc` exposes a method to Objective-C, which AppKit selectors (like `CADisplayLink` callbacks) need.
- `@testable import` exposes internal symbols to a test target.
- Swift Testing uses macros (`@Test`, `#expect`) that look like syntax but expand to test code.
- `#if arch(arm64)` is compile-time conditional compilation, like `cfg` in Rust.
- `#Preview` registers a SwiftUI preview for Xcode's canvas; it is a declaration macro, not a test (see [SwiftUI previews](previews.md#swiftui-previews)).

### Strings

String interpolation is `\(value)` inside a string literal. `String(format: "%.2f", value)` uses C `printf` formatting via Foundation when fixed decimal places are wanted for benchmark output.

- **Unicode strings:** Swift `String ==` compares Unicode canonically, so NFC `Café` and NFD `Cafe\u{0301}` are equal. When display spelling must be exact (for example, noticing a new spelling or matching a parent path spelling), compare `unicodeScalars` with `elementsEqual`.

## Shuffling: numbers, `inout` and typed errors

`ChidoriDomain/Shuffle` holds the shuffle strategies of [decision 0019](../decisions/0019-shuffle-strategies.md). Start reading at `Shuffle.order(of:by:seed:checkCancellation:)`. It uses some Swift that appears nowhere else yet:

- **`inout`:** `random.shuffle(&itemIDs, in: range, ...)` lends the variable to the function, which changes it in place. The `&` marks this at the call. Arrays are values, so without `inout` the function would work on a copy. While a variable is lent, nothing else may use it; the compiler refuses a closure that tries, which is why some closures get the random numbers as a parameter.
- **`throws(ShuffleError)`** names the only error type a function can throw (*typed throws*), so `catch` knows all cases. Plain `throws` allows any error. `ShuffleFolderTree` uses the typed form. `ShuffleInput` and `Shuffle.order` need the plain one, because they also pass on the error of the caller's cancellation check.
- **Cancellation without concurrency:** the domain takes a closure that throws to stop the work. A task passes `Task.checkCancellation` itself, without calling it: a function can be used wherever a closure of the same type is expected. `@escaping` is needed because the closure is stored in a struct.
- **Enum cases with their own options:** `ShuffleConfiguration.weighted(by:strength:runLimit:)` carries exactly the values that a weighted shuffle has. `case let .weighted(grouping, strength, runLimit)` takes them out again. `Codable` is written by hand, so the JSON names everything and stays readable when cases are added.
- **`case let x?`** matches an optional that has a value: `for case let parent? in parents` skips every `nil`.
- **128-bit products:** `a.multipliedFullWidth(by: b)` returns the upper and lower 64 bits, where `a * b` would crash on overflow. `&+` and `&-` wrap around instead.
- **Arrays instead of objects:** a folder tree is several arrays indexed by the folder's position. A million small objects would each need memory of their own and be slow to visit; arrays are compact and read in order.

## Swift glossary

| Term | Meaning |
|---|---|
| `let` / `var` | Immutable / mutable binding |
| `T?` | Optional value (value or `nil`) |
| `guard let` | Early-exit unwrap of an optional |
| `struct` / `class` / `actor` | Value type / reference type / actor-isolated reference type |
| `protocol` | Interface; conforming types implement its requirements |
| `extension` | Add behavior to an existing type |
| `throws` / `rethrows` | Function can throw an error / only if a closure argument throws |
| `try` / `try?` | Call a throwing function / turn a throw into `nil` |
| `@main` | Program entry point |
| `@MainActor` | Isolated to the main thread |
| `@objc` | Exposed to Objective-C selectors |
| `@Sendable` | Safe to pass across concurrency domains |
| `static` | Type-level property or method |
| `init` | Initializer (constructor) |
| `deinit` | Destructor for a class |
| `defer` | Run a block when the current scope exits |
| `private` / `internal` / `public` | Access levels within file/type, module, and outside the module |
