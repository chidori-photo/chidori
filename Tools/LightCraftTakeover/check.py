#!/usr/bin/env python3
"""Checks what a run of the takeover from LightCraft has done, in a second way (#470).

usage: check.py FOLDER_OF_THE_RUN

It shares no code with the takeover: it reads LightCraft's files itself, finds the photos in the
catalog itself, works out what each has to have, and compares the catalog from before with the one
from after. It does the same with taken.sqlite, which later runs believe, and with the smart
collections whose rules it knows. It says which it doesn't know. It changes none of these files, and
writes only `check.txt` and `check.json` into the run's folder.

What it takes from the run's own report, because nobody else knows it: the mount points, whether the
run started clean, which photos were moved, and why a smart collection was refused. Moved photos are
checked for name and size again.
"""
import hashlib
import json
import pathlib
import re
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
# What place compares again, so that it is this run that was checked. The last one is only there after an earlier run.
FILES = ("before.sqlite", "after.sqlite", "taken.sqlite", "leave-out.txt", "taken-before.sqlite")
# What a photo can bring along, as taken.sqlite has it.
KEYWORDS, LABEL, REJECTION = 1, 2, 4

# Joiners and variation selectors only change how a character looks. chidori keeps them, but doesn't compare them.
LOOKS = ((0x200C, 0x200D), (0x180B, 0x180D), (0x180F, 0x180F), (0xFE00, 0xFE0F), (0xE0100, 0xE01EF))
# What a program that doesn't know them shows nothing for (Default_Ignorable_Code_Point), without the ones above and
# without the letters in flags.
INVISIBLE = (
    (0xAD, 0xAD), (0x34F, 0x34F), (0x61C, 0x61C), (0x115F, 0x1160), (0x17B4, 0x17B5), (0x180E, 0x180E), (0x200B, 0x200B),
    (0x200E, 0x200F), (0x202A, 0x202E), (0x2060, 0x206F), (0x3164, 0x3164), (0xFEFF, 0xFEFF), (0xFFA0, 0xFFA0), (0xFFF0, 0xFFF8),
    (0x1BCA0, 0x1BCA3), (0x1D173, 0x1D17A), (0xE0000, 0xE001F), (0xE0080, 0xE00FF), (0xE01F0, 0xE0FFF),
)


def among(character, ranges):
    return any(first <= ord(character) <= last for first, last in ranges)


def canonical(text):
    """How chidori compares paths: without regard to case and to how accents are stored."""
    return unicodedata.normalize("NFC", unicodedata.normalize("NFC", text).casefold())


def compared(name):
    """How it compares the names of keywords and collections."""
    return canonical("".join(c for c in name if not among(c, LOOKS)))


def cleaned(name):
    """The name that chidori makes of a typed one: without what nobody can see, and with single spaces."""
    seen = "".join(c for c in name if not among(c, INVISIBLE) and (unicodedata.category(c) != "Cc" or c.isspace()))
    words = unicodedata.normalize("NFC", seen).split()
    return " ".join(word for word in words if not all(among(c, LOOKS) or 0xE0020 <= ord(c) <= 0xE007F for c in word))


def visible(text):
    """Names from outside can have line breaks and characters that change the direction of the text."""
    return "".join(f"\\u{{{ord(c):X}}}" if unicodedata.category(c) in ("Cc", "Cf", "Zl", "Zp") else c for c in text)


def levels(keyword):
    return tuple(level.strip() for level in keyword.split("|") if level.strip())


def lowercased(path):
    return tuple(level.lower() for level in path)


def folder_key(path):
    names = []
    for name in path.replace("\\", "/").split("/"):
        if name == "..":
            names = names[:-1]
        elif name not in ("", "."):
            names.append(name)
    return ("//" if path.replace("\\", "/").startswith("//") else "/") + "/".join(names)


def signed(number):
    """IDs of LightCraft can be larger than SQLite's numbers. They are stored with the same bits."""
    return number - (1 << 64) if number >= 1 << 63 else number


def quoted(text):
    return "'" + text.replace("'", "''") + "'"


class Library:
    """LightCraft's files as LightCraft reads them: the snapshot with its segments, then the log."""

    def __init__(self, folder):
        self.folder = folder
        snapshot = json.loads((folder / "catalog.snap").read_text("utf-8"))
        catalog = snapshot["catalog"]
        self.segments = snapshot["segments"]
        self.keywords = {lowercased(levels(k["path"])): levels(k["path"]) for k in catalog.get("keyword_list", {}).values()}
        self.label_names = dict(catalog.get("label_names", {}))
        self.folder_labels = {folder_key(path): record.get("label") for path, record in catalog.get("folder_records", {}).items()}
        self.albums = {album["id"]: album for album in catalog.get("albums", {}).values()}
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
            self.keywords.pop(lowercased(path), None)
            if change["info"] is not None:
                self.keywords[lowercased(path)] = path
        elif kind == "setLabelName":
            self.label_names[change["label"]] = change["name"]
        elif kind == "setFolderRecord":
            self.folder_labels[folder_key(change["folder"])] = (change["record"] or {}).get("label")
        elif kind == "addAlbum":
            self.albums[change["album"]["id"]] = change["album"]
        elif kind == "removeAlbum":
            del self.albums[change["id"]]
        elif kind in ("renameAlbum", "moveAlbum", "setAlbumRules"):
            member, value = {"renameAlbum": ("name", "name"), "moveAlbum": ("parent", "parent"), "setAlbumRules": ("smart", "rules")}[kind]
            self.albums[change["id"]][member] = change[value]
        elif kind in ("removePhoto", "setLabel", "setFlag", "setMeta", "setRating", "setDeleted", "setLocal", "setFile", "relink", "setContent"):
            self.edits.setdefault(change["id"], []).append(change)

    @staticmethod
    def edited(photo, edits):
        for edit in edits:
            kind = edit["op"]
            if kind == "addPhoto":
                photo = dict(edit["photo"])
            elif kind == "removePhoto":
                photo = None
            elif kind in ("setLabel", "setFlag", "setMeta", "setRating", "setDeleted", "setLocal"):
                member = kind[3:].lower()
                photo[member] = edit[member]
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

    def album_path(self, number):
        album = self.albums[number]
        return (self.album_path(album["parent"]) if album["parent"] is not None else []) + [album["name"]]

    def smart_albums(self):
        return {number: album["smart"] for number, album in self.albums.items() if album.get("smart") is not None and not album["folder"]}


