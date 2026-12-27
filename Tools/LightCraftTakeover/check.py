#!/usr/bin/env python3
"""Checks what a run of the takeover from LightCraft has done, in a second way (#470).

usage: check.py FOLDER_OF_THE_RUN

It shares no code with the takeover: it reads LightCraft's files itself, finds the photos in the
catalog itself, and compares the catalog from before with the one from after. It changes neither of
them, and writes only `check.txt` and `check.json` into the run's folder.

What it takes from the run's own report, because nobody else knows it: which keywords were left out,
which photos were moved, and how the smart collections compare with LightCraft. Moved photos are
checked for name and size again.
"""
import hashlib
import json
import pathlib
import sqlite3
import sys
import unicodedata
import zlib
from datetime import datetime, timezone

# What the takeover may change. Everything else has to stay as it was, to the last column.
CHANGED_COLUMNS = {"media_items": {"color_label", "rating", "date_added"}, "folders": {"color_label"}}
CHANGED_TABLES = {
    "keywords", "media_item_keywords", "smart_collections", "smart_collection_uses", "collection_folders", "label_names",
    "sqlite_sequence",
}


def canonical(text):
    """How chidori compares names: without regard to case and to how accents are stored."""
    return unicodedata.normalize("NFC", unicodedata.normalize("NFC", text).casefold())


def levels(keyword):
    return tuple(level.strip() for level in keyword.split("|") if level.strip())


def folder_key(path):
    names = []
    for name in path.replace("\\", "/").split("/"):
        if name == "..":
            names = names[:-1]
        elif name not in ("", "."):
            names.append(name)
    return ("//" if path.replace("\\", "/").startswith("//") else "/") + "/".join(names)


class Library:
    """LightCraft's files as LightCraft reads them: the snapshot with its segments, then the log."""

    def __init__(self, folder):
        self.folder = folder
        snapshot = json.loads((folder / "catalog.snap").read_text("utf-8"))
        catalog = snapshot["catalog"]
        self.segments = snapshot["segments"]
        self.keywords = {tuple(k.lower() for k in levels(k["path"])): levels(k["path"])
                         for k in catalog.get("keyword_list", {}).values()}
        self.label_names = dict(catalog.get("label_names", {}))
        self.folder_labels = {folder_key(path): record.get("label") for path, record in catalog.get("folder_records", {}).items()}
        self.edits = {}
        log = folder / "catalog.log"
        if log.exists():
            with log.open(encoding="utf-8", newline="\n") as lines:
                for line in lines:
                    if line.strip():
                        entry = json.loads(line)
                        if entry["seq"] > snapshot["seq"]:
                            self.apply(entry["op"])

    def apply(self, change):
        kind = change["op"]
        if kind == "batch":
            for inner in change["ops"]:
                self.apply(inner)
        elif kind == "addPhoto":
            self.edits.setdefault(change["photo"]["id"], []).append(change)
        elif kind == "setKeyword":
            path = levels(change["path"])
            self.keywords.pop(tuple(k.lower() for k in path), None)
            if change["info"] is not None:
                self.keywords[tuple(k.lower() for k in path)] = path
        elif kind == "setLabelName":
            self.label_names[change["label"]] = change["name"]
        elif kind == "setFolderRecord":
            self.folder_labels[folder_key(change["folder"])] = (change["record"] or {}).get("label")
        elif kind in ("removePhoto", "setLabel", "setFlag", "setMeta", "setLocal", "setFile", "relink", "setContent"):
            self.edits.setdefault(change["id"], []).append(change)

    @staticmethod
    def edited(photo, edits):
        for edit in edits:
            kind = edit["op"]
            if kind == "addPhoto":
                photo = dict(edit["photo"])
            elif kind == "removePhoto":
                photo = None
            elif kind == "setLabel":
                photo["label"] = edit["label"]
            elif kind == "setFlag":
                photo["flag"] = edit["flag"]
            elif kind == "setMeta":
                photo["meta"] = edit["meta"]
            elif kind == "setLocal":
                photo["local"] = edit["local"]
            elif kind in ("setFile", "relink"):
                photo["source"] = edit["source"]
            elif kind == "setContent":
                photo.update({name: edit[name] for name in ("width", "height", "file_size")})
        return photo

    def photos(self):
        left = dict(self.edits)
        for segment in self.segments:
            for number, photo in json.loads((self.folder / segment["name"]).read_bytes())["photos"].items():
                photo = self.edited(photo, left.pop(int(number), ()))
                if photo is not None:
                    yield photo
        for edits in left.values():
            photo = self.edited(None, edits)
            if photo is not None:
                yield photo


