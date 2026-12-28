#!/usr/bin/env python3
"""Checks in a second way what clean names have changed, on the NAS and in the copy of the catalog (#970).

usage: check.py FOLDER_OF_THE_RUN            check it after `just clean-names apply`
       check.py --planned FOLDER_OF_THE_RUN  what `just clean-names prepare` calls before anything is renamed

It shares no code with the program that made the copy, and doesn't read what that one has worked out. From the two
lists and the log of the NAS and the catalog from before, it finds out itself which item each file is, and which
names have to be another one now. Everything else has to be as before. It changes none of these files, and writes
only `check.txt` and `check.json` into the run's folder. It doesn't need the NAS.

With --planned, it does the same as if everything in the list for the NAS had its new name already, and writes nothing.
Which item a file is depends only on the list and the catalog from before. So what isn't sure is known before the NAS
is touched, and not only when everything there would have to be taken back.
"""
import collections
import hashlib
import json
import pathlib
import re
import sqlite3
import sys
import unicodedata

FILES = ("before.sqlite", "after.sqlite", "taken.sqlite", "listing.jsonl", "renames.jsonl", "renames.log", "listing-after.jsonl")
# What new names may change. Everything else has to stay as it was, to the last column.
NAME_COLUMNS = {"media_items": ("display_name", "canonical_name"), "folders": ("display_name", "display_path", "canonical_key")}
# What the share can't have in a name, and what it can show instead.
SPECIAL = re.compile('["*:<>?\\\\|\x01-\x1f\uf000-\uf0ff]')
# chidori never shows these, nor what begins with a dot.
HIDDEN = {"@eadir", "#recycle", "thumbs.db", "lost+found"}


def raw(value):
    return bytes.fromhex(value["hex"]) if isinstance(value, dict) else value.encode("utf-8")


def decoded(name):
    try:
        return name.decode("utf-8")
    except UnicodeDecodeError:
        return None


def join(folder, name):
    return folder + b"/" + name if folder else name


def visible(value):
    value = value.decode("utf-8", "replace") if isinstance(value, bytes) else str(value)
    return "".join(f"\\u{{{ord(c):X}}}" if unicodedata.category(c) in ("Cc", "Cf", "Zl", "Zp") else c for c in value)


def canonical(name):
    """How chidori compares names: without regard to case and to how accents are stored."""
    return unicodedata.normalize("NFC", unicodedata.normalize("NFC", name).casefold())


def masked(name):
    return SPECIAL.sub("\uf000", name)


def key(name):
    return None if name is None else canonical(masked(name))


def is_hidden(name):
    name = name.decode("utf-8", "replace")
    return name.startswith(".") or canonical(name) in HIDDEN


def has_made_up_name(name):
    """Whether the share may show a made-up name such as `ABCDE~1.JPG` for this one. The rule for single characters is `Before.shown`."""
    name = decoded(name)
    if not name or name[-1] == ".":
        return True
    # A space of any kind at an end, or what is no character at all.
    if any(ord(c) < 33 or c.isspace() for c in (name[0], name[-1])) or "\x7f" in name:
        return True
    # Windows has devices with these names, and Samba refuses them for its sake.
    device = name.partition(".")[0].lower()
    return device in ("con", "prn", "aux", "nul") or (len(device) == 4 and device[:3] in ("com", "lpt") and device[3] in "0123456789")


def stamp(entry):
    """Size and second. chidori rounds to milliseconds first."""
    return entry["size"], (entry["time"] + 500_000) // 1_000_000 // 1000


def alone(values):
    """Those that are there once."""
    return {value for value, count in collections.Counter(values).items() if count == 1 and value is not None}


def read_lines(path, kind):
    lines = [json.loads(line) for line in path.read_bytes().split(b"\n") if line]
    if not lines or lines[0].get("format") != kind:
        raise ValueError(f"{path.name} isn't a “{kind}”")
    return lines


class Unsure(Exception):
    """Nobody can say which item this file is, so it should have kept its name."""


