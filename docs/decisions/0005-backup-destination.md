# 0005: Backup destination is the NAS

- **Status:** Accepted for destination — 2026-12-20; schedule, retention and thumbnail inclusion remain open.
- **Decides:** the destination half of the backup open decision in [docs/ROADMAP.md](../ROADMAP.md).

## Decision

Versioned catalog backups go to the NAS. The NAS itself is backed up by rustic, so the catalog backup inherits that off-site protection without adding a cloud service to chidori. Backups remain scheduled, versioned and restorable, and a missed backup runs when the NAS is reachable again. The live catalog stays on the Mac's local SSD.

## Why

The NAS is already the user's off-Mac storage and is already covered by rustic. This fits the no-cloud boundary and avoids a second backup service.

## Still open

- Backup schedule and retention policy.

Thumbnails are excluded from backups: they live in a disposable local cache (decision [0010](0010-thumbnail-storage.md)).