class Unknown(Exception):
    """A rule that this program can't work out. It says so, instead of believing the takeover."""


class LightCraftRules:
    """The rules of LightCraft's smart albums as conditions in SQL (`rules.rs` and `Filter::matches_in` in `query.rs`,
    at c425fc976a), about labels, rejected photos, stars, keywords, paths and other smart albums.

    `prefix` says which columns are asked: what LightCraft knows about a photo, or what chidori knows about it."""

    # What means nothing beside a filter.
    DEFAULTS = {"text": "", "rating": 0, "deleted": False, "subfolders": False, "onlyNone": False, "ratingOp": "atLeast"}

    def __init__(self, library):
        self.library, self.albums, self.sets, self.texts, self.text_sets = library, library.smart_albums(), {}, [], {}
        for album in self.albums.values():
            self.find_texts(album.get("ruleSet") or {})

    @staticmethod
    def path_text(value):
        return value.strip().lower().replace("\\", "/")

    def find_texts(self, group):
        """Which texts are looked for in paths. Each photo's path is only seen once, so they have to be known before."""
        for rule in group.get("rules", ()):
            if "group" in rule:
                self.find_texts(rule["group"])
            elif rule["field"] == "filePath" and isinstance(rule["value"], str) and self.path_text(rule["value"]) not in self.texts:
                self.texts.append(self.path_text(rule["value"]))

    def found_texts(self, path):
        """The number of the set of texts that are in this path. Many photos share one, as with keywords."""
        path = path.replace("\\", "/").lower()
        found = frozenset(text for text in self.texts if text in path)
        return self.text_sets.setdefault(found, len(self.text_sets))

    def album(self, number, prefix, way=()):
        if number not in self.albums:
            raise Unknown("it uses a collection that isn't a smart one")
        if number in way:
            raise Unknown("it uses itself")
        conditions = [self.member(name, value, prefix, way + (number,)) for name, value in sorted(self.albums[number].items())
                      if value is not None and value != [] and self.DEFAULTS.get(name) != value]
        sql = " AND ".join(conditions) or "1"
        if len(sql) > 200_000:
            raise Unknown("it uses too many others")
        return f"({sql})"

    def member(self, name, value, prefix, way):
        if name == "ruleSet":
            return self.group(value, prefix, way)
        if name == "flag" and value == "reject":
            return f"{prefix}rejected"
        if name in ("label", "labels"):
            return self.any(f"{prefix}label IS {quoted(label)}" for label in ([value] if name == "label" else value))
        if name == "keyword":
            wanted = value.lower()
            return self.keywords(prefix, lambda texts, _: any((text + "|").startswith(wanted + "|") for text in texts))
        if name == "album":
            return self.album(value, prefix, way)
        raise Unknown(f"it has a filter “{name}”")

    def group(self, group, prefix, way):
        conditions = [self.group(rule["group"], prefix, way) if "group" in rule else self.rule(rule, prefix, way) for rule in group["rules"]]
        if group["match"] == "all":
            return f"({' AND '.join(conditions) or '1'})"
        return self.any(conditions) if group["match"] == "any" else f"(NOT {self.any(conditions)})"

    @staticmethod
    def any(conditions):
        return f"({' OR '.join(conditions) or '0'})"

    def rule(self, rule, prefix, way):
        field, comparison, value = rule["field"], rule["op"], rule["value"]
        if field in ("label", "flag", "album"):
            if field == "album":
                number = self.number(value)
                if number is None or number != int(number):
                    raise Unknown("it uses a collection that isn't a smart one")
                condition = self.album(int(number), prefix, way)
            else:
                condition = self.choice(field, self.text(value), prefix)
            return condition if comparison == "is" else f"(NOT {condition})"
        if field == "rating":
            return f"({prefix}stars IN ({', '.join(str(stars) for stars in range(6) if self.compares(comparison, stars, value))}))"
        if field == "keywordCount":
            return self.keywords(prefix, lambda _, count: self.compares(comparison, count, value))
        if field == "keywords":
            return self.keyword_rule(comparison, value, prefix)
        if field == "filePath" and comparison in ("contains", "notContains"):
            text = self.path_text(self.text(value))
            fitting = ", ".join(str(number) for found, number in self.text_sets.items() if (text in found) == (comparison == "contains"))
            return f"({prefix}texts IN ({fitting}))"
        raise Unknown(f"it has a rule “{field} {comparison}”")

    @staticmethod
    def text(value):
        if not isinstance(value, str) or not value.strip():
            raise Unknown(f"it has a rule about “{value}”")
        return value.strip().lower()

    def choice(self, field, wanted, prefix):
        if field == "flag":
            if wanted not in ("reject", "rejected"):
                raise Unknown(f"it has a rule about the flag “{wanted}”")
            return f"{prefix}rejected"
        # A label fits by the word for its color and by its own name.
        names = self.library.label_names
        fitting = [label for label in ("red", "yellow", "green", "blue", "purple")
                   if wanted == label or (names.get(label) or "").strip().lower() == wanted]
        return self.any([f"{prefix}label IS {quoted(label)}" for label in fitting] + ([f"{prefix}label IS NULL"] if wanted == "none" else []))

    def keyword_rule(self, comparison, value, prefix):
        if comparison in ("isEmpty", "isNotEmpty"):
            return self.keywords(prefix, lambda _, count: (count > 0) == (comparison == "isNotEmpty"))
        wanted = self.text(value)

        def fits(text):
            if comparison == "is":
                return text.strip() == wanted or any(level.strip() == wanted for level in text.split("|"))
            if comparison == "startsWith":
                return text.strip().startswith(wanted)
            return all(word in text for word in wanted.split())

        if comparison not in ("is", "startsWith", "contains", "notContains"):
            raise Unknown(f"it has a rule “keywords {comparison}”")
        return self.keywords(prefix, lambda texts, _: any(map(fits, texts)) == (comparison != "notContains"))

    def keywords(self, prefix, fits):
        """Millions of photos share some thousand sets of keywords, so each set is only asked once."""
        return f"({prefix}keywords IN ({', '.join(str(number) for (texts, count), number in self.sets.items() if fits(texts, count))}))"

    def keyword_set(self, texts, count=None):
        """The number of a set of keywords, in lower case, together with how many they are. LightCraft takes one with all its
        levels for one, and doesn't mind spaces around it. chidori can have others too, or one for several texts."""
        if count is None:
            count = len({text.strip() for text in texts} - {""})
        return self.sets.setdefault((tuple(sorted(texts)), count), len(self.sets))

    @staticmethod
    def number(value):
        if isinstance(value, str) and re.fullmatch(r"\s*-?[0-9]+(\.[0-9]+)?\s*", value):
            return float(value)
        return float(value) if isinstance(value, (int, float)) and not isinstance(value, bool) else None

    def compares(self, comparison, number, value):
        """`num_op`, with the same small differences."""
        both = [self.number(one) for one in value] if isinstance(value, list) else [self.number(value)]
        if None in both or len(both) != (2 if comparison == "between" else 1):
            raise Unknown(f"it has a rule about the number “{value}”")
        if comparison == "between":
            return min(both) <= number <= max(both)
        wanted = both[0]
        answers = {"is": abs(number - wanted) < 1e-6, "isNot": abs(number - wanted) >= 1e-6, "gte": number >= wanted - 1e-9,
                   "lte": number <= wanted + 1e-9, "gt": number > wanted, "lt": number < wanted}
        if comparison not in answers:
            raise Unknown(f"it has a rule about a number with “{comparison}”")
        return answers[comparison]