class Check:
    def __init__(self, run):
        self.run = run
        self.report = json.loads((run / "report.json").read_text("utf-8"))
        self.is_clean = self.report.get("removed") is not None
        self.results = []
        # Without a name, it is a file that SQLite removes at the end.
        self.db = sqlite3.connect("", uri=True)
        for name in ("before", "after"):
            # Without a trace: SQLite makes no other files beside it.
            self.db.execute(f"ATTACH ? AS {name}", (f"{(run / (name + '.sqlite')).resolve().as_uri()}?mode=ro&immutable=1",))
        self.db.execute("CREATE TEMP TABLE decided (item_id INTEGER PRIMARY KEY)")
        self.db.execute("CREATE TEMP TABLE decided_folders (folder_id INTEGER PRIMARY KEY)")
        earlier = run.parent / "taken.sqlite"
        self.is_first = self.is_clean or not earlier.exists()
        if not self.is_first:
            self.db.execute("ATTACH ? AS earlier", (f"{earlier.resolve().as_uri()}?mode=ro&immutable=1",))
            self.db.execute("INSERT INTO decided SELECT DISTINCT item_id FROM earlier.photos")
            self.db.execute("INSERT INTO decided_folders SELECT folder_id FROM earlier.labeled_folders")
        # What was there before. After a clean start, that is nothing.
        empty = " WHERE 0" if self.is_clean else ""
        self.db.executescript(f"""
            CREATE TEMP VIEW had_links AS SELECT item_id, keyword_id FROM before.media_item_keywords{empty};
            CREATE TEMP VIEW items AS SELECT a.id, a.kind, a.folder_id, a.display_name, a.color_label AS label, a.rating, a.date_added,
                {"NULL" if self.is_clean else "b.color_label"} AS had_label, {"0" if self.is_clean else "b.rating"} AS had_rating,
                b.date_added AS had_date FROM after.media_items a JOIN before.media_items b ON b.id = a.id;
            """)

    # What is said

    def add(self, title, problems, not_checked=()):
        """A list of problems, as text. An empty one is good."""
        self.results.append({"title": title, "problems": list(problems), "notChecked": list(not_checked)})

    def query(self, sql, *arguments):
        return self.db.execute(sql, arguments)

    def items(self, sql):
        """Asks for IDs of photos, and says which photos they are."""
        return [f"{path}/{name}" for path, name in self.query(f"""
            SELECT f.display_path, i.display_name FROM ({sql}) AS found
            JOIN after.media_items i ON i.id = found.id JOIN after.folders f ON f.id = i.folder_id ORDER BY i.id""")]

    # The catalog by itself

    def check_file(self):
        problems = [row[0] for row in self.query("PRAGMA after.integrity_check") if row[0] != "ok"]
        problems += [f"{row[0]} {row[1]} points to a {row[2]} that isn't there" for row in self.query("PRAGMA after.foreign_key_check")]
        self.add("The new catalog isn't damaged", problems)

    def check_rest(self):
        schema = "SELECT type, name, tbl_name, sql FROM {}.sqlite_schema"
        problems = [f"{row[0]} {row[1]} was changed" for one, other in (("before", "after"), ("after", "before"))
                    for row in self.query(f"{schema.format(one)} EXCEPT {schema.format(other)}")]
        tables = [row[0] for row in self.query("SELECT name FROM before.sqlite_schema WHERE type = 'table' ORDER BY name")]
        for table in [table for table in tables if table not in CHANGED_TABLES]:
            columns = [row[1] for row in self.query(f"PRAGMA before.table_info({table})")]
            same = [column for column in columns if column not in CHANGED_COLUMNS.get(table, ())]
            if "id" in columns:
                differs = " OR ".join(f"a.{column} IS NOT b.{column}" for column in same)
                rows = [row[0] for row in self.query(f"SELECT b.id FROM before.{table} b LEFT JOIN after.{table} a ON a.id = b.id WHERE {differs}")]
                rows += [row[0] for row in self.query(f"SELECT id FROM after.{table} WHERE id NOT IN (SELECT id FROM before.{table})")]
            else:
                names = ", ".join(same)
                rows = [row for one, other in (("before", "after"), ("after", "before"))
                        for row in self.query(f"SELECT {names} FROM {one}.{table} EXCEPT SELECT {names} FROM {other}.{table}")]
            problems += [f"{table} {row} was changed" for row in rows]
        self.add("Nothing else in the catalog was changed", problems)

    def check_lost(self):
        problems = []
        for table in ("keywords", "smart_collections", "collection_folders"):
            if self.is_clean:
                rows = self.query(f"SELECT id FROM after.{table} WHERE id IN (SELECT id FROM before.{table})")
                problems += [f"{table} {row[0]} is still there" for row in rows]
            else:
                rows = self.query(f"SELECT id FROM (SELECT * FROM before.{table} EXCEPT SELECT * FROM after.{table})")
                problems += [f"{table} {row[0]} was changed or is gone" for row in rows]
        problems += [f"the name of the {row[0]} label was changed" for row in self.query(
            "SELECT label FROM (SELECT * FROM before.label_names EXCEPT SELECT * FROM after.label_names)")]
        if not self.is_clean:
            problems += [f"the folder {row[0]} lost its label" for row in self.query("""
                SELECT b.display_path FROM before.folders b JOIN after.folders a ON a.id = b.id
                WHERE b.color_label IS NOT NULL AND a.color_label IS NOT b.color_label""")]
            problems += [f"{path} lost its label, rating or a keyword" for path in self.items("""
                SELECT id FROM items WHERE had_label IS NOT NULL AND label IS NOT had_label OR had_rating <> 0 AND rating <> had_rating
                UNION SELECT item_id FROM (SELECT * FROM had_links EXCEPT SELECT item_id, keyword_id FROM after.media_item_keywords)""")]
        self.add("What was removed is gone, and the names of the labels stayed" if self.is_clean
                 else "Everything that was added in chidori is still there", problems)

    # Against LightCraft

    def read_library(self):
        library = self.library = Library(self.run / "library")
        mounts = [tuple(canonical(name) for name in mount.split("/") if name) for mount in self.report["mountPoints"]]
        folders = {row[1]: row[0] for row in self.query("SELECT id, canonical_key FROM after.folders")}
        # Folders with a second name on the NAS, and the one that chidori uses.
        used_names = dict(self.query("SELECT canonical_key, display_name FROM after.folders WHERE other_name IS NOT NULL"))
        placed = {}

        def place(path):
            """The ID of the folder in chidori that has this path in LightCraft. If one on the way has two names, both
            programs have to use the same one."""
            if path not in placed:
                names = [name for name in path.split("/") if name]
                keys = tuple(map(canonical, names))
                mount = next((mount for mount in mounts if keys[:len(mount)] == mount), None)
                placed[path] = None
                if mount is not None:
                    keys = keys[len(mount):]
                    ways = ("/".join(keys[:count]) for count in range(1, len(keys) + 1))
                    if all(used_names.get(way, name) == name for way, name in zip(ways, names[len(mount):])):
                        placed[path] = folders.get("/".join(keys))
            return placed[path]

        self.place = place
        self.spellings, sets, photo_keywords = {}, {}, set()

        def keyword_set(photo):
            texts = tuple(sorted(set(filter(None, map(levels, photo.get("meta", {}).get("keywords", ()))))))
            if texts not in sets:
                sets[texts] = len(sets)
                photo_keywords.update(texts)
            return sets[texts]

        def rows():
            for photo in library.photos():
                path = photo["source"].get("path")
                if path is None:
                    continue
                folder, _, name = path.rpartition("/")
                imported = None
                if not photo.get("local"):
                    imported = int(datetime.fromisoformat(photo["imported"][:19]).replace(tzinfo=timezone.utc).timestamp()) * 1000
                yield (photo["id"] - (1 << 64) if photo["id"] >= 1 << 63 else photo["id"], place(folder), canonical(name),
                       min(photo.get("file_size", 0), (1 << 63) - 1), photo["width"], photo["height"], photo.get("label"),
                       photo.get("flag") == "reject", keyword_set(photo), photo.get("copy_of") is not None, imported,
                       zlib.crc32(path.encode()))

        self.db.execute("""CREATE TEMP TABLE photos (id INTEGER PRIMARY KEY, folder_id, name, size, width, height, label, rejected,
            keywords, is_copy, imported, path_check)""")
        self.db.executemany("INSERT INTO photos VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)", rows())
        for path in list(library.keywords.values()) + sorted(photo_keywords):
            for count in range(1, len(path) + 1):
                self.spellings.setdefault(tuple(map(canonical, path[:count])), set()).add(unicodedata.normalize("NFC", path[count - 1]))
        self.keyword_sets = sets

    def match(self):
        """Which photo of LightCraft is which one in chidori: the same path and size, and no other size in pixels."""
        fits = """(ifnull(i.width, 0) = 0 OR ifnull(i.height, 0) = 0 OR p.width = 0 OR p.height = 0
            OR (i.width = p.width AND i.height = p.height) OR (i.width = p.height AND i.height = p.width))"""
        at_path = """FROM photos p CROSS JOIN after.media_items i
            ON i.folder_id = p.folder_id AND i.canonical_name = p.name AND i.file_size = p.size AND p.size > 0"""
        # Nobody knows which of two missing photos it is, or of two names for one file.
        single = """NOT EXISTS (SELECT 1 FROM after.media_items o WHERE o.folder_id = p.folder_id AND o.canonical_name = p.name
            AND o.other_name IS NOT NULL)"""
        self.db.executescript(f"""
            CREATE TEMP TABLE matches (photo_id INTEGER, item_id INTEGER, PRIMARY KEY (item_id, photo_id)) WITHOUT ROWID;
            INSERT INTO matches SELECT p.id, i.id {at_path} WHERE i.is_missing = 0 AND {fits} AND {single};
            INSERT INTO matches SELECT p.id, min(i.id) {at_path}
                WHERE i.is_missing = 1 AND {fits} AND {single} AND NOT EXISTS (
                    SELECT 1 FROM after.media_items o WHERE o.folder_id = p.folder_id AND o.canonical_name = p.name
                        AND o.file_size = p.size AND o.is_missing = 0)
                GROUP BY p.id HAVING count(*) = 1;
            """)
        if not self.is_first:
            # A number of LightCraft that belongs to another file by now. The run takes nothing of it.
            self.query("""DELETE FROM matches WHERE photo_id IN (SELECT p.id FROM photos p JOIN earlier.photos e ON e.photo_id = p.id
                WHERE e.file_size <> p.size OR e.path_check <> p.path_check)""")
        problems = []
        if self.report["movedWereTaken"]:
            for moved in self.report["moved"]:
                photo_id = moved["photoID"] - (1 << 64) if moved["photoID"] >= 1 << 63 else moved["photoID"]
                if self.query("""SELECT 1 FROM photos p JOIN after.media_items i ON i.id = ? AND i.canonical_name = p.name AND i.file_size = p.size
                        WHERE p.id = ? AND p.id NOT IN (SELECT photo_id FROM matches)""", moved["itemID"], photo_id).fetchone():
                    self.query("INSERT INTO matches VALUES (?, ?)", photo_id, moved["itemID"])
                else:
                    problems.append(f"{moved['to']} was taken for a moved photo, but has another name or size, or the photo wasn't moved")
        count = self.query("SELECT count(DISTINCT item_id) FROM matches").fetchone()[0]
        if count == 0:
            problems.append("There is no photo that both programs have, so nothing could be compared. Is the mount point right?")
        self.add(f"Photos that both programs have: {count}", problems)
        if not self.is_first:
            # What a photo of LightCraft had was given once, even if another file is in its place in chidori by now.
            self.query("INSERT OR IGNORE INTO decided SELECT item_id FROM matches WHERE photo_id IN (SELECT photo_id FROM earlier.photos)")
        # What LightCraft says about each photo, from all its records.
        self.db.executescript("""
            CREATE TEMP TABLE wanted (id INTEGER PRIMARY KEY, label, is_agreed, is_rejected, imported);
            INSERT INTO wanted SELECT m.item_id, min(p.label) FILTER (WHERE NOT p.is_copy),
                ifnull(count(p.label) FILTER (WHERE NOT p.is_copy) = count(*) FILTER (WHERE NOT p.is_copy)
                    AND min(p.label) FILTER (WHERE NOT p.is_copy) = max(p.label) FILTER (WHERE NOT p.is_copy), 0),
                ifnull(min(p.rejected) FILTER (WHERE NOT p.is_copy), 0), min(p.imported)
            FROM matches m JOIN photos p ON p.id = m.photo_id GROUP BY m.item_id;
            """)

    def check_photos(self):
        self.add("No photo got a label that it doesn't have in LightCraft", self.items(
            "SELECT i.id FROM items i LEFT JOIN wanted w ON w.id = i.id WHERE i.label IS NOT i.had_label AND NOT ifnull(w.is_agreed AND w.label = i.label, 0)"))
        self.add("No photo was rejected that isn't in LightCraft", self.items("""
            SELECT i.id FROM items i LEFT JOIN wanted w ON w.id = i.id
            WHERE i.rating <> i.had_rating AND NOT ifnull(i.rating = -1 AND w.is_rejected AND i.kind <> 'unsupported', 0)"""))
        self.add("Date Added is the date of import, or as it was", self.items("""
            SELECT i.id FROM items i LEFT JOIN wanted w ON w.id = i.id
            WHERE i.date_added <> i.had_date AND i.date_added IS NOT w.imported OR w.imported IS NOT NULL AND i.date_added <> w.imported"""))
        undecided = "i.id NOT IN (SELECT item_id FROM decided)"
        self.add("No label or rejection was forgotten", self.items(f"""
            SELECT i.id FROM items i JOIN wanted w ON w.id = i.id WHERE {undecided} AND (i.had_label IS NULL AND w.is_agreed AND i.label IS NOT w.label
                OR i.had_rating = 0 AND w.is_rejected AND i.kind <> 'unsupported' AND i.rating <> -1)"""))
        self.add("No keyword was given that the photo doesn't have in LightCraft", self.items("""
            SELECT DISTINCT item_id AS id FROM (SELECT item_id, keyword_id FROM after.media_item_keywords
                EXCEPT SELECT item_id, keyword_id FROM had_links EXCEPT SELECT item_id, keyword_id FROM wanted_links)"""))
        self.add("No keyword was forgotten", self.items(f"""
            SELECT DISTINCT l.item_id AS id FROM wanted_links l JOIN after.media_items i ON i.id = l.item_id
            WHERE {undecided} AND i.kind <> 'unsupported' AND NOT EXISTS (
                SELECT 1 FROM after.media_item_keywords k WHERE k.item_id = l.item_id AND k.keyword_id = l.keyword_id)"""))

    def check_keywords(self):
        rows = {row[0]: (row[1], row[2]) for row in self.query("SELECT id, parent_id, name FROM after.keywords")}

        def path(keyword):
            parent, name = rows[keyword]
            return (path(parent) if parent is not None else ()) + (name,)

        ids = {tuple(map(canonical, path(keyword))): keyword for keyword in rows}
        had = set() if self.is_clean else {row[0] for row in self.query("SELECT id FROM before.keywords")}
        names = {keyword: key for key, keyword in ids.items()}
        left_out, not_given, elsewhere = set(), set(), []
        for keyword in self.report["keywords"]:
            key = tuple(map(canonical, keyword["path"]))
            if keyword["state"] in ("leftOut", "removedInChidori"):
                not_given.add(key)
                left_out.add(tuple(level.lower() for level in keyword["path"]))
            elif ids.get(key) != keyword["id"]:
                # Only one of an earlier run can have another name or place by now, or one inside it.
                elsewhere.append(f"{'|'.join(keyword['path'])}, which chidori calls {'|'.join(keyword['chidoriPath'] or ['?'])}")
                if keyword["id"] in rows:
                    ids[key] = keyword["id"]
                    names[keyword["id"]] = key
        # Of two that are the same to chidori, he can have left out one.
        not_given -= {tuple(map(canonical, keyword["path"])) for keyword in self.report["keywords"] if keyword["state"] in ("new", "existing")}
        text = "|".join
        problems = [f"{text(key)} is missing" for key in sorted(self.spellings) if key not in not_given and key not in ids]
        problems += [f"{text(path(keyword))} isn't in LightCraft, or has another name there" for keyword, key in names.items()
                     if keyword not in had and (key in not_given or rows[keyword][1] not in self.spellings.get(key, ()))]
        self.add("The keywords are the same as in LightCraft, each at its own place", problems + (elsewhere if self.is_first else []),
                 [] if self.is_first else elsewhere)
        self.db.execute("CREATE TEMP TABLE set_keywords (keywords INTEGER, keyword_id INTEGER, PRIMARY KEY (keywords, keyword_id)) WITHOUT ROWID")
        self.db.executemany("INSERT OR IGNORE INTO set_keywords VALUES (?, ?)", (
            (number, ids[key]) for texts, number in self.keyword_sets.items() for text in texts for key in [tuple(map(canonical, text))]
            if key in ids and key not in not_given and tuple(level.lower() for level in text) not in left_out))
        self.db.executescript("""
            CREATE TEMP TABLE wanted_links (item_id INTEGER, keyword_id INTEGER, PRIMARY KEY (item_id, keyword_id)) WITHOUT ROWID;
            INSERT OR IGNORE INTO wanted_links SELECT m.item_id, s.keyword_id
                FROM matches m CROSS JOIN photos p ON p.id = m.photo_id CROSS JOIN set_keywords s ON s.keywords = p.keywords;
            """)

    def check_folders(self):
        wanted = {}
        for path, label in self.library.folder_labels.items():
            folder_id = self.place(path)
            if label is not None and folder_id is not None:
                wanted.setdefault(folder_id, set()).add(label)
        decided = {row[0] for row in self.query("SELECT folder_id FROM decided_folders")}
        problems = []
        for folder_id, path, had, label in self.query("""SELECT a.id, a.display_path, b.color_label, a.color_label
                FROM after.folders a JOIN before.folders b ON b.id = a.id"""):
            labels = wanted.get(folder_id, set())
            had = None if self.is_clean else had
            if label != had and label not in labels:
                problems.append(f"{path} got a label that it doesn't have in LightCraft")
            if had is None and label is None and len(labels) == 1 and folder_id not in decided:
                problems.append(f"{path} didn't get its label")
            if label != had and len(labels) > 1:
                problems.append(f"{path} has several labels in LightCraft, and got one of them")
        self.add("Folders have the labels that they have in LightCraft", problems)
        names = {label: canonical(" ".join(name.split())) for label, name in self.library.label_names.items() if name}
        self.add("The names of the labels are those from LightCraft", [f"{label} is called {name}" for label, name in self.query(
            "SELECT label, name FROM after.label_names WHERE label NOT IN (SELECT label FROM before.label_names)") if names.get(label) != canonical(name)])

    def check_collections(self):
        """The run compares each with LightCraft's rules. Here is only what it said about that, and that they are there."""
        collections = self.report["collections"]
        problems, not_checked = [], []
        there = {row[0] for row in self.query("SELECT id FROM after.smart_collections")}
        had = set() if self.is_clean else {row[0] for row in self.query("SELECT id FROM before.smart_collections")}
        new = {collection["id"] for collection in collections if collection["state"] == "new"}
        problems += [f"smart collection {number} is in only one of the report and the catalog" for number in sorted(new ^ (there - had))]
        for collection in collections:
            name = " > ".join(collection["path"])
            if any(difference["reason"] == "wrongTranslation" for difference in collection["differences"]):
                problems.append(f"{name}: its rules in chidori are wrong")
            elif collection["state"] in ("new", "takenBefore") and (collection["comparedPhotos"] == 0 or not collection["isCompared"]):
                not_checked.append(f"{name}: no photo in it could be compared")
        self.add("The rules of the smart collections find the same as in LightCraft", problems, not_checked)

    def all(self):
        self.check_file()
        self.check_rest()
        self.check_lost()
        self.read_library()
        self.match()
        self.check_keywords()
        self.check_photos()
        self.check_folders()
        self.check_collections()
        return not any(result["problems"] for result in self.results)


