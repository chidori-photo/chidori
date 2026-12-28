# Where to read the code

| File | What it demonstrates |
|---|---|
| `Sources/ChidoriDomain/` | Pure value types grouped by bounded context (`Volumes/`, `Folders/`, `Indexing/`, `Library/`, `Browsing/`, `Annotations/`, `Thumbnails/`, `Paths/`, `Shared/`) and invariant tests (`Rating`, `Label`, `RelativePath`, `VolumeIdentity`, `IndexState`, `MediaKind`) |
| `Sources/ChidoriPersistence/Catalog/CatalogDatabase.swift` + `CatalogDatabase+*.swift` | Production GRDB `CatalogDatabase` core, aggregate extensions, `DatabaseMigrator`, STRICT tables and schema constraints; thumbnail cache index lives under `ThumbnailCache/` |
| `Sources/ChidoriServices/Ports/` + `Catalog/`, `Indexing/`, `Thumbnails/` | Port protocols next to their value types, then catalog use cases, the indexer/rescan actor and thumbnail service |
| `Sources/ChidoriApp/` | Feature subfolders: `App/` lifecycle and composition root, `Onboarding/`, `Browser/`, `Thumbnails/`, `Outline/`, `PreviewSupport/`; library target so previews run in a supported host |
| `Sources/Chidori/ChidoriApp.swift` | Thin executable target with the `@main` SwiftUI scene entry point |
| `Benchmarks/M2Bench/M2Bench.swift` | Production thumbnail pipeline benchmark with concurrency, cache-cap and cancellation measurements (`just bench-m2`) |
| `Sources/ChidoriServices/LargePhotos/LargePhotos.swift` | An actor whose newest call replaces the earlier ones, with loading ahead and a memory limit |
| `Sources/ChidoriDomain/Shuffle/` | Pure algorithms on compact arrays: unbiased random numbers, `inout`, typed throws, cancellation through a closure |
| `Benchmarks/ShuffleBench/ShuffleBench.swift` | Time and peak memory of the shuffle strategies, each in a process of its own (`just bench-shuffle`) |
| `Benchmarks/LoadedItemsBench/LoadedItemsBench.swift` | Main-thread time of the real folder view in a window off the screen, using `@testable import` in a release build (`just bench-loaded-items`) |
| `Sources/ChidoriApp/Browser/AppModel+Ordering.swift` | Showing results that arrive late, or after the user chose something else |
| `Sources/ChidoriServices/Shuffle/OrderingSessions.swift` | An actor in which the newest of several overlapping requests wins |
| `Benchmarks/KeywordBench/` | Adding, removing and counting keywords for 10,000 photos of a made-up catalog, and filtering up to 1,000,000 (`just bench-keywords`) |
| `Benchmarks/SmartCollectionBench/` | Finding the photos of smart collections among 3,500,000 made-up ones (`just bench-smart-collections`) |
| `Benchmarks/MoveMatchingBench/` | Matching moved files among 3,500,000 new photos, and opening a folder meanwhile (`just bench-move-matching`) |
| `Benchmarks/ShuffleSessionBench/` | A shuffled or sorted order from the catalog to the finished order, with up to 3,500,000 made-up photos (`just bench-shuffle-sessions`), the numbers in the folder tree and the Keyword List (`just bench-photo-counts`), and the check for damage (`just bench-catalog-check`) |
| `Sources/ChidoriImaging/Files/` | Reading a file with `pread` into memory that macOS hands out page by page, asking which pages were used, and closing and freeing both in `deinit` |
| `Tools/LightCraftTakeover/Library/JSONReader.swift` | Reading JSON of several gigabytes from a memory-mapped file, value by value, with `UnsafeRawBufferPointer` and bounds checks of its own |