class ChidoriRules:
    """The rules of a smart collection in the catalog (`StoredRule.swift`) as a condition for an item `i` in a folder `f`."""

    # How each key compares the number of keywords.
    NUMBERS = {"keywordCount": "=", "keywordCountBelow": "<", "keywordCountTo": "<=", "keywordCountFrom": ">=", "keywordCountAbove": ">"}

    def __init__(self, check):
        self.rules = dict(check.query("SELECT id, rules FROM after.smart_collections"))
        self.inside = {table: {} for table in ("keywords", "folders")}
        for table, children in self.inside.items():
            for number, parent in check.query(f"SELECT id, parent_id FROM after.{table}"):
                children.setdefault(parent, []).append(number)
        self.root = check.query("SELECT canonical_key FROM after.folders WHERE parent_id IS NULL").fetchone()[0]

    def collection(self, number):
        if number not in self.rules:
            raise ValueError(f"collection {number} isn't there")
        sql = self.condition(json.loads(self.rules[number]))
        if len(sql) > 200_000:
            raise Unknown("it uses too many others")
        return sql

    def with_inside(self, table, number):
        found, next_ones = {number}, [number]
        while next_ones:
            for child in self.inside[table].get(next_ones.pop(), ()):
                found.add(child)
                next_ones.append(child)
        return ", ".join(map(str, sorted(found)))

    def condition(self, rule):
        kinds = set(rule)
        if kinds in ({"all"}, {"any"}):
            (kind, rules), = rule.items()
            return f"({(' AND ' if kind == 'all' else ' OR ').join(map(self.condition, rules))})"
        if kinds == {"not"}:
            return f"(NOT {self.condition(rule['not'])})"
        if kinds == {"collection"}:
            return self.collection(rule["collection"])
        if kinds == {"label"}:
            return "(i.color_label IS NULL)" if rule["label"] is None else f"(i.color_label IS {quoted(rule['label'])})"
        if rule == {"rejected": True}:
            return "(i.rating = -1)"
        if kinds == {"minStars"}:
            return f"(i.rating >= {int(rule['minStars'])})"
        if rule == {"keyword": None}:
            return "(i.id NOT IN (SELECT item_id FROM after.media_item_keywords))"
        if kinds == {"keyword", "nested"}:
            numbers = self.with_inside("keywords", rule["keyword"]) if rule["nested"] else str(int(rule["keyword"]))
            return f"(i.id IN (SELECT item_id FROM after.media_item_keywords WHERE keyword_id IN ({numbers})))"
        if len(kinds) == 1 and kinds <= self.NUMBERS.keys() or kinds == {"keywordCountFrom", "keywordCountTo"}:
            # chidori can't open a collection with another number, such as 2.5 or true.
            if any(type(number) is not int for number in rule.values()):
                raise ValueError(f"a number of keywords that chidori can't read: {rule}")
            count = "(SELECT count(*) FROM after.media_item_keywords k WHERE k.item_id = i.id)"
            return f"({' AND '.join(f'{count} {self.NUMBERS[kind]} {int(number)}' for kind, number in rule.items())})"
        if kinds == {"folder", "subfolders"}:
            return f"(i.folder_id IN ({self.with_inside('folders', rule['folder']) if rule['subfolders'] else int(rule['folder'])}))"
        if kinds == {"pathContains"}:
            # Below the root folder, with a slash before each name.
            return f"(instr(substr(f.canonical_key, {len(self.root) + 1}) || '/' || i.canonical_name, {quoted(canonical(rule['pathContains']))}) > 0)"
        if kinds == {"kind"}:
            return f"(i.kind = {quoted(rule['kind'])})"
        if kinds and kinds <= {"capturedFrom", "capturedBefore"}:
            limits = [f"i.capture_date {'>=' if kind == 'capturedFrom' else '<'} {int(time)}" for kind, time in rule.items()]
            return f"(i.capture_date IS NOT NULL AND {' AND '.join(limits)})"
        raise ValueError(f"{rule} is no rule")