def checksum(file):
    digest = hashlib.sha256()
    with file.open("rb") as data:
        while part := data.read(1 << 22):
            digest.update(part)
    return digest.hexdigest()


def visible(text):
    """Names from outside can have line breaks and characters that change the direction of the text."""
    return "".join(f"\\u{{{ord(c):X}}}" if unicodedata.category(c) in ("Cc", "Cf", "Zl", "Zp") else c for c in text)


def text_of(results, passed):
    lines = ["PASSED. The copy may be put in place." if passed else "FAILED. The copy must not be put in place."]
    for result in results:
        problems, not_checked = result["problems"], result["notChecked"]
        lines.append(f"{'FAILED' if problems else 'NOT CHECKED COMPLETELY' if not_checked else 'ok'}: {result['title']}")
        for entries in (problems, not_checked):
            lines += [f"    {visible(entry)}" for entry in entries[:10]]
            if len(entries) > 10:
                lines.append(f"    … and {len(entries) - 10} more, all in check.json")
    return "\n".join(lines) + "\n"


def main():
    if len(sys.argv) != 2 or sys.argv[1].startswith("-"):
        print(__doc__)
        return 2
    run = pathlib.Path(sys.argv[1])
    # First, so that an answer from before never counts for other files.
    answer = run / "check.json"
    answer.unlink(missing_ok=True)
    files = {name: checksum(run / name) for name in ("before.sqlite", "after.sqlite", "taken.sqlite")}
    check = Check(run)
    passed = check.all()
    text = text_of(check.results, passed)
    (run / "check.txt").write_text(text, "utf-8")
    answer.write_text(json.dumps({"passed": passed, "files": files, "checks": check.results}, ensure_ascii=False, indent=1), "utf-8")
    print(text, end="")
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
