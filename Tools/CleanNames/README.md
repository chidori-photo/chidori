# Clean names for files on the NAS

Gives files and folders on the NAS clean names, once, and chidori's catalog the same ones ([#970](https://github.com/chidori-photo/chidori/issues/970)). So all photos keep their labels, ratings, keywords and dates.

| Program | Runs on | Does |
|---|---|---|
| `clean_names.py` | the NAS | Lists, renames, and takes it back |
| `just clean-names` | the Mac | Finds out what chidori calls each file, and changes a copy of the catalog |
| `just clean-names-check` | the Mac | Checks all of it in a second way. It shares no code with the other two |

The one for the NAS is in Python, with nothing but its standard library: a shell can't compare names without regard to case and accents, read their exact bytes from JSON, or wait until a note is on the disk. It needs Python 3.6 or later.

## What it does and doesn't do

- **Nothing is ever replaced.** Linux renames only if the new name is free, in one step (`renameat2` with `RENAME_NOREPLACE`). Where the disk can't do that, a file first gets the new name as a second one, which fails if it is taken, and then loses the old one. A folder can't have two names. So it is renamed after one more look whether the name is free. If something got that name in this very moment, Linux still refuses, unless it is an empty folder.
- **Each step is noted before it happens,** and is on the disk first. After an interruption, the same command goes on, and `undo` takes back whatever was done.
- **Only what is sure gets a new name.** The share shows some files by made-up names, such as `ABCDE~1.JPG`. Which one that is, size and time to the second say. If several files in a folder have the same, their contents decide. A folder is known by what is in it. Whatever isn't one to one keeps its name and is in the report with the reason.
- **Thumbnails are made again** when they are shown, for each photo with a new path, also in renamed folders. The path is a part of their keys, with the size and the time. The old ones go when the cache needs space. The report has the number.

## Before

1. Finish the takeover from LightCraft first. It finds photos by their paths in LightCraft, which has the old names from then on. LightCraft itself won't find the renamed files either.
2. Let chidori check the folders for changes, so that it knows them as they are.
3. Let nothing else write to these folders until the end, such as a sync or a download.
4. In chidori, choose Back Up Now, wait until it is done, and quit chidori. The backup must not be older than a day in step 6 below. **Don't open it again until the new catalog is in place.** With the old one, it would take each renamed file for a missing and a new one.
5. Choose a folder on the Mac for the runs, such as `~/Clean names`. It has to be outside of this repository, and not the one of the takeover. Choose one on the NAS for the log, outside of the photo library.

The plan is a JSON list with an entry for each name: `[is it a folder (0 or 1), folder that it is in, old name, new name, [reasons]]`. The paths are those of the NAS, with the old names, also for what is in a folder that gets a new name. A name that is no valid text is `{"hex": "…"}` with its bytes. Make the plan right before, from a fresh list.

## The steps

On the NAS, in a session that goes on without the connection, such as `tmux`. `/path/to/library` is chidori's root folder, as the NAS calls it. The user has to be allowed to rename there.

1. **List.** This only reads.

   ```sh
   nice python3 clean_names.py list plan.json /path/to/library listing.jsonl
   ```

2. **Prepare,** on the Mac, with that list. It works on a copy of the catalog, and also tries the new names there.

   ```sh
   catalog=~/Library/"Application Support"/Chidori/catalog.sqlite
   just clean-names prepare "$catalog" listing.jsonl ~/"Clean names"
   ```

   Read `run-1/report.txt`: which names stay and why, and which smart collections would find other photos, because they look for a text in the path. Change those afterwards in chidori, or take the entries out of the plan and begin again. Each `prepare` makes a new folder: `run-2`, `run-3` and so on.

3. **Rename,** on the NAS, with `renames.jsonl` from the folder of the run. The first command only says what it would do.

   ```sh
   python3 clean_names.py rename renames.jsonl /path/to/names.log
   python3 clean_names.py rename renames.jsonl /path/to/names.log --really
   ```