class Check:
    def __init__(self, run):
        self.run = run
        self.report = json.loads((run / "report.json").read_text("utf-8"))
        self.is_clean = self.report.get("removed") is not None
        self.is_first = not (run / "taken-before.sqlite").exists()
        self.results = []
        # Without a name, it is a file that SQLite removes at the end.
        self.db = sqlite3.connect("", uri=True)

        def attach(name, file):
            # Without a trace: SQLite makes no other files beside it.
            self.db.execute(f"ATTACH ? AS {name}", (f"{file.resolve().as_uri()}?mode=ro&immutable=1",))

        for name in ("before", "after", "taken"):
            attach(name, run / f"{name}.sqlite")
        if self.is_first:
            self.db.execute("ATTACH ':memory:' AS earlier")
            for name, sql in self.query("SELECT name, sql FROM taken.sqlite_schema WHERE type = 'table'").fetchall():
                self.db.execute(sql.replace(f"TABLE {name}", f"TABLE earlier.{name}", 1))
        else:
            attach("earlier", run / "taken-before.sqlite")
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

    def numbers(self, sql, *arguments):
        return {row[0] for row in self.query(sql, *arguments)}

    def items(self, sql):
        """Asks for IDs of photos, and says which photos they are."""
        return [f"{path}/{name}" for path, name in self.query(f"""
            SELECT f.display_path, i.display_name FROM ({sql}) AS found
            JOIN after.media_items i ON i.id = found.id JOIN after.folders f ON f.id = i.folder_id ORDER BY i.id""")]

    # The catalog by itself

    def check_file(self):
        problems = [f"{name}: {row[0]}" for name in ("after", "taken") for row in self.query(f"PRAGMA {name}.integrity_check") if row[0] != "ok"]
        problems += [f"{row[0]} {row[1]} points to a {row[2]} that isn't there" for row in self.query("PRAGMA after.foreign_key_check")]
        self.add("The new catalog isn't damaged", problems)

    def check_marks(self):
        """By this number, later runs recognize the taken.sqlite that a catalog belongs to."""
        before, after, taken, earlier = (self.query(f"PRAGMA {name}.user_version").fetchone()[0] for name in ("before", "after", "taken", "earlier"))
        problems = []
        if after != taken or after in (0, before):
            problems.append("The new catalog and taken.sqlite don't have the same new number")
        if not self.is_clean and before != earlier:
            problems.append("The catalog from before comes from another run than what is noted about earlier ones")
        self.add("The new catalog and what is noted for later runs belong together", problems)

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
        self.rules = LightCraftRules(library)
        mounts = [tuple(canonical(name) for name in mount.split("/") if name) for mount in self.report["mountPoints"]]
        folders = {row[1]: row[0] for row in self.query("SELECT id, canonical_key FROM after.folders")}
        # Folders with a second name on the NAS, and the one that chidori uses.
        used_names = dict(self.query("SELECT canonical_key, display_name FROM after.folders WHERE other_name IS NOT NULL"))
        placed = {}

        def place(path):
            """The ID of the folder in chidori that has this path in LightCraft, and the path of the volume. If one on the way
            has two names, both programs have to use the same one, to the last byte."""
            if path not in placed:
                names = [name for name in path.split("/") if name]
                keys = tuple(map(canonical, names))
                mount = next((mount for mount in mounts if keys[:len(mount)] == mount), None)
                placed[path] = None, None
                if mount is not None and path.startswith("/") and "." not in names and ".." not in names:
                    volume, keys = "/" + "/".join(names[:len(mount)]), keys[len(mount):]
                    ways = ("/".join(keys[:count]) for count in range(1, len(keys) + 1))
                    is_same = all(used_names.get(way, name) == name for way, name in zip(ways, names[len(mount):]))
                    placed[path] = folders.get("/".join(keys)) if is_same else None, volume
            return placed[path]

        self.place = place
        keyword_levels = {}

        def keyword_set(photo):
            """As LightCraft stores them, and in lower case as its rules compare them."""
            stored = photo.get("meta", {}).get("keywords", ())
            for text in stored:
                if text not in keyword_levels:
                    keyword_levels[text] = levels(text)
            return self.rules.keyword_set({text.lower() for text in stored}), any(keyword_levels[text] for text in stored)

        def imported(photo):
            """In milliseconds. Nothing if it was only browsed, or if it is no time of the camera's clock."""
            text = photo["imported"]
            if photo.get("local") or text[-1:] in "Zz":
                return None
            try:
                return int(datetime.fromisoformat(text[:19]).replace(tzinfo=timezone.utc).timestamp()) * 1000
            except ValueError:
                return None

        def rows():
            for photo in library.photos():
                keywords, has_keywords = keyword_set(photo)
                path = photo["source"].get("path")
                if path is None:
                    continue
                folder, _, name = path.rpartition("/")
                is_rejected, is_deleted = photo.get("flag") == "reject", bool(photo.get("deleted"))
                yield (signed(photo["id"]), place(folder)[0], canonical(name), min(photo.get("file_size", 0), (1 << 63) - 1),
                       photo["width"], photo["height"], photo.get("label"), is_rejected, keywords, photo.get("copy_of") is not None,
                       imported(photo), zlib.crc32(path.encode()), is_deleted, is_deleted or bool(photo.get("local")), photo.get("rating", 0),
                       self.rules.found_texts(path),
                       KEYWORDS * has_keywords | LABEL * (photo.get("label") is not None) | REJECTION * is_rejected)

        self.db.execute("""CREATE TEMP TABLE photos (id INTEGER PRIMARY KEY, folder_id, name, size, width, height, label, rejected,
            keywords, is_copy, imported, path_check, is_deleted, is_hidden, stars, texts, aspects)""")
        self.db.executemany(f"INSERT INTO photos VALUES ({', '.join('?' * 17)})", rows())
        # Each keyword and those that it is in, by the path as LightCraft compares it: how its last level is written.
        self.keywords = {}
        for path in list(library.keywords.values()) + sorted(keyword_levels.values()):
            for count in range(1, len(path) + 1):
                self.keywords.setdefault(lowercased(path[:count]), set()).add(unicodedata.normalize("NFC", path[count - 1]))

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
            CREATE TEMP TABLE matches (photo_id INTEGER, item_id INTEGER, texts INTEGER, PRIMARY KEY (item_id, photo_id)) WITHOUT ROWID;
            INSERT INTO matches SELECT p.id, i.id, p.texts {at_path} WHERE i.is_missing = 0 AND {fits} AND {single};
            INSERT INTO matches SELECT p.id, min(i.id), p.texts {at_path}
                WHERE i.is_missing = 1 AND {fits} AND {single} AND NOT EXISTS (
                    SELECT 1 FROM after.media_items o WHERE o.folder_id = p.folder_id AND o.canonical_name = p.name
                        AND o.file_size = p.size AND o.is_missing = 0)
                GROUP BY p.id HAVING count(*) = 1;
            -- A number of LightCraft that belongs to another file by now. The run takes nothing of it.
            DELETE FROM matches WHERE photo_id IN (SELECT p.id FROM photos p JOIN earlier.photos e ON e.photo_id = p.id
                WHERE e.file_size <> p.size OR e.path_check <> p.path_check);
            """)
        problems = []
        if self.report["movedWereTaken"]:
            for moved in self.report["moved"]:
                photo_id = signed(moved["photoID"])
                if self.query("""SELECT 1 FROM photos p JOIN after.media_items i ON i.id = ? AND i.canonical_name = p.name AND i.file_size = p.size
                        WHERE p.id = ? AND p.id NOT IN (SELECT photo_id FROM matches)""", moved["itemID"], photo_id).fetchone():
                    # Its path is another one now, on the same volume.
                    path, name = self.query("""SELECT f.display_path, i.display_name FROM after.media_items i
                        JOIN after.folders f ON f.id = i.folder_id WHERE i.id = ?""", moved["itemID"]).fetchone()
                    volume = self.place(moved["from"].rpartition("/")[0])[1] or ""
                    self.query("INSERT INTO matches VALUES (?, ?, ?)", photo_id, moved["itemID"], self.rules.found_texts(f"{volume}/{path}/{name}"))
                else:
                    problems.append(f"{moved['to']} was taken for a moved photo, but has another name or size, or the photo wasn't moved")
        count = self.query("SELECT count(DISTINCT item_id) FROM matches").fetchone()[0]
        if count == 0:
            problems.append("There is no photo that both programs have, so nothing could be compared. Is the mount point right?")
        self.add(f"Photos that both programs have: {count}", problems)
        self.db.executescript(f"""
            -- What LightCraft says about each photo, from all its records.
            CREATE TEMP TABLE wanted (id INTEGER PRIMARY KEY, label, is_agreed, is_rejected, imported);
            INSERT INTO wanted SELECT m.item_id, min(p.label) FILTER (WHERE NOT p.is_copy),
                ifnull(count(p.label) FILTER (WHERE NOT p.is_copy) = count(*) FILTER (WHERE NOT p.is_copy)
                    AND min(p.label) FILTER (WHERE NOT p.is_copy) = max(p.label) FILTER (WHERE NOT p.is_copy), 0),
                ifnull(min(p.rejected) FILTER (WHERE NOT p.is_copy), 0),
                ifnull(min(p.imported) FILTER (WHERE NOT p.is_deleted), min(p.imported))
            FROM matches m JOIN photos p ON p.id = m.photo_id GROUP BY m.item_id;
            -- What each record brings that no earlier run has taken from it.
            CREATE TEMP TABLE claims (item_id INTEGER, photo_id INTEGER, aspects INTEGER, PRIMARY KEY (item_id, photo_id)) WITHOUT ROWID;
            INSERT INTO claims SELECT m.item_id, m.photo_id, p.aspects & ~ifnull(e.aspects, 0)
                FROM matches m JOIN photos p ON p.id = m.photo_id LEFT JOIN earlier.photos e ON e.photo_id = p.id;
            -- What is decided about a photo in chidori is decided once. Files that it can't show only have a label.
            CREATE TEMP TABLE decided (item_id INTEGER PRIMARY KEY, aspects INTEGER);
            INSERT INTO decided SELECT item_id, max(aspects & 1) | max(aspects & 2) | max(aspects & 4) FROM earlier.photos GROUP BY item_id;
            CREATE TEMP TABLE now (item_id INTEGER PRIMARY KEY, aspects INTEGER);
            INSERT INTO now SELECT c.item_id, (max(c.aspects & 1) | max(c.aspects & 2) | max(c.aspects & 4)) & ~ifnull(d.aspects, 0)
                    & iif(i.kind = 'unsupported', {LABEL}, {KEYWORDS | LABEL | REJECTION})
                FROM claims c JOIN after.media_items i ON i.id = c.item_id LEFT JOIN decided d ON d.item_id = c.item_id GROUP BY c.item_id;
            """)

    def check_photos(self):
        gets_label = f"(i.had_label IS NULL AND ifnull(n.aspects & {LABEL}, 0) AND w.is_agreed)"
        gets_rejected = f"(i.had_rating = 0 AND ifnull(n.aspects & {REJECTION}, 0) AND w.is_rejected)"
        joined = "items i LEFT JOIN wanted w ON w.id = i.id LEFT JOIN now n ON n.item_id = i.id"
        self.add("No photo got a label that it doesn't have in LightCraft, or one that an earlier run has decided about", self.items(
            f"SELECT i.id FROM {joined} WHERE i.label IS NOT i.had_label AND NOT ifnull({gets_label} AND w.label = i.label, 0)"))
        self.add("No photo was rejected that isn't in LightCraft, or that an earlier run has decided about", self.items(
            f"SELECT i.id FROM {joined} WHERE i.rating <> i.had_rating AND NOT ifnull({gets_rejected} AND i.rating = -1, 0)"))
        self.add("Date Added is the date of import, or as it was", self.items(
            f"SELECT i.id FROM {joined} WHERE i.date_added <> ifnull(w.imported, i.had_date)"))
        self.add("No label or rejection was forgotten", self.items(
            f"SELECT i.id FROM {joined} WHERE ifnull({gets_label} AND i.label IS NOT w.label OR {gets_rejected} AND i.rating <> -1, 0)"))
        self.add("No keyword was given that the photo doesn't have in LightCraft, or that an earlier run has decided about", self.items("""
            SELECT DISTINCT item_id AS id FROM (SELECT item_id, keyword_id FROM after.media_item_keywords
                EXCEPT SELECT item_id, keyword_id FROM had_links EXCEPT SELECT item_id, keyword_id FROM wanted_links)"""))
        self.add("No keyword was forgotten", self.items("""
            SELECT DISTINCT item_id AS id FROM (SELECT item_id, keyword_id FROM wanted_links
                EXCEPT SELECT item_id, keyword_id FROM after.media_item_keywords)"""))

    def left_out(self):
        """Those that he wrote into the list, which the run has copied, and all inside them."""
        text = (self.run / "leave-out.txt").read_text("utf-8", errors="strict")
        named = {lowercased(map(visible, levels(line))): line for line in re.split(r"[\r\n]", text) if levels(line)}
        shown = {path: lowercased(map(visible, path)) for path in self.keywords}
        unknown = sorted(set(named) - set(shown.values()))
        return ({path for path, key in shown.items() if any(key[:count] in named for count in range(1, len(key) + 1))},
                [f"{named[path]} is in leave-out.txt, but isn't in LightCraft" for path in unknown])

    def check_keywords(self):
        """Finds the keyword of chidori for each of LightCraft, from what earlier runs have made and by its name and place."""
        text = "|".join
        rows = {row[0]: row[1:] for row in self.query("SELECT id, parent_id, name, canonical_name FROM after.keywords")}
        by_name = {(parent, name): number for number, (parent, _, name) in rows.items()}
        had = set() if self.is_clean else self.numbers("SELECT id FROM before.keywords")
        earlier = {bytes(path).decode(): number for path, number in self.query("SELECT path, keyword_id FROM earlier.keywords")}
        left_out, problems = self.left_out()
        # The number in chidori, or none for one that was left out, or removed in chidori since an earlier run.
        self.keyword_ids, elsewhere = {}, []

        def path(number):
            parent, name, _ = rows[number]
            return (path(parent) if parent is not None else []) + [name]

        # Each after the one that it is in.
        for key in sorted(self.keywords, key=lambda key: (len(key), key)):
            number, parent = None, self.keyword_ids.get(key[:-1])
            if key in left_out:
                pass
            elif text(key) in earlier:
                number = earlier[text(key)] if earlier[text(key)] in rows else None
                if number is not None and [compared(name) for name in path(number)] != [compared(name) for name in key]:
                    elsewhere.append(f"{text(key)}, which chidori calls {text(path(number))} since an earlier run")
            elif len(key) == 1 or parent is not None:
                number = by_name.get((parent, compared(key[-1])))
                if number is None:
                    problems.append(f"{text(key)} is missing")
            self.keyword_ids[key] = number

        names = {}
        for key, number in self.keyword_ids.items():
            if number is not None:
                names.setdefault(number, set()).update(self.keywords[key])
        problems += [f"{text(path(number))} isn't in LightCraft, was left out, or has another name there"
                     for number in rows if number not in had and rows[number][1] not in names.get(number, ())]
        for keyword in self.report["keywords"]:
            key = lowercased(keyword["path"])
            number, state = self.keyword_ids.get(key), keyword["state"]
            expected = ("leftOut" if key in left_out else "removedInChidori" if number is None else "existing" if number in had else "new")
            if key not in self.keywords or number != keyword.get("id") or state != expected:
                problems.append(f"{text(key)}: the report says something else about it than leave-out.txt and the catalog")
        reported = {lowercased(keyword["path"]) for keyword in self.report["keywords"]}
        problems += [f"{text(key)} isn't in the report" for key in self.keywords if key not in reported]
        self.add("The keywords are the same as in LightCraft, each at its own place", problems, elsewhere)

        self.expected_keywords = {**{text(key): number for key, number in self.keyword_ids.items() if number is not None}, **earlier}
        self.db.execute("CREATE TEMP TABLE set_keywords (keywords INTEGER, keyword_id INTEGER, PRIMARY KEY (keywords, keyword_id)) WITHOUT ROWID")
        self.db.executemany("INSERT OR IGNORE INTO set_keywords VALUES (?, ?)", (
            (number, self.keyword_ids[key]) for (texts, _), number in self.rules.sets.items() for key in map(levels, texts)
            if self.keyword_ids.get(key) is not None))
        self.db.executescript(f"""
            CREATE TEMP TABLE wanted_links (item_id INTEGER, keyword_id INTEGER, PRIMARY KEY (item_id, keyword_id)) WITHOUT ROWID;
            INSERT OR IGNORE INTO wanted_links SELECT c.item_id, s.keyword_id
                FROM claims c CROSS JOIN now n ON n.item_id = c.item_id CROSS JOIN photos p ON p.id = c.photo_id
                CROSS JOIN set_keywords s ON s.keywords = p.keywords
                WHERE c.aspects & n.aspects & {KEYWORDS};
            """)

    def check_folders(self):
        wanted = {}
        for path, label in self.library.folder_labels.items():
            folder_id = self.place(path)[0]
            if label is not None and folder_id is not None:
                wanted.setdefault(folder_id, set()).add(label)
        decided = self.numbers("SELECT folder_id FROM earlier.labeled_folders")
        self.expected_folders = decided | set(wanted)
        problems = []
        for folder_id, path, had, label in self.query("""SELECT a.id, a.display_path, b.color_label, a.color_label
                FROM after.folders a JOIN before.folders b ON b.id = a.id"""):
            labels = wanted.get(folder_id, set())
            had = None if self.is_clean else had
            gets_one = had is None and len(labels) == 1 and folder_id not in decided
            if label == (next(iter(labels)) if gets_one else had):
                continue
            if label is None:
                problems.append(f"{path} didn't get its label")
            elif len(labels) > 1:
                problems.append(f"{path} has several labels in LightCraft, and got one of them")
            else:
                problems.append(f"{path} got a label that it doesn't have in LightCraft, or that an earlier run has decided about")
        self.add("Folders have the labels that they have in LightCraft", problems)
        names = {label: compared(cleaned(name)) for label, name in self.library.label_names.items() if name}
        self.add("The names of the labels are those from LightCraft", [f"{label} is called {name}" for label, name in self.query(
            "SELECT label, name FROM after.label_names WHERE label NOT IN (SELECT label FROM before.label_names)") if names.get(label) != compared(name)])
        # One that chidori refuses can still be changed in LightCraft, so it isn't decided.
        self.expected_label_names = self.numbers("SELECT label FROM earlier.label_names") | {
            label for label in self.numbers("SELECT label FROM after.label_names") if (self.library.label_names.get(label) or "").strip()}

    def check_places(self):
        """The names and folders of what is new, against LightCraft's own tree."""
        library, problems = self.library, []
        entries = {}
        for table, album_of, parent in (("smart_collections", "collection_id", "folder_id"), ("collection_folders", "folder_id", "parent_id")):
            noted = "collections" if table == "smart_collections" else "collection_folders"
            rows = {row[0]: row[1:] for row in self.query(f"SELECT id, name, {parent} FROM after.{table}")}
            had = set() if self.is_clean else self.numbers(f"SELECT id FROM before.{table}")
            taken = dict(self.query(f"SELECT album_id, {album_of} FROM taken.{noted}"))
            earlier = dict(self.query(f"SELECT album_id, {album_of} FROM earlier.{noted}"))
            new = {album: number for album, number in taken.items() if album not in earlier}
            entries[table] = rows, new, taken
            problems += [f"{table} {number} is in only one of taken.sqlite and the catalog"
                         for number in sorted(set(new.values()) ^ (set(rows) - had))]
        used = {}
        for rows, _, _ in entries.values():
            for name, parent in rows.values():
                used.setdefault(parent, set()).add(compared(name))
        folders = entries["collection_folders"][2]
        for table, (rows, new, _) in entries.items():
            for album, number in new.items():
                own = library.albums.get(album % (1 << 64))
                if own is None or number not in rows:
                    problems.append(f"{table} {number} doesn't come from LightCraft")
                    continue
                name, parent = rows[number]
                wanted, path = cleaned(own["name"]), " > ".join(library.album_path(album % (1 << 64)))
                if parent != (None if own["parent"] is None else folders.get(signed(own["parent"]), "?")):
                    problems.append(f"{path} is in another folder in chidori")
                # A name that was taken gets a number.
                has_number = re.fullmatch(re.escape(wanted) + " [0-9]+", name) and compared(wanted) in used.get(parent, ())
                if name != wanted and not has_number:
                    problems.append(f"{path} is called {name} in chidori")
        self.add("Smart collections and their folders have the names and places that they have in LightCraft", problems)
        self.new_collections = entries["smart_collections"][1]

    def check_rules(self):
        """Works out which photos each smart collection has in LightCraft and in chidori, if this program knows its rules."""
        problems, not_checked, worked_out = [], [], 0
        reports = {collection["albumID"]: collection for collection in self.report["collections"]}
        earlier = dict(self.query("SELECT album_id, collection_id FROM earlier.collections"))
        there = self.numbers("SELECT id FROM after.smart_collections")
        albums = self.rules.albums
        known = {**{album: number for album, number in earlier.items() if number in there}, **self.new_collections}
        for album in albums:
            state = reports.get(album, {}).get("state")
            if signed(album) not in {**earlier, **self.new_collections} and (state != "refused" or not reports[album]["reasons"]):
                problems.append(f"{' > '.join(self.library.album_path(album))} is neither in chidori nor refused with a reason")
        if known:
            self.collect_what_chidori_knows()
        chidori = ChidoriRules(self)
        for album, number in sorted(known.items()):
            album %= 1 << 64
            if album not in albums:
                continue
            collection = reports.get(album)
            name = f"{' > '.join(self.library.album_path(album))} (number {number})"
            is_new = signed(album) in self.new_collections
            if collection is None or (collection["state"] == "new") != is_new or collection["id"] != number:
                problems.append(f"{name}: the report says something else about it than the catalog")
                continue
            try:
                shared, more, fewer, wrong, example = self.compare(self.rules.album(album, "c.lc_"), self.rules.album(album, "c."), chidori.collection(number))
            except Unknown as reason:
                # Then the takeover has compared it alone, or nobody has.
                if any(difference["reason"] == "wrongTranslation" for difference in collection["differences"]):
                    problems.append(f"{name}: its rules in chidori are wrong")
                else:
                    not_checked.append(f"{name}: {reason}, which this check doesn't know")
                continue
            except (ValueError, KeyError, TypeError) as error:
                # One of an earlier run can have been changed since, or use something that was deleted.
                (problems if is_new else not_checked).append(f"{name}: its rules in chidori can't be read: {error}")
                continue
            if any(difference["reason"] == "wrongTranslation" for difference in collection["differences"]) or wrong and is_new:
                problems.append(f"{name}: its rules in chidori are wrong" + (f" for {wrong} photos, such as {example}" if wrong else ""))
            elif wrong:
                not_checked.append(f"{name}: an earlier run took it, and its rules find other photos than LightCraft's by now ({wrong}). "
                                   "One of the two was changed since, or their keywords and folders")
            elif shared == 0:
                not_checked.append(f"{name}: no photo that both programs have is in it")
            else:
                worked_out += 1
            said = tuple(sum(difference[kind] for difference in collection["differences"]) for kind in ("more", "fewer"))
            if collection["isCompared"] and (*said, collection["comparedPhotos"]) != (more, fewer, shared):
                problems.append(f"{name}: the report says that chidori finds {said[0]} more and {said[1]} fewer of {collection['comparedPhotos']} photos, "
                                f"but it is {more} more and {fewer} fewer of {shared}")
        self.unchecked_collections = len(not_checked), len(known)
        self.add("The rules of the smart collections find the same as in LightCraft", problems, not_checked)

    def collect_what_chidori_knows(self):
        """For each photo that both programs have: what LightCraft knows about it (`lc_`), and what chidori knows."""
        texts = {}
        for key, number in self.keyword_ids.items():
            if number is not None:
                texts.setdefault(number, set()).add("|".join(key))

        def item_sets():
            item, numbers = None, set()
            for next_item, number in self.query("""SELECT item_id, keyword_id FROM after.media_item_keywords
                    WHERE item_id IN (SELECT item_id FROM matches) ORDER BY item_id"""):
                if next_item != item:
                    if item is not None:
                        yield item, numbers
                    item, numbers = next_item, set()
                numbers.add(number)
            if item is not None:
                yield item, numbers

        def rows():
            for item, numbers in item_sets():
                # LightCraft has no text for those that only chidori has, but they count.
                yield item, self.rules.keyword_set(set().union(*(texts.get(number, ()) for number in numbers)), len(numbers))

        self.db.execute("CREATE TEMP TABLE item_sets (item_id INTEGER PRIMARY KEY, keywords INTEGER)")
        self.db.executemany("INSERT INTO item_sets VALUES (?, ?)", list(rows()))
        none = self.rules.keyword_set(())
        self.db.executescript(f"""
            CREATE TEMP TABLE compared (item_id INTEGER, photo_id INTEGER, lc_label, lc_rejected, lc_stars, lc_keywords, lc_texts, is_hidden,
                label, rejected, stars, keywords, texts, PRIMARY KEY (item_id, photo_id)) WITHOUT ROWID;
            INSERT INTO compared SELECT m.item_id, m.photo_id, p.label, p.rejected, p.stars, p.keywords, p.texts, p.is_hidden,
                i.color_label, i.rating < 0, max(i.rating, 0), ifnull(s.keywords, {none}), m.texts
            FROM matches m JOIN photos p ON p.id = m.photo_id JOIN after.media_items i ON i.id = m.item_id
            LEFT JOIN item_sets s ON s.item_id = m.item_id;
            """)

    def compare(self, in_lightcraft, as_chidori_knows, in_chidori):
        """The number of photos in either of the two, and how many only chidori or only LightCraft has. Then for how many
        chidori's rules say something else than LightCraft's do about the same labels, keywords and paths."""
        try:
            shared, more, fewer, wrong, example = self.query(f"""
                SELECT count(*) FILTER (WHERE own OR theirs), count(*) FILTER (WHERE own AND NOT theirs), count(*) FILTER (WHERE theirs AND NOT own),
                    count(*) FILTER (WHERE own <> expected), min(item_id) FILTER (WHERE own <> expected)
                FROM (SELECT c.item_id, max({in_lightcraft} AND NOT c.is_hidden) AS theirs, max({as_chidori_knows}) AS expected, max({in_chidori}) AS own
                    FROM compared c CROSS JOIN after.media_items i ON i.id = c.item_id CROSS JOIN after.folders f ON f.id = i.folder_id
                    GROUP BY c.item_id)""").fetchone()
        except sqlite3.OperationalError as error:
            if "Expression tree is too large" in str(error):
                raise Unknown("it has too many rules")
            raise
        return shared, more, fewer, wrong, example and self.items(f"SELECT {example} AS id")[0]

    def check_taken(self):
        """Later runs believe taken.sqlite, and later checks believe it too: the one from before and what this run has done."""
        problems = []
        self.db.executescript("""
            CREATE TEMP TABLE noted (photo_id INTEGER PRIMARY KEY, item_id, file_size, path_check, aspects);
            INSERT INTO noted SELECT photo_id, item_id, file_size, path_check, aspects FROM earlier.photos;
            INSERT OR REPLACE INTO noted SELECT c.photo_id, c.item_id, p.size, p.path_check, ifnull(e.aspects, 0) | (c.aspects & n.aspects)
                FROM claims c JOIN now n ON n.item_id = c.item_id JOIN photos p ON p.id = c.photo_id
                LEFT JOIN earlier.photos e ON e.photo_id = c.photo_id WHERE c.aspects & n.aspects;
            """)
        columns = "photo_id, item_id, file_size, path_check, aspects"
        for one, other, what in (("noted", "taken.photos", "isn't noted as it was taken"), ("taken.photos", "noted", "is noted as something that wasn't taken")):
            problems += [f"{path or 'a photo'} (number {number % (1 << 64)} in LightCraft) {what}" for number, path in self.query(f"""
                SELECT d.photo_id, f.display_path || '/' || i.display_name FROM (SELECT {columns} FROM {one} EXCEPT SELECT {columns} FROM {other}) d
                LEFT JOIN after.media_items i ON i.id = d.item_id LEFT JOIN after.folders f ON f.id = i.folder_id ORDER BY 1""")]

        def compare(what, expected, noted):
            return [f"the {what} {name} isn't noted as it is" for name in sorted(set(expected) | set(noted), key=str)
                    if expected.get(name, self) != noted.get(name, self)]

        problems += compare("keyword", self.expected_keywords,
                            {bytes(path).decode(): number for path, number in self.query("SELECT path, keyword_id FROM taken.keywords")})
        problems += compare("name of the label", dict.fromkeys(self.expected_label_names), dict.fromkeys(self.numbers("SELECT label FROM taken.label_names")))
        folders = dict(self.query("SELECT id, display_path FROM after.folders"))
        problems += compare("label of the folder", {folders.get(number, number): 1 for number in self.expected_folders},
                            {folders.get(number, number): 1 for number in self.numbers("SELECT folder_id FROM taken.labeled_folders")})

        def collections(name):
            return {album: (number, json.loads(path), json.dumps(json.loads(rules), sort_keys=True)) for album, number, path, rules
                    in self.query(f"SELECT album_id, collection_id, path, rules FROM {name}.collections")}

        albums = self.library.albums
        expected = {album: (number, self.library.album_path(album % (1 << 64)), json.dumps(albums[album % (1 << 64)].get("smart"), sort_keys=True))
                    for album, number in self.new_collections.items() if album % (1 << 64) in albums}
        problems += compare("smart collection with LightCraft's number", {**expected, **collections("earlier")}, collections("taken"))
        # Whether the new ones are right is in `check_places`.
        noted = dict(self.query("SELECT album_id, folder_id FROM taken.collection_folders"))
        problems += [f"the folder {number} for collections isn't noted as it is" for album, number in
                     self.query("SELECT album_id, folder_id FROM earlier.collection_folders") if noted.get(album) != number]
        self.add("What is noted for later runs is what was decided, no more and no less", problems)

    def all(self):
        self.check_file()
        self.check_marks()
        self.check_rest()
        self.check_lost()
        self.read_library()
        self.match()
        self.check_keywords()
        self.check_photos()
        self.check_folders()
        self.check_places()
        self.check_rules()
        self.check_taken()
        return not any(result["problems"] for result in self.results)

    def headline(self, passed):
        if not passed:
            return "FAILED. The copy must not be put in place."
        unchecked, collections = self.unchecked_collections
        if unchecked:
            return (f"PASSED, BUT {unchecked} OF {collections} SMART COLLECTIONS WERE NOT CHECKED. They are listed below with the reason: "
                    "look at them in chidori. Everything else is right. The copy may be put in place.")
        if any(result["notChecked"] for result in self.results):
            return "PASSED, BUT NOT EVERYTHING WAS CHECKED. What wasn't is listed below. The copy may be put in place."
        return "PASSED. The copy may be put in place."


