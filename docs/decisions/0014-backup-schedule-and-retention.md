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

## How it works

Added on 2026-12-22 with [#210](https://github.com/chidori-photo/chidori/issues/210).

- **Folder:** `chidori backups` at the top of the volume that holds the library. The library is always a folder inside that volume, never its top, so backups are never indexed.
- **A backup is complete or doesn't look like one.** chidori copies the open catalog with SQLite's backup function to a temporary file on the Mac, checks it with `PRAGMA quick_check` and compares its migrations. It sends the copy under a name ending in `.unfinished`, reads it back from the NAS past the Mac's cache, compares SHA-256 checksums and only then renames it.
- **Names** hold the time in UTC and the catalog number: `chidori-20270105T190000Z-catalog-v1.sqlite`. The time comes first, so they sort by time. chidori only removes files with exactly such names.
- **When:** a minute after launch and then every five minutes, chidori checks whether the last backup is a day old. So a missed one is made within minutes after the NAS is back. After any other failure it waits an hour, because each attempt copies the whole catalog.
- **The time of the last backup is remembered on the Mac**, because it matters most while the NAS is away. If the backups are deleted from the NAS, chidori notices nothing and makes the next one a day after the last.
- **A clock that was set back** leaves backups with a time in the future. They count as the oldest, or they would push out every new one.
- **Only a release backs up** ([decision 0018](0018-versions-and-releases.md)).

Five versions are five days. A catalog that was replaced or damaged by mistake pushes out the last good backup after that, so copy a backup you need out of the folder first ([how to restore](../RELEASING.md#restore-a-backup-from-the-nas)).

## Why

One backup a day with five retained versions gives bounded storage and a simple recovery window, while the NAS itself is protected off-site by rustic (decision 0005).
