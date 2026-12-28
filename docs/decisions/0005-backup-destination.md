# 0005: Backup destination is the NAS

- **Status:** Accepted — 2026-12-20. Schedule and retention are in [decision 0014](0014-backup-schedule-and-retention.md); thumbnail exclusion is in [decision 0010](0010-thumbnail-storage.md).
- **Decides:** the destination half of the backup open decision in [docs/ROADMAP.md](../ROADMAP.md).

## Decision

Versioned catalog backups go to the NAS. The NAS itself is backed up by rustic, so the catalog backup inherits that off-site protection without adding a cloud service to chidori. Backups remain scheduled, versioned and restorable, and a missed backup runs when the NAS is reachable again. The live catalog stays on the Mac's local SSD.

Since 2026-12-23 the user can turn on a second place, iCloud Drive ([decision 0014](0014-backup-schedule-and-retention.md#a-second-place-icloud-drive)). Since 2026-12-27 each of the two has [a switch](0014-backup-schedule-and-retention.md#a-switch-for-each-place), so the NAS is no longer always one of them: the user can back up to either, to both or to none.

## Why

The NAS is already the user's off-Mac storage and is already covered by rustic. This fits the no-cloud boundary and avoids a second backup service.

Thumbnails are excluded from backups: they live in a disposable local cache (decision [0010](0010-thumbnail-storage.md)).