def checksum(file):
    digest = hashlib.sha256()
    with file.open("rb") as data:
        while part := data.read(1 << 22):
            digest.update(part)
    return digest.hexdigest()


def text_of(results, headline):
    lines = [headline]
    for result in results:
        problems, not_checked = result["problems"], result["notChecked"]
        lines.append(f"{'FAILED' if problems else 'NOT CHECKED COMPLETELY' if not_checked else 'ok'}: {result['title']}")
        lines += [f"    {visible(entry)}" for entry in problems[:10]]
        if len(problems) > 10:
            lines.append(f"    … and {len(problems) - 10} more, all in check.json")
        # All of these, because he has to look at them himself.
        lines += [f"    {visible(entry)}" for entry in not_checked]
    return "\n".join(lines) + "\n"


def main():
    if len(sys.argv) != 2 or sys.argv[1].startswith("-"):
        print(__doc__)
        return 2
    run = pathlib.Path(sys.argv[1])
    needed = [name for name in FILES[:-1] + ("report.json",) if not (run / name).is_file()]
    if needed:
        print(f"Nothing was checked: {', '.join(needed)} isn't in {run}. Name the folder of a run, such as run-1, or make a new run.")
        return 2
    # First, so that an answer from before never counts for other files.
    answer = run / "check.json"
    answer.unlink(missing_ok=True)
    files = {name: checksum(run / name) for name in FILES if (run / name).exists()}
    check = Check(run)
    passed = check.all()
    text = text_of(check.results, check.headline(passed))
    (run / "check.txt").write_text(text, "utf-8")
    answer.write_text(json.dumps({"passed": passed, "files": files, "checks": check.results}, ensure_ascii=False, indent=1), "utf-8")
    print(text, end="")
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
