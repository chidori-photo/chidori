# Swift concurrency

## Swift concurrency in one page

- **Main actor:** UI work and AppKit callbacks run on the main thread. Mark UI coordinating code `@MainActor`. Never do NAS or slow file I/O on the main actor (system invariant S5).
- **Actors:** an `actor` protects mutable state. Calls from outside are asynchronous and serialized by Swift, but only between `await`s: while one call is suspended, another can run and change the actor's state (*reentrancy*), so check again after an `await` before acting on what you knew. `CatalogIndexer` does this with a `RunToken`, checked right before every catalog write. The production `CatalogIndexer` is an actor because it owns the indexing loop and a mutable `SplitMix64` generator for connection checks; `CatalogWriter` and the future `ThumbnailService` are also actors.
- **async/await:** `async` functions suspend; callers `await` them. `Task { ... }` starts asynchronous work.
- **Sendable:** a type that can safely cross isolation boundaries. Pure value types with Sendable properties conform automatically.
- **Strict checking:** the M0 workspace uses Swift 6 language mode (`swiftLanguageModes: [.v6]`), so concurrency violations are compile errors.
- **`@concurrent`** makes an `async` function run off the main actor even if that calls it, as `PhotosToChange.items()` does.

The spikes are mostly synchronous command-line benchmarks. `GridSpike` is the exception: AppKit requires a main-thread run loop, so its coordinator is `@MainActor` and its display callback is `@objc`.

## Ordering sessions: requests that overlap

`OrderingSessions` in `ChidoriServices/Shuffle` keeps the order of the open view, shuffled or sorted together with subfolders. Working one out can take a second or more, and meanwhile the user may reshuffle, or a refresh may come. The actor shows how to let the newest request win:

- **`Task { ... }` in an actor** runs its code in the same actor, but later: nothing else happens there until the current call reaches an `await`. So `start` can store the new task in `running` before the task looks at it.
- **`@concurrent`** on an `async` function makes it run on Swift's shared threads, not in the actor that calls it. The actor stays free for other calls while an order is worked out.
- **`task.cancel()`** only sets a mark. The work has to look at it with `Task.checkCancellation()`, which throws `CancellationError`. The reads and the shuffle do so every few thousand photos.
- **`await task.result`** waits for a task and returns its value or its error, without throwing. A new request waits like this for the canceled one to stop. Never write a loop that awaits a finished task until some state changes: that `await` returns at once, so the actor might never get to the change. Here each request updates the state before its task ends.
- **`withTaskCancellationHandler`** passes a cancellation on. A task made with `Task { ... }` is independent, so canceling the caller doesn't cancel it by itself.
- **GRDB's `read` has two forms.** `try await read` interrupts SQLite when the task is canceled, even in the middle of a long search without results, or while SQLite sorts and has no first row yet. `CatalogDatabase+Filter.swift` and `sortedItemIDs(of:by:)` use it. In a function that isn't `async`, `read` keeps going until the code inside it checks.
- **After every `await`, look again:** another call may have changed the actor's state. `Task.checkCancellation()` right after the work is enough here, because whoever replaces or closes a request also cancels its task.
- **No `await` means no interruption.** `start` replaces the seed and the current session one right after the other. Nothing else can run in the actor between them, so no canceled reshuffle leaves a new seed behind.
- **Time comes in as a function,** `now`, which returns a `ContinuousClock.Instant`. That clock only goes forward, unlike the time of day. A test passes a clock of its own and moves it, so it checks a pause of 20 seconds without waiting.
- **An enum for what a session can be:** `OrderingSession.Order` is `.shuffled` with a configuration and seed, or `.sorted` with a sort order. So no sorted session can have a seed, and `switch` makes the compiler ask for both cases.

## Orders that take a while: showing results that come late

`AppModel+Ordering.swift` shows the orders of `OrderingSessions`. The user can do anything while one is worked out, so the model never assumes that a result is still wanted:

- **Nothing changes until the order is there.** `OrderChoice` holds what the user chose: the sort order, the shuffle settings and the switch for subfolders. They and the photos on screen are replaced together, in one step without an `await`. So canceling has nothing to undo, and no view ever sees half of a change.
- **Each request has a number.** After every `await`, the function compares its number with that of the pending request. If a newer one took its place, it returns and leaves everything alone, also when it failed.
- **`Task { ... }.value`** waits for a task without passing on a cancellation. When polling ends, its task is canceled, but an order it happened to wait for goes on.
- **A queue instead of many tasks.** Refreshes run one after the other in a single task (`orderRefreshTask`), and two of the same kind in a row count once. Otherwise each poll during a slow first order would leave a task behind.
- **`@State` with `.sheet(item:)`** shows the settings. The sheet opens when the value is set and closes when it is nil. A new `id` each time makes SwiftUI start with a new draft.

## The event log: telling an actor something without waiting

`EventLog` in `ChidoriServices/EventLog` hears of things in the middle of work that must not wait for it ([decision 0030](../decisions/0030-event-log.md)):

- **`nonisolated`** on a function of an actor runs it where it is called, without waiting for the actor's turn. So `record` isn't `async`, and it can't touch what the actor protects. It puts the event into `EventQueue`, a class with a `Mutex`: a lock that is only held while an array grows by one.
- **A `Task` for each event would lose the order,** because nothing says which of two tasks gets to the actor first. Here the queue has the order, and one task at a time takes everything out of it.
- **A stored `Task` as the result of work:** `openedStore` keeps the task that opens the file. Whoever needs the file meanwhile awaits the same one, so it is opened only once although the actor can be interrupted at each `await`.
- **`DispatchSemaphore.wait`** holds up a thread, which async code must never do. `finish` does it on the main thread, once, right before chidori is gone: nothing else can happen there anymore, and that is what is wanted.
