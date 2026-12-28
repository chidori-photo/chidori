#!/usr/bin/env python3
"""Tests how check.py finds out what chidori calls a file (#970). `just test --filter CleanNamesTests` runs it too.

What it says about whole runs is tested in Tests/CleanNamesTests.
"""
import json
import pathlib
import sqlite3
import unittest

from check import Before, Unsure, has_made_up_name, is_hidden

A, B, C = (letter * 32 for letter in (b"a", b"b", b"c"))


def file(name, size=1, ms=5000, digest=None):
    number = file.next = getattr(file, "next", 0) + 1
    return {"name": name, "kind": "file", "size": size, "time": ms * 1000000 + 300, "inode": number, "hash": digest and digest.hex()}


def folder(name):
    return {"name": name, "kind": "folder", "size": 0, "time": 0, "inode": 0}


class FindingItems(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:")
        self.db.executescript("""
            ATTACH ':memory:' AS before;
            CREATE TABLE before.folders (id INTEGER PRIMARY KEY, parent_id, display_name, is_missing DEFAULT 0);
            CREATE TABLE before.media_items (id INTEGER PRIMARY KEY, folder_id, display_name, file_size, modified_at, quick_hash, is_missing DEFAULT 0);
            INSERT INTO before.folders (id, display_name) VALUES (1, 'library');
            """)

    def add_folder(self, name, parent=1):
        return self.db.execute("INSERT INTO before.folders (parent_id, display_name) VALUES (?, ?)", (parent, name)).lastrowid

    def add_item(self, name, size=1, ms=5000, digest=None, parent=1, missing=0):
        return self.db.execute(
            "INSERT INTO before.media_items (folder_id, display_name, file_size, modified_at, quick_hash, is_missing) VALUES (?, ?, ?, ?, ?, ?)",
            (parent, name, size, ms, digest, missing)).lastrowid

    def expect_unsure(self, function, *arguments):
        with self.assertRaises(Unsure):
            function(*arguments)

    def test_by_name(self):
        first, second = self.add_item("a\uf022.jpg"), self.add_item("B.jpg")
        before = Before(self.db, {b"": [file("a:.jpg"), file("b.jpg")]})
        self.assertEqual([before.item(b"", b"a:.jpg"), before.item(b"", b"b.jpg")], [first, second])
        self.expect_unsure(before.item, b"", b"gone.jpg")

    def test_a_name_with_another_size_or_time(self):
        self.add_item("a.jpg", size=2)
        self.add_item("b.jpg", ms=6000)
        before = Before(self.db, {b"": [file("a.jpg"), file("b.jpg")]})
        self.expect_unsure(before.item, b"", b"a.jpg")
        self.expect_unsure(before.item, b"", b"b.jpg")

    def test_a_name_with_other_contents(self):
        first = self.add_item("a.jpg", digest=A)
        self.add_item("b.jpg", digest=A)
        before = Before(self.db, {b"": [file("a.jpg", digest=A), file("b.jpg", digest=B)]})
        self.assertEqual(before.item(b"", b"a.jpg"), first)
        self.expect_unsure(before.item, b"", b"b.jpg")

    def test_what_the_share_shows(self):
        inside = self.add_folder("in\uf022it")
        self.add_item("a\uf027.jpg", parent=inside)
        # This one was replaced meanwhile, so nobody knows whether its name is the same.
        self.add_item("b\uf021.jpg", size=2, parent=inside)
        listed = {b"": [folder("in:it"), folder("lost")], b"in:it": [file("a|.jpg"), file("b?.jpg")], b"elsewhere": []}
        before = Before(self.db, listed)
        self.assertEqual([before.shown(name) for name in ("plain", "1:2|3")], ["plain", "1\uf0222\uf0273"])
        self.expect_unsure(before.shown, "b?")
        self.expect_unsure(before.shown, 'b"')
        # It can't be both.
        self.add_item("c\uf020.jpg", parent=inside)
        listed[b"in:it"].append(file("c|.jpg"))
        self.expect_unsure(Before(self.db, listed).shown, "a|")

    def test_what_chidori_never_shows(self):
        self.assertTrue(all(map(is_hidden, (b".a.jpg", b"._a.jpg", b"@eaDir", b"Thumbs.db", b"#recycle", b"lost+found"))))
        self.assertFalse(any(map(is_hidden, (b"a.jpg", b" .a.jpg", b"eaDir", b"\xff"))))

    def test_what_the_share_has_a_made_up_name_for(self):
        examples = json.loads(pathlib.Path(__file__).with_name("shown-names.json").read_text("utf-8"))
        self.assertEqual([name for name in examples["made up"] if not has_made_up_name(name.encode())], [])
        self.assertEqual([name for name in examples["as they are"] if has_made_up_name(name.encode())], [])
        self.assertTrue(has_made_up_name(b"\xff"))

    def test_by_size_and_second(self):
        first, second = self.add_item("A~1.JPG", ms=5400), self.add_item("B~1.JPG", ms=6000)
        before = Before(self.db, {b"": [file("a:.jpg"), file("b:.jpg", ms=6000)]})
        self.assertEqual([before.item(b"", b"a:.jpg"), before.item(b"", b"b:.jpg")], [first, second])

    def test_two_that_look_the_same(self):
        self.add_item("A~1.JPG")
        self.add_item("B~1.JPG")
        before = Before(self.db, {b"": [file("a:.jpg"), file("b:.jpg")]})
        self.expect_unsure(before.item, b"", b"a:.jpg")
        self.expect_unsure(Before(self.db, {b"": [file("a:.jpg")]}).item, b"", b"a:.jpg")

    def test_one_item_for_two_files(self):
        self.add_item("A~1.JPG")
        self.expect_unsure(Before(self.db, {b"": [file("a:.jpg"), file("b:.jpg")]}).item, b"", b"a:.jpg")

    def test_by_contents(self):
        first, second, last = self.add_item("A~1.JPG", digest=A), self.add_item("B~1.JPG", digest=B), self.add_item("C~1.JPG")
        before = Before(self.db, {b"": [file("c:.jpg", digest=C), file("b:.jpg", digest=B), file("a:.jpg", digest=A)]})
        self.assertEqual([before.item(b"", name) for name in (b"a:.jpg", b"b:.jpg", b"c:.jpg")], [first, second, last])

    def test_other_contents(self):
        self.add_item("A~1.JPG", digest=A)
        self.expect_unsure(Before(self.db, {b"": [file("b:.jpg", digest=B)]}).item, b"", b"b:.jpg")

    def test_by_the_exact_time(self):
        first, second = self.add_item("A~1.JPG", ms=5100), self.add_item("B~1.JPG", ms=5200)
        before = Before(self.db, {b"": [file("b:.jpg", ms=5200), file("a:.jpg", ms=5100)]})
        self.assertEqual([before.item(b"", b"a:.jpg"), before.item(b"", b"b:.jpg")], [first, second])
        # But not against the contents.
        self.add_item("C~1.JPG", ms=9100, digest=A)
        self.expect_unsure(Before(self.db, {b"": [file("c:.jpg", ms=9100, digest=B)]}).item, b"", b"c:.jpg")

    def test_what_chidori_doesnt_know(self):
        self.add_item("a.jpg")
        self.add_item("gone.jpg", missing=1)
        listed = {b"": [file("a.jpg"), file("notes: 1.txt"), folder("new")], b"new": [file("x.jpg")]}
        before = Before(self.db, listed)
        self.assertIsNone(before.item(b"", b"notes: 1.txt"))
        self.assertIsNone(before.folder(b"new"))
        self.assertIsNone(before.item(b"new", b"x.jpg"))
        # Another item is left over, so it may be this file.
        self.add_item("lost.jpg", size=9)
        self.expect_unsure(Before(self.db, listed).item, b"", b"notes: 1.txt")

    def test_folders(self):
        plain, first, second = self.add_folder("plain"), self.add_folder("DAY1~1"), self.add_folder("DAY2~1")
        self.add_item("1.jpg", parent=first)
        self.add_folder("deep", parent=second)
        listed = {b"": [folder("plain"), folder("Day: 1"), folder("Day: 2")], b"Day: 1": [file("1.jpg")], b"Day: 2": [folder("deep")]}
        before = Before(self.db, listed)
        self.assertEqual([before.folder(name) for name in (b"plain", b"Day: 1", b"Day: 2")], [plain, first, second])
        self.expect_unsure(before.folder, b"gone")

    def test_folders_that_nobody_can_tell_apart(self):
        first = self.add_folder("DAY1~1")
        self.add_item("1.jpg", parent=first)
        both = {b"": [folder("Day: 1"), folder("Day: 2")], b"Day: 1": [file("1.jpg")], b"Day: 2": [file("1.jpg")]}
        self.expect_unsure(Before(self.db, both).folder, b"Day: 1")
        # Nothing of what chidori knows is in it, or chidori knows nothing in it.
        self.expect_unsure(Before(self.db, {b"": [folder("Day: 1")], b"Day: 1": [file("1.jpg", size=2)]}).folder, b"Day: 1")
        self.db.execute("DELETE FROM before.media_items")
        self.expect_unsure(Before(self.db, both).folder, b"Day: 1")


if __name__ == "__main__":
    unittest.main()
