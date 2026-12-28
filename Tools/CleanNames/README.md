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
- **What others write meanwhile stays.** The file system has a number for each file, which it keeps with any name. Right before and after each step, this number says whether a name still leads to the file that was listed. If not, the name belongs to somebody else and is left alone. Only a file that is put in its place between that look and the next instruction would be renamed instead.
- **Each step is noted before it happens,** and is on the disk first. After an interruption, the same command goes on, and `undo` takes back whatever was done.
- **Only what is sure gets a new name.** The share shows some files by made-up names, such as `ABCDE~1.JPG`. Which one that is, size and time to the second say. If several files in a folder have the same, their contents decide. A folder is known by what is in it. Whatever isn't one to one keeps its name and is in the report with the reason. So does a file that chidori doesn't seem to know, if it has a made-up name for another one there.
- **Thumbnails are made again** when they are shown, for each photo with a new path, also in renamed folders. The path is a part of their keys, with the size and the time. The old ones go when the cache needs space. The report has the number.

## Before

1. Finish the takeover from LightCraft first. It finds photos by their paths in LightCraft, which has the old names from then on. LightCraft itself won't find the renamed files either.
2. Let chidori check the folders for changes, so that it knows them as they are.
3. Let nothing else write to these folders until the end, such as a sync or a download.
4. In chidori, choose Back Up Now, wait until it is done, and quit chidori. **Don't open it again until the new catalog is in place.** With the old one, it would take each renamed file for a missing and a new one.

### The folders

Everything about one attempt is in one folder on the Mac, and its files for the NAS in one there. Take new, empty ones for each attempt, such as `trial` and later `real`, and don't rename them afterwards: the name is also in those of the catalogs that are moved aside, so that attempts are told apart. The one on the Mac has to be outside of this repository, because the files have names of your photos in them, and not the one of the takeover. The one on the NAS has to be outside of the photo library.

All commands name whole paths. `just` starts programs in the repository, and would look for `listing.jsonl` there. So set these in each new window:

```sh
# On the Mac, in Terminal, in this repository
names=~/CleanNames/trial
nas=<user>@<server>:/path/to/clean-names/trial
catalog=~/Library/"Application Support"/Chidori/catalog.sqlite
```

```sh
# On the NAS
names=/path/to/clean-names/trial
library=/path/to/library
```

`library` is chidori's root folder, as the NAS calls it. Make both folders with `mkdir -p "$names"`.

| File | From | Is needed on |
|---|---|---|
| `clean_names.py` | This folder | The NAS |
| `plan.json` | You | The NAS |
| `listing.jsonl` | `list`, on the NAS | Both |
| `renames.jsonl` in the folder of the run | `prepare`, on the Mac | The NAS |
| `names.log` | `rename`, on the NAS | Both |
| `listing-after.jsonl` | `look`, on the NAS | The Mac |

The steps say when to copy which one, with `scp`. Any other way is fine too, such as Finder, if the Mac can see that folder on the NAS. Nothing takes half a file for a whole one.

### The plan

`plan.json` has the names that you want, however you make it. It is a JSON list with one list for each file or folder:

```json
[
  [1, "/path/to/library/Trips", "Rome  2019", "Rome 2019"],
  [0, "/path/to/library/Trips/Rome  2019", "12:30 .jpg", "12-30.jpg"],
  [0, "/path/to/library/Trips", {"hex": "636166e92e6a7067"}, "café.jpg"]
]
```

1. `1` for a folder, `0` for a file.
2. The folder that it is in, as a whole path on the NAS. It has the **old** names, also of folders that get a new one in the same plan, as in the second line.
3. The old name, exactly as it is on the NAS. A name or path that is no valid UTF-8 is `{"hex": "…"}` with its bytes.
4. The new name.

Anything after that is ignored, such as a reason. The order doesn't matter. The file is UTF-8 and has the names as they are stored: an accent can be a character of its own. Make it right before, from the names that are there now. What can't be done only stays as it is, and the report says why: a new name that is taken, that the share can't show or shows by a made-up name, such as `con.jpg`, that two would get, or that chidori hides, such as one with a dot at the start.

## The steps

Those on the NAS need a session that goes on without the connection, such as `tmux`, and a user who may rename files there.

1. **List.** Copy the program and the plan to the NAS:

   ```sh
   # On the Mac
   scp "$PWD/Tools/CleanNames/clean_names.py" "$names/plan.json" "$nas/"
   ```

   This only reads:

   ```sh
   # On the NAS
   nice python3 "$names/clean_names.py" list "$names/plan.json" "$library" "$names/listing.jsonl"
   ```

2. **Prepare,** with that list. It works on a copy of the catalog, and also tries the new names there.

   ```sh
   # On the Mac
   scp "$nas/listing.jsonl" "$names/"
   just clean-names prepare "$catalog" "$names/listing.jsonl" "$names"
   ```

   It prints the folder of this run. Set this too, and also in each new window from now on:

   ```sh
   # On the Mac
   run=<the folder that prepare has printed>
   ```

   Read `report.txt` in that folder: which names stay and why, and which smart collections would find other photos, because they look for a text in the path. Change those afterwards in chidori, or take the entries out of the plan and begin again.

   The second check looks at all of it here already, as if everything were renamed. If it comes to another result, there is no run, and `disagreement.txt` has the names. Take them out of the plan and begin again.

