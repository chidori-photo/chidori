# Swift and AppKit guide for chidori

This guide explains the Swift, AppKit, SwiftUI and framework idioms used in this repository for a maintainer who knows other languages well but is new to Swift and Apple's UI frameworks. It is paired with comments in the code. `GRDBSpike`, `GridSpike` and `ThumbnailSpike` in the examples are the first measurements for M0, which are only in Git's history now ([m0.md](benchmarks/m0.md#measurement-workspace)).

Each topic has a file of its own. Read those that your task touches. If you are new to Swift, start with the first three. When new frameworks or patterns enter the codebase, add a short section to the topic's file and comments at the first use. This page changes only when a topic is added or renamed.

## Swift

| Topic | Read it for |
|---|---|
| [The Swift language](swift-guide/language.md) | How a file reads: optionals, closures, enums, protocols, macros, strings, `inout`, typed errors. Ends with a glossary |
| [Swift concurrency](swift-guide/concurrency.md) | `async`, actors, tasks and canceling; requests that overlap, and results that come late |
| [Packages and tests](swift-guide/packages-and-tests.md) | `Package.swift`, and tests with Swift Testing |
| [Where to read the code](swift-guide/where-to-read.md) | Which files are good examples of what, and the benchmarks |

## The app

| Topic | Read it for |
|---|---|
| [The app](swift-guide/app.md) | What AppKit and SwiftUI each do, how the app starts, work without a window, quitting |
| [Menus and their keys](swift-guide/menus.md) | The menu bar, context menus, keys, Undo and Select All |
| [The main window](swift-guide/window.md) | Sidebar, right panel, toolbars, messages, motion, narrow and short windows |
| [The folder tree and long lists](swift-guide/trees-and-lists.md) | `NSOutlineView`, SwiftUI's `List`, the Keyword List and its field |
| [Forms and sheets](swift-guide/forms.md) | Drafts, bindings, pickers, AppKit controls in SwiftUI |
| [SwiftUI previews](swift-guide/previews.md) | `#Preview` and its made-up data |

## Photos

| Topic | Read it for |
|---|---|
| [The grid and the filmstrip](swift-guide/grid.md) | `NSCollectionView`, layouts, cells, loading the photos of a folder, the selection |
| [Scrolling and keeping the place](swift-guide/scrolling.md) | Safe areas, insets, and which photos stay in view after a change or a launch |
| [Loupe view](swift-guide/loupe.md) | Showing and zooming one large photo, Core Animation, the frame for the keyboard focus |
| [Images](swift-guide/images.md) | ImageIO, CoreGraphics, raw memory, metadata and capture dates |
| [Thumbnails](swift-guide/thumbnails.md) | Cache, limits, requests, log messages |

## Files, catalog and other programs

| Topic | Read it for |
|---|---|
| [Files](swift-guide/files.md) | Listing folders, file errors, reading from the NAS with `NASReader`, fingerprints |
| [Index jobs and checks for changes](swift-guide/jobs-and-checks.md) | The indexer, rescans, moved photos, and how the app runs and shows them |
| [Database](swift-guide/database.md) | GRDB, migrations, SQLite's indexes and queries |
| [Backups](swift-guide/backups.md) | SQLite's backup function, file descriptors, iCloud Drive |
| [Other programs](swift-guide/other-programs.md) | Running ffmpeg and ffprobe, Reveal in Finder, opening a video in a player |