class Before:
    """The catalog from before beside the first list of the NAS."""

    def __init__(self, db, folders):
        self.db, self.listed = db, folders
        self.root, = db.execute("SELECT id FROM before.folders WHERE parent_id IS NULL").fetchone()
        self.children, self.items_of, self.folder_ids = collections.defaultdict(list), {}, {b"": self.root}
        self.shown_as = None
        for number, parent, name in db.execute("SELECT id, parent_id, display_name FROM before.folders WHERE NOT is_missing AND parent_id IS NOT NULL"):
            self.children[parent].append((number, name))

    def entries(self, path, kind):
        return [entry for entry in self.listed.get(path) or () if entry["kind"] == kind]

    def items(self, folder):
        if folder not in self.items_of:
            self.items_of[folder] = [
                dict(zip(("id", "name", "stamp", "ms", "hash"), (number, name, (size, time // 1000), time, digest and digest.hex())))
                for number, name, size, time, digest in self.db.execute(
                    "SELECT id, display_name, file_size, modified_at, quick_hash FROM before.media_items WHERE folder_id = ? AND NOT is_missing", (folder,))]
        return self.items_of[folder]

    def folder(self, path):
        """The number of a folder in the catalog. None if chidori doesn't know it."""
        if path not in self.folder_ids:
            parent, _, name = path.rpartition(b"/")
            above = self.folder(parent)
            self.folder_ids[path] = None if above is None else self.find_folder(above, parent, name)
        return self.folder_ids[path]

    def find_folder(self, above, parent, name):
        children, there = self.children[above], [raw(entry["name"]) for entry in self.entries(parent, "folder")]
        if name not in there:
            raise Unsure()
        keys = alone(key(decoded(one)) for one in there) & alone(key(child) for _, child in children)
        if key(decoded(name)) in keys:
            return next(number for number, child in children if key(child) == key(decoded(name)))
        left = [number for number, child in children if key(child) not in keys]
        fitting = [number for number in left if self.has_all_of(join(parent, name), number)]
        rivals = [one for one in there if key(decoded(one)) not in keys and one != name]
        if len(fitting) == 1 and not any(self.has_all_of(join(parent, one), fitting[0]) for one in rivals):
            return fitting[0]
        if left:
            raise Unsure()
        return None

    def has_all_of(self, path, number):
        """Whether what chidori knows in a folder is all in that one."""
        wanted = collections.Counter(item["stamp"] for item in self.items(number))
        names = {key(name) for _, name in self.children[number] if "~" not in name}
        return bool(wanted or names) and not wanted - collections.Counter(map(stamp, self.entries(path, "file"))) and (
            names <= {key(decoded(raw(entry["name"]))) for entry in self.entries(path, "folder")})

    def item(self, path, name):
        """The number of a file in the catalog. None if chidori doesn't know it."""
        folder = self.folder(path)
        if folder is None:
            return None
        items, files = self.items(folder), self.entries(path, "file")
        file = next((entry for entry in files if raw(entry["name"]) == name), None)
        if file is None:
            raise Unsure()

        def file_key(entry):
            return key(decoded(raw(entry["name"])))

        keys = alone(map(file_key, files)) & alone(key(item["name"]) for item in items)
        if file_key(file) in keys:
            item, = (item for item in items if key(item["name"]) == file_key(file))
            if item["stamp"] != stamp(file) or not self.can_be(file, item):
                raise Unsure()
            return item["id"]
        items = [item for item in items if key(item["name"]) not in keys]
        if not items:
            return None
        files = [entry for entry in files if file_key(entry) not in keys and stamp(entry) == stamp(file)]
        same = [item for item in items if item["stamp"] == stamp(file)]
        times = {(entry["time"] + 500_000) // 1_000_000: entry for entry in files}
        if len(times) == len(files) == len(same) and set(times) == {item["ms"] for item in same}:
            found = {times[item["ms"]]["inode"]: item for item in same}
            if all(self.can_be(entry, found[entry["inode"]]) for entry in files):
                return found[file["inode"]]["id"]
        hashes = alone(entry.get("hash") for entry in files) & alone(item["hash"] for item in same)
        if file.get("hash") in hashes:
            return next(item["id"] for item in same if item["hash"] == file["hash"])
        files = [entry for entry in files if entry.get("hash") not in hashes]
        same = [item for item in same if item["hash"] not in hashes]
        if len(files) == len(same) == 1 and self.can_be(file, same[0]):
            return same[0]["id"]
        raise Unsure()

    @staticmethod
    def can_be(entry, item):
        return entry.get("hash") is None or item["hash"] is None or entry["hash"] == item["hash"]

    def shown(self, name):
        """What the share shows for a new name. The names that were found by their names say which other characters it uses."""
        if self.shown_as is None:
            self.shown_as = collections.defaultdict(set)
            for path in self.listed:
                try:
                    number = self.folder(path)
                except Unsure:
                    continue
                if number is not None:
                    self.learn(self.entries(path, "folder"), [{"name": name} for _, name in self.children[number]])
                    self.learn(self.entries(path, "file"), self.items(number))

        def replaced(match):
            found = self.shown_as[match[0]]
            if len(found) != 1:
                raise Unsure()
            return min(found)

        return SPECIAL.sub(replaced, name)

    def learn(self, there, known):
        names, items = [decoded(raw(entry["name"])) for entry in there], {key(item["name"]): item for item in known}
        both = alone(map(key, names)) & alone(key(item["name"]) for item in known)
        for entry, name in zip(there, names):
            if key(name) in both and items[key(name)].get("stamp") in (None, stamp(entry)):
                for character, instead in zip(SPECIAL.findall(name), SPECIAL.findall(items[key(name)]["name"])):
                    self.shown_as[character].add(instead)


class Check:
    def __init__(self, run):
        self.run, self.results = run, []
        self.db = sqlite3.connect("", uri=True)
        for name in ("before", "after"):
            # Without a trace: SQLite makes no other files beside it.
            self.db.execute(f"ATTACH ? AS {name}", ((run / f"{name}.sqlite").absolute().as_uri() + "?mode=ro&immutable=1",))

    def add(self, title, problems, notes=()):
        self.results.append({"title": title, "problems": list(problems), "notes": list(notes)})

    def rows(self, sql, *arguments):
        return self.db.execute(sql, arguments).fetchall()

    # The NAS

    def read(self):
        problems = []
        first, after = (read_lines(self.run / name, "clean names listing 1") for name in ("listing.jsonl", "listing-after.jsonl"))
        renames, log = read_lines(self.run / "renames.jsonl", "clean names renames 1"), read_lines(self.run / "renames.log", "clean names log 1")
        for name, lines in (("listing.jsonl", first), ("listing-after.jsonl", after), ("renames.jsonl", renames)):
            if lines[-1] != {"end": len(lines) - 2}:
                problems.append(f"{name} isn't complete")
        if log[-1].get("state") not in ("all renamed", "all undone"):
            problems.append("the log isn't complete")
        if log[0]["renames"] != checksum(self.run / "renames.jsonl") or log[0]["run"] != renames[0]["run"]:
            problems.append("the log is about another list")
        if len({json.dumps(lines[0]["root"]) for lines in (first, after, renames, log)}) != 1:
            problems.append("the files are about different folders on the NAS")
        states, noted = {}, {}
        for line in log[1:]:
            if "n" in line:
                states[line["n"]] = line["state"]
                if line["state"] == "renaming":
                    noted[line["n"]] = {name: line[name] for name in ("n", "folder", "in", "old", "new", "size", "time", "inode")}
        planned = {line["n"]: line for line in renames[1:-1]}
        self.renamed = [entry for number, entry in sorted(noted.items()) if states[number] == "renamed"]
        problems += [f"{visible(raw(entry['old']))} was renamed in another way than planned" for entry in self.renamed if planned.get(entry["n"]) != entry]
        self.listed = {raw(line["in"]): line.get("entries") for line in first if "in" in line}
        self.now = {raw(line["in"]): line.get("entries") for line in after if "in" in line}
        self.add("The files of this run belong together and are complete", problems)

    def read_planned(self):
        """As if everything in the list for the NAS had its new name already."""
        listing, renames = read_lines(self.run / "listing.jsonl", "clean names listing 1"), read_lines(self.run / "renames.jsonl", "clean names renames 1")
        self.add("The files of this run are complete", [
            f"{name} isn't complete" for name, lines in (("listing.jsonl", listing), ("renames.jsonl", renames)) if lines[-1] != {"end": len(lines) - 2}])
        self.renamed = renames[1:-1]
        self.listed = {raw(line["in"]): line.get("entries") for line in listing if "in" in line}
        new = {(raw(entry["in"]), raw(entry["old"])): entry["new"] for entry in self.renamed}
        self.now = {path: [dict(entry, name=new.get((path, raw(entry["name"])), entry["name"])) for entry in entries or ()]
                    for path, entries in self.listed.items()}

    def check_nas(self):
        new_names = {(raw(entry["in"]), raw(entry["old"])): entry for entry in self.renamed}
        problems, notes = [], []
        for path, name in new_names:
            if not any(raw(entry["name"]) == name for entry in self.listed.get(path) or ()):
                problems.append(f"{visible(join(path, name))} was renamed, but wasn't in the first list")
        for path, entries in self.listed.items():
            there = {raw(entry["name"]): entry for entry in self.now.get(path) or ()}
            for entry in entries or ():
                name = raw(entry["name"])
                renamed = new_names.get((path, name))
                found = there.pop(raw(renamed["new"]) if renamed else name, None)
                if found is None or found["kind"] != entry["kind"]:
                    problems.append(f"{visible(join(path, name))} isn't there anymore" + (" with its new name" if renamed else ""))
                elif renamed and found["inode"] != entry["inode"]:
                    problems.append(f"{visible(join(path, name))} isn't the file that has its new name")
                elif renamed and entry["kind"] == "file" and stamp(found) != stamp(entry):
                    notes.append(f"{visible(join(path, name))} was changed by somebody meanwhile")
            for name, entry in there.items():
                renamed = new_names.get((path, name))
                # Its old name may lead to a file that somebody has made since. But not to the renamed one itself.
                if renamed and renamed["inode"] == entry["inode"]:
                    problems.append(f"{visible(join(path, name))} still has its old name too")
                else:
                    notes.append(f"{visible(join(path, name))} is new there")
        self.add("On the NAS, each file and folder has the name that it should have, and nothing is lost", problems, notes)

    # The catalog

    def check_file(self):
        problems = [f"after.sqlite is damaged: {text}" for text, in self.rows("PRAGMA after.integrity_check(5)") if text != "ok"]
        problems += [f"after.sqlite has a link to nothing: {row}" for row in self.rows("PRAGMA after.foreign_key_check")[:5]]
        for pragma in ("user_version", "application_id"):
            if self.rows(f"PRAGMA before.{pragma}") != self.rows(f"PRAGMA after.{pragma}"):
                problems.append(f"it has another {pragma}")
        schema = "SELECT type, name, tbl_name, sql FROM {}.sqlite_master ORDER BY type, name"
        if self.rows(schema.format("before")) != self.rows(schema.format("after")):
            problems.append("its tables are other ones")
        self.add("The new catalog is whole and has the same tables", problems)

    def check_rest(self):
        """Everything but names, to the last column."""
        problems = []
        for table, in self.rows("SELECT name FROM before.sqlite_master WHERE type = 'table'"):
            columns = [row[1] for row in self.rows(f'PRAGMA before.table_info("{table}")') if row[1] not in NAME_COLUMNS.get(table, ())]
            counts = [self.rows(f'SELECT count(*) FROM {name}."{table}"')[0][0] for name in ("before", "after")]
            if counts[0] != counts[1]:
                problems.append(f"{table} has {counts[1]} rows instead of {counts[0]}")
            if table in NAME_COLUMNS:
                one, other = (", ".join(f'{name}."{column}"' for column in columns) for name in "ba")
                same, = self.rows(f"SELECT count(*) FROM before.{table} b JOIN after.{table} a ON a.id = b.id WHERE ({one}) IS ({other})")[0]
                different = counts[0] - same
            else:
                listed = ", ".join(f'"{column}"' for column in columns)
                different = max(self.rows(f'SELECT count(*) FROM (SELECT {listed} FROM {one}."{table}" EXCEPT SELECT {listed} FROM {other}."{table}")')[0][0]
                                for one, other in (("before", "after"), ("after", "before")))
            if different:
                problems.append(f"{different} rows of {table} are different in more than their names")
        self.add("Nothing but names has changed: the same photos, folders, labels, ratings, keywords, dates and fingerprints", problems)

    def check_names(self):
        before, expected, problems = Before(self.db, self.listed), {"media_items": {}, "folders": {}}, []
        self.unknown = 0
        for entry in self.renamed:
            path, name = raw(entry["in"]), raw(entry["old"])
            try:
                number = before.folder(join(path, name)) if entry["folder"] else before.item(path, name)
            except Unsure:
                problems.append(f"{visible(join(path, name))} was renamed, but nobody can say for sure what chidori calls it")
                continue
            if is_hidden(raw(entry["new"])) and not is_hidden(name):
                problems.append(f"{visible(join(path, name))} was renamed to {visible(raw(entry['new']))}, which chidori never shows")
            if has_made_up_name(raw(entry["new"])):
                problems.append(f"{visible(join(path, name))} was renamed to {visible(raw(entry['new']))}, but the share would show a made-up name for that")
            if number is None:
                self.unknown += 1
                continue
            try:
                expected["folders" if entry["folder"] else "media_items"][number] = before.shown(raw(entry["new"]).decode())
            except Unsure:
                problems.append(f"{visible(join(path, name))} was renamed, but nobody can say for sure how the share shows {visible(raw(entry['new']))}")
        for table, wanted in expected.items():
            changed = {number: (old, new, compared) for number, old, new, compared in self.rows(f"""
                SELECT b.id, b.display_name, a.display_name, {"a.canonical_name" if table == "media_items" else "NULL"}
                FROM before.{table} b JOIN after.{table} a ON a.id = b.id
                WHERE b.display_name IS NOT a.display_name {"OR b.canonical_name IS NOT a.canonical_name" if table == "media_items" else ""}""")}
            for number, (old, new, compared) in changed.items():
                if number not in wanted:
                    problems.append(f"{visible(old)} is called {visible(new)} now, but wasn't renamed on the NAS")
                elif new != wanted[number]:
                    problems.append(f"{visible(old)} is called {visible(new)} now, but {visible(wanted[number])} on the NAS")
                elif compared is not None and compared != canonical(new):
                    problems.append(f"{visible(new)} would be sorted and found by another name")
            for number in wanted.keys() - changed.keys():
                name, = self.rows(f"SELECT display_name FROM after.{table} WHERE id = ?", number)[0]
                # The share can have shown the new name already.
                if name != wanted[number]:
                    problems.append(f"{visible(name)} still has its old name")
        self.counts = len(expected["media_items"]), len(expected["folders"])
        self.add("Each new name in the catalog is in the log, and each one in the log is in the catalog", problems)

    def check_paths(self):
        """The path of each folder has to be made of the names of those that it is in."""
        problems = []
        columns = "SELECT id, parent_id, display_name, display_path, canonical_key FROM"
        before, after = ({number: rest for number, *rest in self.rows(f"{columns} {name}.folders")} for name in ("before", "after"))
        for number, (parent, name, path, compared) in after.items():
            if parent is not None and path != f"{after[parent][2]}/{name}":
                problems.append(f"{visible(path)} isn't the path of the folder {visible(name)}")
            _, _, old_path, old_key = before.get(number, (None, None, None, None))
            if compared != (old_key if path == old_path else "/".join(map(canonical, path.split("/")))):
                problems.append(f"{visible(path)} would be found by another path")
        self.add("The paths of all folders fit their names", problems)

    def all(self):
        self.check_nas()
        self.check_file()
        self.check_rest()
        self.check_names()
        self.check_paths()
        return not any(result["problems"] for result in self.results)


def checksum(file):
    digest = hashlib.sha256()
    with file.open("rb") as data:
        while part := data.read(1 << 22):
            digest.update(part)
    return digest.hexdigest()


def text_of(check, passed):
    lines = ["PASSED. The copy may be put in place." if passed else "FAILED. The copy must not be put in place."]
    if passed:
        lines.append(f"{len(check.renamed)} names on the NAS: {check.counts[0]} photos and videos and {check.counts[1]} folders of chidori, and "
                     f"{check.unknown} that it doesn't know.")
    for result in check.results:
        lines.append(f"{'FAILED' if result['problems'] else 'ok'}: {result['title']}")
        for name in ("problems", "notes"):
            lines += [f"    {'' if name == 'problems' else 'only a note: '}{entry}" for entry in result[name][:10]]
            if len(result[name]) > 10:
                lines.append(f"    … and {len(result[name]) - 10} more, all in check.json")
    return "\n".join(lines) + "\n"


def main():
    arguments = sys.argv[1:]
    is_planned = arguments[:1] == ["--planned"]
    if len(arguments) != 1 + is_planned or arguments[-1].startswith("-"):
        print(__doc__)
        return 2
    run = pathlib.Path(arguments[-1])
    if not run.is_absolute():
        # `just` would look for it in the repository.
        print(f"Nothing was checked: “{run}” isn't a whole path. Write one that begins with a slash or with ~/.")
        return 2
    if is_planned:
        check = Check(run)
        check.read_planned()
        passed = check.all()
        for result in check.results:
            for problem in result["problems"]:
                print(problem)
        return 0 if passed else 1
    needed = [name for name in FILES if not (run / name).is_file()]
    if needed:
        print(f"Nothing was checked: {', '.join(needed)} isn't in {run}. Name the folder that prepare has printed, after `just clean-names apply`.")
        return 2
    # First, so that an answer from before never counts for other files.
    answer = run / "check.json"
    answer.unlink(missing_ok=True)
    files = {name: checksum(run / name) for name in FILES}
    check = Check(run)
    check.read()
    passed = check.all()
    text = text_of(check, passed)
    (run / "check.txt").write_text(text, "utf-8")
    answer.write_text(json.dumps({"passed": passed, "files": files, "checks": check.results}, ensure_ascii=False, indent=1), "utf-8")
    print(text, end="")
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