3. **Rename.** Copy the list of the run to the NAS:

   ```sh
   # On the Mac
   scp "$run/renames.jsonl" "$nas/"
   ```

   The first command only says what it would do:

   ```sh
   # On the NAS
   python3 "$names/clean_names.py" rename "$names/renames.jsonl" "$names/names.log"
   python3 "$names/clean_names.py" rename "$names/renames.jsonl" "$names/names.log" --really
   ```

   What can't be renamed, it leaves as it is, says why, and goes on.

4. **Look again.** This only reads.

   ```sh
   # On the NAS
   nice python3 "$names/clean_names.py" look "$names/names.log" "$names/listing.jsonl" "$names/listing-after.jsonl"
   ```

5. **Apply,** with the log and the new list, and let the run be checked. It has to say PASSED.

   ```sh
   # On the Mac
   scp "$nas/names.log" "$nas/listing-after.jsonl" "$names/"
   just clean-names apply "$run" "$names/names.log" "$names/listing-after.jsonl"
   just clean-names-check "$run"
   ```

6. **Put it in place.** Name the folder with chidori's backups, which Settings shows.

   ```sh
   # On the Mac
   just clean-names place "$catalog" "$run" --backups "/Volumes/<share>/<backup folder>"
   ```

   It refuses if the newest backup is older than a day, or if the NAS can't be reached. **Don't open chidori then to make another one:** that changes the catalog, and this run would be useless. Look at that folder yourself. If the newest backup there is the one from before step 1, write `--without-backup` instead of `--backups` and the folder.

   The folder `Chidori` in `Application Support` is now called `Chidori before clean names trial run-1`, with the names of your folder and run, and a new one has the new catalog.

7. **Open chidori,** look at some of the renamed photos, and choose Check for Changes. It should find nothing new and nothing missing, but for what others have written since. A file whose ending only counts now, such as `x.jpg` that had a space at the end, isn't shown as a photo until this check has read it.

Keep both folders and `Chidori before clean names trial run-1` until you are sure. chidori's backups from before have the old names.

## Try it in a validation folder first

All steps with a few files, on the real NAS and the real catalog:

1. On the NAS, make a folder in the library, such as `validation`, and copy some of the files and one or two folders that need new names into it, with their times (`cp -a`). Take some of each kind: with `:`, `?` and `"`, with spaces, with bytes that are no text, and two with the same size and time.
2. In chidori, index this folder, and give some of the photos a label and a keyword.
3. Make a plan with only the names in there, and do everything from "Before" on, with the whole library as `library`.
4. Then take it back, as below for step 6, and look at the folder in chidori again.
5. Delete the folder on the NAS, and let chidori check its folder for changes.

Interrupt `rename --really` once with Control-C, and start it again.

## Going back

```sh
# On the NAS. The first command only says what it would do
python3 "$names/clean_names.py" undo "$names/names.log"
python3 "$names/clean_names.py" undo "$names/names.log" --really
```

```sh
# On the Mac, after step 6
just clean-names back "$catalog" "$run"
```

| After step | Do |
|---|---|
| 1 or 2 | Nothing: nothing was changed. You can open chidori, and begin again later |
| 3, 4 or 5, also when interrupted | `undo` on the NAS. The catalog is still the old one |
| 6 or 7 | Quit chidori. `back` on the Mac, then `undo` on the NAS. Open chidori only after both |

What you did in chidori after step 6 is only in the other catalog then, in `Chidori with clean names trial run-1`. Nothing is deleted.

**After step 6, don't use `just take-over back` anymore.** It doesn't know about the new names, and would put a catalog with the old ones in place, which finds none of the renamed photos. If you have to, go back here first, with `back` and `undo`.

`undo` leaves out what can't go back, such as when something else has the old name by now, does all the rest, and says so. Change that, and start it again. A file that has both names then counts as one with its old name, in the catalog too. If something has to keep its new name, do `look`, `apply` and the check again with this log, and put that copy in place. `look` needs a new file then, such as `listing-after-2.jsonl`.

After `undo`, the log can't be used for renaming anymore. Begin again, with new folders.

## When something stops

- **A command on the NAS was interrupted:** start the same one again. The log knows how far it was.
- **Some weren't renamed:** `rename` says why, and `report-after.txt` has the list. They keep their names in the catalog too, so you can go on. Only if it says that the system couldn't confirm one, the disk had an error right after that rename: `rename` tried it twice, and the check fails if the file has its new name. Then `undo` brings back everything. If somebody else has replaced a file at that moment, look at both names.
- **The check says FAILED:** don't put the copy in place. `check.txt` in the folder of the run says why. The catalog is still the old one, so `undo` on the NAS brings back everything.
- **The catalog was changed since:** chidori was opened. Take back the names on the NAS, and begin again.
- **`place` or `back` was interrupted:** start the same command again, as [after the takeover](../LightCraftTakeover/README.md#if-place-or-back-was-interrupted).

## Tests

`just test --filter CleanNamesTests` runs all of them with made-up files. macOS's disk refuses some names that a NAS can have, so those are tested in memory here. On Linux, `python3 test_clean_names.py` in this folder tests them on the disk too. Docker is enough for that:

```sh
docker run --rm --network none -v "$PWD/Tools/CleanNames:/tools:ro" -w /tools python:3-slim python3 -B test_clean_names.py
```

Once all is done, delete this folder with its tests, both recipes in the Justfile, its targets in `Package.swift`, and its line in `docs/ARCHITECTURE.md`. It uses parts of `Tools/LightCraftTakeover`, so that one can't be deleted before.
