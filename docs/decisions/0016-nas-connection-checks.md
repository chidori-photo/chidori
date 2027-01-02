# 0016: NAS connection checks and time limits

- **Status:** Accepted — 2026-12-21.
- **Date:** 2026-12-21
- **Decides:** how chidori tells a disconnected or stalled NAS from a missing file or a bad folder (system invariant S5, domain invariant D19, [issue #127](https://github.com/chidori-photo/chidori/issues/127)).

## Context

Tested on the one Mac and NAS chidori is for: Wi-Fi turned off, SMB traffic blocked by a firewall rule with the network up, and a NAS restart. Each was run once. Sleep wasn't tested on its own, because the maintainer doesn't put this Mac to sleep.

| Question | Result |
|---|---|
| Errors during an outage | `ENOTCONN`, `ETIMEDOUT`, `EACCES` and `ENOENT`, almost certainly including one `ENOENT` while the share was still mounted |
| How long a blocked call lasted | 10 to 12 s after losing Wi-Fi; 30 s in the stall, when macOS ended it |
| Slowest healthy calls | 17 s for the first listing of the largest folders (about 10,000 files); 19 s for a small read while the NAS was busy after its restart |
| Mount table | In the stall, the share stayed listed for 55 s after the NAS stopped answering |
| Mount path | Can exist without the share: `statfs` succeeds and opening it returns `EACCES` |
| Checks that can mislead | `statfs`, opening the root and looking up a missing name can be answered from the Mac's cache. A port can answer while the share doesn't work: macOS can use port 445 or 139, and after the restart port 445 answered 36 s before the share was mounted |
| A check that worked | Reading a file with `F_NOCACHE` failed in each outage where the share was mounted. On a healthy connection, repeated reads of the same file always took longer than a round trip to the NAS |
| Notifications | `didUnmount` and `didMount` arrived in all three tests; `willUnmount` didn't arrive in the stall |
| After reconnecting | Mounted once, at the same path and with the same server and share, including over port 139 |
| Snapshot folders | None at the top level of the root or the share |

Not known: whether a listing can come back empty or cut short without an error, and which errors a failing disk returns. Neither was seen, so the design must not depend on the answer.

## Decision

**Connection check.** The volume counts as connected only if both are true:

1. The mount table lists the volume's server and share with the same `f_fsid` as when the job or rescan started or was last resumed. It changes with every mount, so a remount in between counts as a disconnect. This is session data only and never identifies the volume ([decision 0013](0013-volume-identity-on-smb.md)).
2. Reading the first bytes of a known file outside the failed folder succeeds with `F_NOCACHE`, within the same 60 s limit as other reads. Use a file this job or rescan has already read, or else one chosen at random from the catalog. If the file is gone, choose another at random, up to three in all. A fixed choice could fail forever after a folder is renamed. How the random one is found is in [decision 0019](0019-shuffle-strategies.md#7-no-stored-random-keys).

**One check for all.** Index jobs and rescans, large photos and backups had three versions of it, which differed. Since 2026-12-27 ([#497](https://github.com/chidori-photo/chidori/issues/497)), `ConnectionCheck` decides for all of them which file comes next and what the answers mean. What they give it and do with the result differs:

| | Index jobs and rescans | Large photos | Backups |
|---|---|---|---|
| Left out | what failed or isn't listed anymore | the photo's own folder | nothing, because no photo is in doubt |
| First file | the last one that the job or rescan has read, or else one that the folder's listing still shows, or else a random one | a random one | on the library's volume a random one, on another one the newest backup, the only file known there |
| After one that is gone | outside the deepest folder that the gone file and the failed folder share | outside the outermost folder of the gone file; if there is none, outside the next one inside | the same for photos; if the newest backup is gone, only the mount counts |
| No file at all | only the mount counts, and nothing is marked missing | only the mount counts | only the mount counts |
| Disconnected | the job or rescan ends, and the job can be resumed | Loupe view says so | the next attempt comes within minutes, not after an hour |

A job or rescan remembers two files: the last one it read, and the last one from another folder, because nothing in the folder that failed can be used. A rescan reads only new and changed photos and those without a fingerprint, so its first check may have to choose at random; from then on it uses the file that this check read. If the remembered file is gone, one from the listing comes next.

If there is no file outside, any file does. The check that waits for the end of an outage has nothing in doubt and leaves out nothing, so it looks for the next file as backups do.

**Errors.**

- `ENOTCONN` and `ETIMEDOUT` always mean a disconnect: stop starting new reads, and leave the job resumable.
- After any other error, or when our own time limit passes, run the check. If it fails, report a disconnect. If it passes, the error belongs to that file or folder and the job continues.
- If several folders fail in a row, interrupt the job even if the check passes.
- Before the first file is indexed there is nothing to read, so only the mount table is checked. Nothing can be marked missing yet, and failed folders can be retried.

**Missing files and folders.** Being absent from a listing never marks anything missing by itself. Each absent file or folder needs its own lookup that returns `ENOENT`, and the check must pass both before and after those lookups. One check before and one after can cover all the lookups of a folder. A lookup that takes longer than 5 s doesn't count, because the connection may have dropped and recovered meanwhile; try again on the next rescan. Since 2026-12-30, the lookup also [opens](0017/before-a-label-moves.md#opens-the-file) each folder, but a photo only right before a label, rating or keyword moves, and if it is a twin of a missing photo whose label is about to move.

**Time limits.** Pause never waits for a blocked call. Each listing or read gets a limit of 60 s, as a safety net in case macOS doesn't end it sooner. A shorter limit could fail healthy folders.

**Making way.** All reads share one connection. While the user waits for a thumbnail in view, or for the photo in Loupe view, index jobs, checks for changes and fingerprints start no new read ([#901](https://github.com/chidori-photo/chidori/issues/901)). Before, 16 of their reads always ran beside the thumbnails and took most of the connection. Decided on 2026-12-27, with [measurements](../benchmarks/waiting-thumbnails.md):

- **One object knows whether the user waits** (`UserWaits`). `ThumbnailService` and `LargePhotos` tell it, and the `NASReader` of the background work asks it before a read starts. It isn't an order for everything that reads. What is loaded ahead doesn't count, and a thumbnail that scrolls into view or out of it changes that at once.
- **A grace period of 200 ms follows the last wait.** When the user scrolls on, the grid gives up the old thumbnails at once. But before the service is asked for the new ones, the details of their photos may have to be read from the catalog, and chidori always looks into the cache. Nothing was awaited in between, so all index reads that were held up, up to 16, could start with every window. Counting each thumbnail from the moment the grid asks wouldn't have been enough, because the grid can't ask without those details. A view that says itself what it waits for would have to follow every thumbnail, every failure and every photo without details, and one mistake there would hold up indexing until chidori is quit. A grace period always ends by itself. It also covers the way to another photo in Loupe view or to another folder, as long as that takes less time.
- **Reads in progress just end,** because nothing can end them.
- **Each read makes way for 2 seconds at most.** Then it goes ahead, but only one at a time. So the background always gets on, even if something is awaited for minutes or is stuck: an index job kept 3 to 4 of 75 reads a second in the benchmark, and work that reads one file after another gets one every two seconds. Two seconds, because a full window takes less.
- **A check that reads 8 files at once reads only one while the user waits** (`NASReader.maxReadsOfACheck`, [#147](https://github.com/chidori-photo/chidori/issues/147)). Otherwise 8 reads would make way together, and after two seconds go ahead one right after the other. So it keeps the share it had when it read one after the other. The up to 8 reads in progress when the user begins to wait just end, as those of an index job do ([measured](../benchmarks/fingerprint-reads.md)).
- **Making way isn't waiting for the NAS,** so it doesn't count towards the 60 s, nor does waiting in a line that moves. A read that hasn't started gives up only if no other started either for 60 s, because stuck ones have all threads. The connection check of a job makes way like its other reads. The 5 s for a lookup begin when it starts.
- **Not everything makes way:** expanding a folder is something the user waits for too. So is Show Backups in Finder. The check that finds out whether an outage is over isn't delayed, because thumbnails wait for it.
- **Of 8 calls of a backup in a row, only one makes way** (`readsPerTurn`, added on 2026-12-29 with [#1110](https://github.com/chidori-photo/chidori/issues/1110)). A backup sends and reads back one part of 8 MiB after the other, with nothing beside it that could go on. If each part made way for two seconds, a backup of 170 parts would take up to 11.5 minutes longer while the user scrolls: 345 calls, with the few before and after. In turns of 8, that is 44 times two seconds, so a minute and a half. A turn also begins if the wait was shorter, or a user who goes from photo to photo with short breaks could still make each part wait. The price: once a turn has begun, up to 7 parts are read or sent beside the thumbnails. Before, all of them were.
- **Rejected for backups:** making way for a fixed time in all, such as a minute. After that, the rest of the backup would run beside the thumbnails without a pause, and a larger catalog has more of that rest.
- **Rejected for backups:** the low priority they had. macOS then slows them down beside any other read ([measured](../benchmarks/fingerprint-reads.md#a-backup-beside-other-reads)), and Back Up Now is something the user waits for too.

**Where it runs.** Listings, reads and `statfs` can all block, so none of them runs on the main thread or Swift's shared thread pool.

**Noticing changes.** Refresh the volume status on `didMount` and `didUnmount`, and whenever the check fails. Don't rely on `willUnmount`. Such a notification is only a hint: the mount table decides, by server and share, so the volume can come back under another path. The lookup has to begin after the hint and has no time limit, because no second hint may come.

**A volume that doesn't answer.** Decided on 2027-01-01 ([#1457](https://github.com/chidori-photo/chidori/issues/1457)). A stalled NAS stays mounted, so chidori says "Volume doesn't answer" in the title and in one message. That isn't the same as "Volume unavailable", which offers Connect.

- **Only the connection check decides it,** never one slow photo or folder. Whatever fails, such as a thumbnail, a folder, an index job or a check for changes, only asks for a connection check. When chidori opens and the first lookup of the volume hasn't ended after 5 s, nobody knows whether it is mounted, and chidori says the same.
- **After a failed check, it checks again by itself:** after 3 s, then 6, 12, 24 and 48 s, and from then on once a minute (`ConnectionWatch`). It does so without the window too.
- **Never two at a time.** The next wait begins only once the check has ended. If its read hangs, the time limit ends the check, but the next one waits for the same thread, so only one read is ever left behind.
- **It ends with an answer, or when the volume isn't mounted anymore.** Then macOS reports when it is back, and chidori checks at once, also if the NAS was only in doubt. An unmount and mount that no look saw shows by the mount itself after a report of macOS.
- **No check while nothing is wrong.** A stall while chidori is idle is noticed late but has no consequence. A regular check could keep the disks of the NAS awake and raise false alarms after sleep.
- **After sleep, the next check comes 3 s later,** because the network needs a moment. If a check began before the Mac slept, or before the volume was mounted again, and finds no answer, that isn't believed.
- **It doesn't flicker.** Within a minute after the NAS answered again, chidori says that it doesn't answer only after two failed checks in a row, 3 s apart.
- **Meanwhile,** failed thumbnails say that the NAS is away and not that they took too long, also once the volume is unmounted. No scheduled check for changes starts, and a folder that the user opens is checked once the NAS answers, unless an index job runs or folders are being chosen or added then, which leaves it to scheduled checks.
- **One message.** What a check, a folder listing, opening a photo or an index job said about the same isn't shown beside the one about the volume. Once the NAS answers, all of these are gone but the job's, which stays until it is resumed.

## Consequences

- In a stall, a job shows the disconnect once a blocked call ends: after 30 s in the test, and after 60 s plus the check at most.
- While the app is idle, a stall shows only once something needs the NAS, or when macOS unmounts the share, which took 55 s in the test. If the NAS answers again before that, the status never changed.
- "Available" means mounted, and not that the NAS answers. Whatever reads from the NAS once the volume is back still needs the connection check.
- To simulate a stall, block ports 445 and 139 with a firewall rule on the Mac. Blocking only 445 lets the share come back over 139.
- Not every call follows this yet. The mount lookups after choosing the library's root, folders to index or the backup folder still run on Swift's shared threads, without a time limit: one at a time, right after the choice. Reveal in Finder and Open in External Player find the volume and the file as decided here, but then call `NSWorkspace` on the main actor. Whether that waits for a stalled NAS isn't known. Both are tracked in [#395](https://github.com/chidori-photo/chidori/issues/395).
- Waking only brings the next connection check forward, if one is planned. Otherwise sleep and wake get no special handling. Tested with a made-up report of macOS, not with a Mac that slept.