4. **Look again,** on the NAS. This only reads.

   ```sh
   nice python3 clean_names.py look /path/to/names.log listing.jsonl listing-after.jsonl
   ```

5. **Apply,** on the Mac, with the log and the new list, and let the run be checked. It has to say PASSED.

   ```sh
   just clean-names apply ~/"Clean names/run-1" names.log listing-after.jsonl
   just clean-names-check ~/"Clean names/run-1"
   ```

6. **Put it in place.** Name the folder with chidori's backups, which Settings shows. If the NAS can't be reached, look at the backup yourself and write `--without-backup` instead.

   ```sh
   just clean-names place "$catalog" ~/"Clean names/run-1" --backups "/Volumes/<share>/<backup folder>"
   ```

   The folder `Chidori` in `Application Support` is now called `Chidori before clean names run-1`, and a new one has the new catalog.

7. **Open chidori,** look at some of the renamed photos, and let it check their folders for changes. It should find nothing new and nothing missing.

Keep the log, the folder of the run and `Chidori before clean names run-1` until you are sure. chidori's backups from before have the old names.

## Try it in a validation folder first

All steps with a few files, on the real NAS and the real catalog:

1. On the NAS, make a folder in the library, such as `validation`, and copy some of the files and one or two folders from the plan into it, with their times (`cp -a`). Take some of each kind: with `:`, `?` and `"`, with spaces, with bytes that are no text, and two with the same size and time.
2. In chidori, index this folder, and give some of the photos a label and a keyword.
3. Make a plan with only the names in there, and do all the steps, with the whole library as `/path/to/library`.
4. Then take it back, as below for step 6, and look at the folder in chidori again.
5. Delete the folder on the NAS, and let chidori check its folder for changes.

Interrupt `rename --really` once with Control-C, and start it again.

## Going back

| After step | Do |
|---|---|
| 1 or 2 | Nothing: nothing was changed. You can open chidori, and begin again with step 1 later |
| 3, 4 or 5, also when interrupted | On the NAS: `python3 clean_names.py undo /path/to/names.log`, which only says what it would do, and then the same with `--really`. The catalog is still the old one |
| 6 or 7 | Quit chidori. On the Mac: `just clean-names back "$catalog" ~/"Clean names/run-1"`. Then `undo` on the NAS as above. Open chidori only after both |

What you did in chidori after step 6 is only in the other catalog then, in `Chidori with clean names run-1`. Nothing is deleted.

`undo` leaves out what can't go back, such as when something else has the old name by now, and says so. Change that, and start it again. If something has to keep its new name, do `look`, `apply` and the check again with this log, and put that copy in place.

After `undo`, the log can't be used for renaming anymore. Begin again with step 1.

## When something stops

- **A command on the NAS was interrupted:** start the same one again. The log knows how far it was.
- **It says that something isn't as expected:** someone else has changed a file at that moment. Look at the names that it tells, then start the same command again, or `undo`.
- **The check says FAILED:** don't put the copy in place. `check.txt` in the folder of the run says why. The catalog is still the old one, so `undo` on the NAS brings back everything.
- **The catalog was changed since:** chidori was opened. Take back the names on the NAS, and begin again.
- **`place` or `back` was interrupted:** start the same command again, as [after the takeover](../LightCraftTakeover/README.md#if-place-or-back-was-interrupted).

## Tests

`just test --filter CleanNamesTests` runs all of them with made-up files. macOS's disk refuses some names that a NAS can have, so those are tested in memory here. On Linux, `python3 test_clean_names.py` in this folder tests them on the disk too. Docker is enough for that:

```sh
docker run --rm --network none -v "$PWD/Tools/CleanNames:/tools:ro" -w /tools python:3-slim python3 -B test_clean_names.py
```

Once all is done, delete this folder with its tests, both recipes in the Justfile, its targets in `Package.swift`, and its line in `docs/ARCHITECTURE.md`. It uses parts of `Tools/LightCraftTakeover`, so that one can't be deleted before.
