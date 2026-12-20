# 0014: Daily catalog backup with five retained versions

- **Status:** Accepted — 2026-12-20.
- **Date:** 2026-12-20
- **Decides:** the backup schedule and retention open decision in [docs/ROADMAP.md](../ROADMAP.md).

## Decision

- **Schedule:** run one automatic catalog backup per day. Each successful backup creates a new version.
- **Missed backups:** if the NAS is unreachable at the scheduled time, the backup runs once when the NAS becomes reachable again (consistent with [decision 0005](0005-backup-destination.md)).
- **Retention:** keep the five most recent backup versions. After a new version is successfully written, remove chidori-managed backup versions older than the newest five.
- **Scope:** backups go to the NAS ([decision 0005](0005-backup-destination.md)) and exclude thumbnails and caches ([decision 0010](0010-thumbnail-storage.md)). Pruning only touches backup versions managed by chidori inside its backup area, never other files on the NAS.
- **Restore:** the backup must be restorable, and the restore path is tested as part of M5.

## Why

One backup a day with five retained versions gives bounded storage and a simple recovery window, while the NAS itself is protected off-site by rustic (decision 0005).
