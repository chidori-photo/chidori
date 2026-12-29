# Times of folders

What a folder's own modification time says, and how long it takes to ask for it ([#638](https://github.com/chidori-photo/chidori/issues/638), [decision 0017](../decisions/0017-folder-states-and-missing-files.md#changed-folders)). The numbers from the NAS are the maintainer's, taken from the issue.

## What changes the time

Measured on 2026-12-25 in a test folder on the NAS (Samba on ext4, over Wi-Fi). Changes from the Mac and directly on the NAS gave the same result.

| Change | The folder's time changes |
|---|---|
| A file or subfolder is created, deleted, renamed (also only its case), moved in or out | yes |
| A file is replaced through a temporary file | yes |
| A file is overwritten in place, or only its date changes | **no** |
| Anything deeper inside | **no**, only in the folder directly affected |

`aFolderHasANewTimeAfterWhatHappensDirectlyInIt` checks the same for folders on the Mac.

**The Mac's cache:** after a change on the NAS, a repeated look still gave the old time after 1 s and the new one after 10 s. A repeated listing was still old after 10 s and new after 40 s.

## How long it takes

| | Each | All folders |
|---|---:|---:|
| Listing, 117 folders of about 20 files | 230 ms | 3 to 5 h (calculated) |
| Time, one at a time (2026-12-27, the real library) | 68 ms | |
| Time, 16 at once (2026-12-27, 48,414 real folders) | 2.8 ms | **85 s** |
| Time, 64 at once | 2.2 ms | |

More than 16 at once are hardly faster, so a check asks 16 at once.

## What chidori needs for it

Command: `just bench-changed-folders`. 40,000 made-up folders in the shape of a real library, ten of them with a new photo, and a NAS that answers at once. It fails if the check lists other folders than these ten and the part whose turn it is.

Measured on 2026-12-29, release build:

| Check of all folders | Listed | Until the changes are there | Until it is over | Longest step | Reading all folders from the catalog | Most memory |
|---|---:|---:|---:|---:|---:|---:|
| Times are stored | 1122 | 1.90 s | 3.43 s | 851.1 ms | 885.1 ms | 119.7 MB |
| First one after the update | 40000 | 1.85 s | 18.34 s | 858.9 ms | 850.2 ms | 149.0 MB |

- **The changes are there after about 2 s,** besides the time that the NAS needs.
- **The first check after the update lists every folder once,** because no time is stored yet. On the NAS that takes hours, as every check did before.
- **The longest step is one read of all folders from the catalog.** While it runs, an opened folder waits for its check. Checks have done that before, too, but they come more often now.
