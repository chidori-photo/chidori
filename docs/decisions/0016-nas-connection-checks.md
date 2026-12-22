# 0016: NAS connection checks and time limits

- **Status:** Accepted — 2026-12-21.
- **Date:** 2026-12-21
- **Decides:** how chidori tells a disconnected or stalled NAS from a missing file or a bad folder (system invariant S5, domain invariant D19, [issue #127](https://github.com/chidori-photo/chidori/issues/127)).

## Context

Tested on the one Mac and NAS chidori is for: Wi-Fi turned off, SMB traffic blocked by a firewall rule with the network up, and a NAS restart. Each was run once. Sleep wasn't tested on its own, because the maintainer doesn't put this Mac to sleep.

| Question | Result |
|---|---|
| Errors during an outage | `ENOTCONN`, `ETIMEDOUT`, `ENOENT` and `EACCES` |
| How long a blocked call lasts | 10 to 12 s after losing Wi-Fi; 30 s in the stall, when macOS ended it |
| Slowest healthy calls | 17 s for the first listing of the largest folders (about 10,000 files); 19 s for a small read while the NAS was busy after its restart |
| Mount table | The share stayed listed for up to 55 s after the NAS stopped answering |
| Mount path | Can exist without the share: `statfs` succeeds and opening it returns `EACCES` |
| Cheap checks | `statfs`, opening the root and looking up a missing name are often answered from the Mac's cache |
| Notifications | `didUnmount` and `didMount` arrived every time; `willUnmount` didn't arrive in the stall |
| After reconnecting | Mounted once, at the same path. macOS can fall back from port 445 to port 139 |
| Names | The share ignores case and Unicode form when opening a path, but the NAS disk doesn't ignore case. A few dozen folder pairs differ only by case: the Mac lists both names, and both open the same content |
| Snapshot folders | None at the top level of the root or the share |

Not known: whether a listing can come back empty or cut short without an error, and which errors a failing disk returns. Neither was seen, so the design must not depend on the answer.

## Decision

**Connection check.** The volume counts as connected only if both are true:

1. The mount table, read without waiting, lists the volume's server and share. A path that exists isn't enough.
2. A TCP connection to the server succeeds on port 445 or, if that fails, port 139, with a limit of 3 s for each.

Run the check after any file or folder error, before counting the error against that file or folder. The mount's `f_fsid` must also be the same as before the failed call: it changes with every mount, so a different value means the share was remounted in between. This is session data only and never identifies the volume ([decision 0013](0013-volume-identity-on-smb.md)).

If the check fails, report a disconnect and leave the job resumable. If it succeeds, the error belongs to that file or folder.

**Missing files and folders.** `ENOENT` alone never marks anything missing. The connection check must pass afterwards, with the same `f_fsid`.

**Time limits.** Pause never waits for a blocked call. Each listing or read gets a limit of 60 s, as a safety net behind the 30 s after which macOS gave up. A shorter limit could fail healthy folders.

**Where it runs.** Listings, reads and `statfs` can all block, so none of them runs on the main thread or Swift's shared thread pool.

**Noticing changes.** Refresh the volume status on `didMount` and `didUnmount`. Don't rely on `willUnmount`. A stall sends no notification for most of a minute, so failed calls must trigger the check too.

**Names that differ only by case.** Index the content once, under the first name listed, and report the pair. Don't build support for two separate folders, because the Mac can't open the second one.

## Consequences

- A disconnect takes up to 30 s to show while a call is blocked, and up to 60 s if macOS doesn't end it.
- To simulate a stall, block ports 445 and 139 with a firewall rule on the Mac. Blocking only 445 lets the share come back over 139.
- Sleep and wake get no special handling.
