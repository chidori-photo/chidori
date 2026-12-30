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

## What the Mac remembers

After a change on the NAS, the Mac can still give the old answer. Measured on 2026-12-30 on the real share ([#1245](https://github.com/chidori-photo/chidori/issues/1245)), with made-up files that were changed on the NAS itself, three times each. The time counts from the last question before the change, not from the change: with 0, 5 or 20 s between the two, it was nearly the same.

| The Mac asked before | and asks after the change | Old for |
|---|---|---|
| for the size and time of a file (`lstat`), or listed its folder | the same (`lstat`): the file was replaced or deleted | **about 30 s** (30.3 to 31.3) |
| listed a folder | the same listing | about 30 s |
| listed the folder above | whether the folder is there: it was deleted | about 30 s |
| for a name that isn't there | the same | about 3 s |
| for a folder's time, also after listing it or the folder above | the same | about 3 s |
| with `lstat`, or a listing | opens the file: size, time and content (`open`, `fstat`, `pread`) | never old, also right away |
| for a name that isn't there, or a file that was deleted | opens it | never old, if the Mac [doesn't take its folder for gone](#what-opening-says) |
| **read a file** | reads another one in its place with the **same size and time**, without `F_NOCACHE` | **the old content**, for at least 12 s; nobody measured when it ends |
| the same | the same, with `F_NOCACHE` | never old |
| nothing: the Mac itself renames or deletes | anything | never old |

So in these tries, opening a file always told the truth about its size and time, `lstat` didn't, and reading it did so only with `F_NOCACHE`: 12 of 12 tries gave the old content without it, and none of 12 with it. That is why chidori reads photos with it since [#1246](https://github.com/chidori-photo/chidori/issues/1246).

- **How the files were replaced isn't recorded** in #1245, only that it happened on the NAS itself: by renaming another file over them, or by writing into them.
- **Only from Apple's source, not measured:** with `F_NOCACHE`, macOS's SMB client asks the NAS whatever the Mac has in its memory, wherever the part begins and ends, and it closes the file on the NAS at once. Without it, the client can put off closing, and give the still open file to whoever opens it next. That is from [the published source](https://github.com/apple-oss-distributions/SMBClient/blob/main/kernel/smbfs/smbfs_vnops.c) (`smbfs_vnop_read`, `smbfs_close` and `smbfs_open`), read on 2026-12-30; it can differ from the macOS on this Mac.
- **Two exceptions follow from that source:** a file that a program on this Mac holds open with an exclusive lock is read through the Mac's memory also with `F_NOCACHE`, and if closing a file was put off before another one was renamed over it on the NAS, opening the name can still give the old file.
- **The Mac's own disk is different.** There, a read with `F_NOCACHE` leaves nothing in the Mac's memory, but still answers from what is in it already, also for whole pages. So only a NAS can show the fault.

### What opening says

Measured on 2026-12-30 on the same share ([#1246](https://github.com/chidori-photo/chidori/issues/1246)), with made-up folders that the Mac had listed and that were changed on the NAS itself. The answers are in the order in which the Mac asked.

| Change | Asked after | Tries | Opening it | `lstat` | Opening it again |
|---|---|---:|---|---|---|
| A folder was deleted or renamed | 1, 40 or 100 s | 11 of 12 | not found | not found | **opens**, and `fstat` says not found |
| The same | 1 s, renamed, its parent not listed again | 1 of 12 | not found | **still there** | **opens, and `fstat` finds it** |

| A folder was away while the Mac looked inside it, and is back since | Tries | Opening a photo in it by its path | `lstat` | One name after the other, from the share's folder | Then again by its path |
|---|---:|---|---|---|---|
| 0 s | 3 of 3 | **not found** | **not found** | opens | opens |
| 1 s | 3 of 3 | **not found** | **not found** | opens | opens |
| 5 s | 3 of 3 | opens | opens | opens | opens |

All looks of one line in the second table together took 54 to 123 ms. So `LocalFileSystem.openedEntry` takes "not found" from `fstat` like one from opening, and before it says that something is gone, it opens the names one after the other.

Only from the same source, read on 2026-12-30 and not measured (`smbfs_vnop_compound_open`, `smbfs_vnop_open_common` and `smbfs_vnop_lookup`):

- **If the Mac doesn't know the name yet, opening it says `ENOENT` for any error,** also if the NAS refused to say what is there. A name that is gone is always one of those, so opening one name after the other doesn't change that. `lstat` gives the real error, and opening doesn't make the Mac remember that nothing is there, so `lstat` asks the NAS after it. That is why both have to say that something is gone.
- **One gap is left:** if something else has looked up the name in the last 3 seconds and it wasn't there, `lstat` repeats that. If the photo has come back since and the NAS refuses to open it just then, it still seems gone.
- **Opening a folder that the Mac knows doesn't ask the NAS,** as measured above. So shortly after a folder was deleted or renamed, it can still seem to be there, as in 1 of the 12 tries.

Not measured: a stalled connection, and videos, which ffprobe and ffmpeg read without `F_NOCACHE`.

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
