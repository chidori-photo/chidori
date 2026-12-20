# 0006: SwiftPM module names

- **Status:** Accepted — 2026-12-20.
- **Decides:** the module-naming half of the SwiftPM module boundaries open decision in [docs/ROADMAP.md](../ROADMAP.md).

## Decision

Name the SwiftPM modules after the app:

- `ChidoriDomain` — pure rules and value types.
- `ChidoriServices` — use cases, actor services and port protocols.
- `ChidoriPersistence` — GRDB schema, migrations and the `CatalogStore` implementation.
- `ChidoriFileSystem` — `FileManager`, hashing, volume monitoring and `rename()`.
- `ChidoriImaging` — ImageIO, video metadata/poster frames and Core Image.
- App target — AppKit/SwiftUI views, composition root and app lifecycle.

The layer-to-module mapping is recorded in [docs/ARCHITECTURE.md](../ARCHITECTURE.md#swiftpm-module-map). Ports remain protocols in `ChidoriServices`; the whiteboard's separate Ports box is conceptual, not a separate module.

## Why

`DAM*` was a placeholder in the roadmap while the app was named chidori. Matching the module prefix to the app name avoids a naming mismatch in every import and target declaration, and keeps the hexagonal mapping explicit without adding a sixth core module for ports.
