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

## Whole checks on the NAS

Measured on 2026-12-29 with the code of [#638](https://github.com/chidori-photo/chidori/issues/638) before it was merged, in a release build, with a copy of the real catalog (48,422 folders, 3.5 million files) and the real folders, which were only read. Reading fingerprints was off. The Mac also ran tests, and chidori was closed during the first check. Each folder's current time was stored before, as if all had just been listed.

| Part of a check in between | First | Second |
|---|---:|---:|
| Matching before it | 341 s | about 6 min |
| Asking 48,412 folders for their times, 16 at once | 92 s | about 100 s |
| Listing 1,396 folders whose turn it was | 7.5 min | not recorded |

- **One answer** took 30 ms in the median and 41 ms at most in 95 of 100. The very first look, before the NAS had them in memory, took 209 s, with 43 and 213 ms.
- **Nothing was taken for changed** by mistake: no folder except 10 that weren't there any more.
- **So a changed folder is found about 7 minutes after a check starts.** Listing all of them would take 1.6 hours at the pace of the third part.
- **Matching is what holds it up.** It looks at 358,464 file sizes, and in all but 2 of them, a photo that still has no fingerprint keeps it from deciding anything: [#1166](https://github.com/nledford/chidori/issues/1166).
