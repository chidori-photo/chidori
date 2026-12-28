#!/usr/bin/env python3
"""Tests the program for the NAS (#970) with made-up files, in memory and in temporary folders.

`just test --filter CleanNamesTests` runs it too. macOS's disk ignores case and refuses names that are no
text, so there some tests only run in memory. On Linux, all of them also run on the disk.
"""
import contextlib
import ctypes
import errno
import io
import json
import os
import shutil
import stat
import tempfile
import unittest

import clean_names
from clean_names import FILE, FOLDER, OTHER, NotSupported, Seen, Stop, dumped, join, raw, shown

# The same name in two forms: composed, and with the mark as a character of its own.
COMPOSED, DECOMPOSED = "\u304c.jpg".encode(), "\u304b\u3099.jpg".encode()


class Interrupted(BaseException):
    """The power is cut. No `except Exception` stops that."""


class MemoryFiles(clean_names.Files):
    """A disk as on the NAS, where names are any bytes and case counts."""

    def __init__(self):
        self.after = lambda change: None
        self.exclusive = True
        self.nodes, self.children, self.next = {1: Seen(FOLDER, 0, 0, 1)}, {1: {}}, 2
        self.data = {}

    def find(self, path):
        number = 1
        for part in path.strip(b"/").split(b"/"):
            if part:
                number = self.children.get(number, {}).get(part)
        return number

    def place(self, path):
        folder, _, name = path.rpartition(b"/")
        return self.children[self.find(folder)], name

    def make(self, path, data=None, time=0, kind=None):
        children, name = self.place(path)
        number, self.next = self.next, self.next + 1
        self.nodes[number] = Seen(kind or (FOLDER if data is None else FILE), len(data or b""), time, number)
        if data is None:
            self.children[number] = {}
        self.data[number] = data
        children[name] = number

    def look(self, path):
        return self.nodes.get(self.find(path))

    def names(self, folder):
        number = self.find(folder)
        return list(self.children[number]) if number in self.children else None

    def fingerprint(self, path):
        return self.data[self.find(path)].hex()

    def add(self, number, new):
        children, name = self.place(new)
        if name in children:
            raise FileExistsError(errno.EEXIST, "File exists")
        children[name] = number

    def rename_if_free(self, old, new):
        if not self.exclusive:
            raise NotSupported()
        self.add(self.find(old), new)
        children, name = self.place(old)
        del children[name]
        self.after("renamed")

    def link(self, old, new):
        self.add(self.find(old), new)
        self.after("linked")

    def unlink(self, path):
        children, name = self.place(path)
        del children[name]
        self.after("unlinked")

    def rename_folder(self, old, new):
        # As POSIX has it: a folder replaces an empty one without a word.
        children, name = self.place(new)
        there = children.pop(name, None)
        if there is not None and (there not in self.children or self.children[there]):
            children[name] = there
            raise OSError(errno.ENOTEMPTY, "Directory not empty")
        self.add(self.find(old), new)
        children, name = self.place(old)
        del children[name]
        self.after("renamed")

    def flush(self, folder):
        assert os.path.isdir(folder) or self.names(folder) is not None
        self.after("flushed")


class DiskFiles(clean_names.Files):
    def make(self, path, data=None, time=0, kind=None):
        if kind == OTHER:
            os.symlink(b"somewhere", path)
        elif data is None:
            os.mkdir(path)
        else:
            with open(path, "xb") as file:
                file.write(data)
            os.utime(path, ns=(time, time))


class Case(unittest.TestCase):
    def setUp(self):
        self.base = os.path.realpath(tempfile.mkdtemp(prefix="chidori-clean-names-"))
        self.addCleanup(shutil.rmtree, self.base)
        self.new_disk()

    def new_disk(self):
        """An empty library, on a disk like the last one."""
        self.files = MemoryFiles()
        self.root = b"/library"
        self.files.make(self.root)
        self.log = os.path.join(tempfile.mkdtemp(dir=self.base), "names.log")

    def make(self, path, data=None, **more):
        self.files.make(join(self.root, path), data, **more)

    def tree(self, folder=b""):
        """Everything in the library, by its path, with the file's own number and contents."""
        found = {}
        for name in self.files.names(join(self.root, folder)):
            path = join(folder, name)
            seen = self.files.look(join(self.root, path))
            found[path] = (seen.kind, seen.inode, seen.kind == FILE and (seen.size, seen.time, self.files.fingerprint(join(self.root, path))))
            if seen.kind == FOLDER:
                found.update(self.tree(path))
        return found

    def renames(self, *entries):
        """What the program on the Mac writes, for (folder, old name, new name)."""
        path, lines = os.path.join(os.path.dirname(self.log), "renames.jsonl"), []
        for number, (parent, old, new) in enumerate(entries, 1):
            seen = self.files.look(join(self.root, parent, old))
            lines.append({"n": number, "folder": seen.kind == FOLDER, "in": shown(parent), "old": shown(old), "new": shown(new),
                          "size": seen.size, "time": seen.time, "inode": seen.inode})
        if os.path.exists(path):
            os.remove(path)
        clean_names.write_lines(path, clean_names.RENAMES, {"root": shown(self.root), "run": "1"}, lines)
        return path

    def call(self, function, *arguments):
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            result = function(self.files, *arguments)
        self.output = output.getvalue()
        return result

    def rename(self, renames, really=True):
        return self.call(clean_names.run_renames, renames, self.log, really)

    def undo(self, really=True):
        return self.call(clean_names.undo, self.log, really)

    def noted(self):
        with open(self.log, "rb") as file:
            return [json.loads(line.decode()) for line in file]

    def lines(self):
        with open(self.log, "rb") as file:
            return [line for line in file if line.endswith(b"\n")]

    def interrupt(self, step, function, *arguments):
        """Ends the program after so many changes. False if it came to its end before."""
        count = [0]

        def after(change):
            count[0] += 1
            if count[0] == step:
                raise Interrupted()

        self.files.after = after
        try:
            function(*arguments)
            return False
        except Interrupted:
            return True
        finally:
            self.files.after = lambda change: None

    def need(self, *names):
        """Skips on a disk that can't have these names in one folder."""


class Rules(Case):
    """What has to be so on every disk, whatever it can do."""

    def nested(self):
        """A file in a folder in a folder, all three with new names, and things that have to stay."""
        self.make(b"a  b")
        self.make(b"a  b/c .")
        self.make(b"a  b/c ./1  2.jpg", b"one", time=1500)
        self.make(b"a  b/c ./stays.jpg", b"stays")
        self.make(b"a  b/3 .jpg", b"three")
        self.make(b"4  5.jpg", b"four")
        return self.renames(
            (b"", b"a  b", b"a b"), (b"a  b", b"c .", b"c"), (b"a  b/c .", b"1  2.jpg", b"1 2.jpg"), (b"a  b", b"3 .jpg", b"3.jpg"),
            (b"", b"4  5.jpg", b"4 5.jpg"))

    NEW_PATHS = {b"a  b": b"a b", b"a  b/c .": b"a b/c", b"a  b/c ./1  2.jpg": b"a b/c/1 2.jpg", b"a  b/c ./stays.jpg": b"a b/c/stays.jpg",
                 b"a  b/3 .jpg": b"a b/3.jpg", b"4  5.jpg": b"4 5.jpg"}

    def test_a_dry_run_changes_nothing_and_says_the_same(self):
        renames = self.nested()
        before = self.tree()
        self.assertEqual(self.rename(renames, really=False), 0)
        self.assertIn("5 renamed, 0 not", self.output)
        self.assertEqual(self.tree(), before)
        self.assertFalse(os.path.exists(self.log))
        self.rename(renames)
        self.assertIn("5 renamed, 0 not", self.output)
        after = self.tree()
        self.undo(really=False)
        self.assertIn("5 taken back, 0 not", self.output)
        self.assertEqual(self.tree(), after)
        self.assertEqual(self.noted()[-1], {"state": "all renamed"})

    def test_everything_gets_its_name_and_only_that(self):
        renames = self.nested()
        before = self.tree()
        self.rename(renames)
        self.assertEqual(self.tree(), {self.NEW_PATHS[path]: seen for path, seen in before.items()})
        self.undo()
        self.assertEqual(self.tree(), before)
        with self.assertRaises(Stop):
            self.rename(renames)

    def test_after_an_interruption_at_any_step_it_goes_on_or_back(self):
        step, interrupted = 0, True
        while interrupted:
            step += 1
            # Also if it fails.
            interrupted = False
            for way in ("on", "back"):
                for cut in (0, 1, 9):
                    with self.subTest(step=step, way=way, cut=cut):
                        self.new_disk()
                        renames = self.nested()
                        before = self.tree()
                        interrupted = self.interrupt(step, self.rename, renames)
                        if interrupted and cut:
                            # Of the last line, only a part came to the disk.
                            size = os.path.getsize(self.log)
                            if self.noted()[-1].get("state") == "renaming" and self.tree() != before:
                                # This line was on the disk before anything was renamed.
                                continue
                            os.truncate(self.log, max(size - cut, 0))
                        if way == "on":
                            self.rename(renames)
                            self.assertEqual(self.tree(), {self.NEW_PATHS[path]: seen for path, seen in before.items()})
                            self.assertEqual(self.noted()[-1], {"state": "all renamed"})
                        elif self.lines():
                            self.undo(really=False)
                            self.assertIn(", 0 not", self.output)
                            self.undo()
                            self.assertEqual(self.tree(), before)
        self.assertGreater(step, 15)

    def test_going_back_can_be_interrupted_at_any_step(self):
        step, interrupted = 0, True
        while interrupted:
            step += 1
            # Also if it fails.
            interrupted = False
            with self.subTest(step=step):
                self.new_disk()
                renames = self.nested()
                before = self.tree()
                self.rename(renames)
                interrupted = self.interrupt(step, self.undo)
                self.undo(really=False)
                self.assertIn(", 0 not", self.output)
                self.undo()
                self.assertEqual(self.tree(), before)
                self.assertEqual(self.noted()[-1], {"state": "all undone"})
        self.assertGreater(step, 15)

    def test_going_back_after_a_part(self):
        renames = self.nested()
        before = self.tree()
        self.interrupt(8, self.rename, renames)
        self.assertNotEqual(self.tree(), before)
        self.undo()
        self.assertEqual(self.tree(), before)

    def test_the_note_is_on_the_disk_before_and_the_name_before_the_next_note(self):
        self.make(b"1 .jpg", b"one")
        self.make(b"f ")
        changes = []
        renames = self.renames((b"", b"1 .jpg", b"1.jpg"), (b"", b"f ", b"f"))
        self.files.after = changes.append
        self.rename(renames)
        names = ["linked", "unlinked"] if "Links" in type(self).__name__ else ["renamed"]
        self.assertEqual(changes, ["noted", "flushed", "noted"] + names + ["flushed", "noted", "noted", "renamed", "flushed", "noted", "noted"])

    def test_a_name_that_is_taken_stays(self):
        self.need("ä.jpg".encode(), "Ä.jpg".encode())
        for new, there in ((b"1.jpg", b"1.jpg"), (b"a.jpg", b"A.JPG"), (COMPOSED, DECOMPOSED), (DECOMPOSED, COMPOSED), ("ß".encode(), b"SS")):
            for is_folder in (False, True):
                with self.subTest(there=there, is_folder=is_folder):
                    self.new_disk()
                    self.make(b"old", None if is_folder else b"old")
                    self.make(there, b"there")
                    renames, before = self.renames((b"", b"old", new)), self.tree()
                    self.assertEqual(self.rename(renames, really=False), 1)
                    self.assertEqual(self.rename(renames), 1)
                    self.assertIn("the new name is taken", self.output)
                    self.assertEqual(self.tree(), before)
                    self.undo()
                    self.assertEqual(self.tree(), before)

    def test_of_two_that_want_one_name_the_second_stays(self):
        self.make(b"a .jpg", b"one")
        self.make(b"a  .jpg", b"two")
        renames = self.renames((b"", b"a .jpg", b"a.jpg"), (b"", b"a  .jpg", b"a.jpg"))
        self.assertEqual(self.rename(renames, really=False), 1)
        self.assertEqual(self.rename(renames), 1)
        self.assertEqual(sorted(self.tree()), [b"a .jpg", b"a.jpg"])

    def test_names_that_differ_only_by_case(self):
        self.need(b"a .jpg", b"A .jpg")
        self.make(b"a .jpg", b"small")
        self.make(b"A .jpg", b"large")
        self.make(b"B.jpg", b"b")
        before = self.tree()
        renames = self.renames((b"", b"A .jpg", b"A.jpg"), (b"", b"B.jpg", b"b.jpg"))
        self.assertEqual(self.rename(renames), 0)
        self.assertEqual(self.tree(), {b"a .jpg": before[b"a .jpg"], b"A.jpg": before[b"A .jpg"], b"b.jpg": before[b"B.jpg"]})
        self.undo()
        self.assertEqual(self.tree(), before)

    def test_japanese_names_keep_their_form(self):
        self.need(b"1 " + COMPOSED, b"1 " + DECOMPOSED)
        self.make(b"1 " + COMPOSED, b"composed")
        self.make(b"1 " + DECOMPOSED, b"decomposed")
        before = self.tree()
        self.rename(self.renames((b"", b"1 " + COMPOSED, b"1" + COMPOSED), (b"", b"1 " + DECOMPOSED, b"2" + DECOMPOSED)))
        self.assertEqual(self.tree(), {b"1" + COMPOSED: before[b"1 " + COMPOSED], b"2" + DECOMPOSED: before[b"1 " + DECOMPOSED]})
        self.undo()
        self.assertEqual(self.tree(), before)

    def test_bytes_that_are_no_text(self):
        self.need(b"\xff.jpg")
        self.make(b"f\xe9")
        self.make(b"f\xe9/a\xff.jpg", b"one")
        before = self.tree()
        self.rename(self.renames((b"", b"f\xe9", b"f"), (b"f\xe9", b"a\xff.jpg", b"a.jpg")))
        self.assertEqual(self.tree(), {b"f": before[b"f\xe9"], b"f/a.jpg": before[b"f\xe9/a\xff.jpg"]})
        self.undo()
        self.assertEqual(self.tree(), before)

    def test_what_changed_since_the_list_stays(self):
        changes = {
            "size": (b"longer", 5), "time": (b"old", 6),
        }
        for name, (data, time) in changes.items():
            with self.subTest(name):
                self.new_disk()
                self.make(b"a .jpg", b"old", time=5)
                self.make(b"b .jpg", b"old", time=5)
                renames = self.renames((b"", b"a .jpg", b"a.jpg"), (b"", b"b .jpg", b"b.jpg"))
                self.rewrite(b"a .jpg", data, time)
                self.assertEqual(self.rename(renames, really=False), 1)
                self.assertEqual(self.rename(renames), 1)
                self.assertIn("it was changed since it was listed", self.output)
                self.assertEqual(sorted(self.tree()), [b"a .jpg", b"b.jpg"])

    def rewrite(self, path, data, time):
        """The same file with something else in it."""
        number = self.files.find(join(self.root, path))
        self.files.nodes[number], self.files.data[number] = Seen(FILE, len(data), time, number), data

    def test_what_isnt_there_anymore_or_something_else(self):
        self.make(b"a .jpg", b"old")
        self.make(b"b .jpg", b"old")
        self.make(b"c .jpg", b"old")
        renames = self.renames((b"", b"a .jpg", b"a.jpg"), (b"", b"b .jpg", b"b.jpg"), (b"", b"c .jpg", b"c.jpg"))
        # Made before the first is gone, because Linux gives the number of a deleted file to the next one.
        self.make(b"another", b"old")
        for name in (b"a .jpg", b"b .jpg", b"c .jpg"):
            self.files.unlink(join(self.root, name))
        self.files.link(join(self.root, b"another"), join(self.root, b"b .jpg"))
        self.make(b"c .jpg", kind=OTHER)
        before = self.tree()
        self.assertEqual(self.rename(renames), 3)
        for reason in ("it isn't there", "another one has its name now", "it is something else now"):
            self.assertIn(reason, self.output)
        self.assertEqual(self.tree(), before)

    def test_a_name_that_is_taken_at_the_very_moment_is_not_replaced(self):
        for is_folder in (False, True):
            with self.subTest(is_folder=is_folder):
                self.new_disk()
                self.make(b"old", None if is_folder else b"old")
                renames, before = self.renames((b"", b"old", b"new")), self.tree()

                def someone(change):
                    if change == "noted" and self.noted()[-1].get("state") == "renaming" and not self.files.look(join(self.root, b"new")):
                        self.make(b"new", b"there")

                self.files.after = someone
                self.assertEqual(self.rename(renames), 1)
                self.files.after = lambda change: None
                self.assertEqual({**self.tree(), b"new": None}, {**before, b"new": None})
                self.assertEqual(self.tree()[b"new"][2][0], 5)
                self.assertEqual(self.rename(renames), 1)
                self.assertEqual(self.undo(), 0)
                self.assertEqual(self.tree()[b"new"][2][0], 5)

    def test_going_back_replaces_nothing_and_does_the_rest(self):
        renames = self.nested()
        before = self.tree()
        self.rename(renames)
        self.make(b"a  b", b"someone's")
        self.assertEqual(self.undo(really=False), 1)
        self.assertEqual(self.undo(), 1)
        tree = self.tree()
        self.assertEqual({path.replace(b"a b", b"a  b", 1) for path in tree}, set(before))
        self.assertEqual(tree[b"a b/c ./1  2.jpg"], before[b"a  b/c ./1  2.jpg"])
        # Once the name is free, the rest can go back too.
        self.files.unlink(join(self.root, b"a  b"))
        self.assertEqual(self.undo(), 0)
        self.assertEqual(self.tree(), before)

    def test_a_changed_file_goes_back_too(self):
        self.make(b"a .jpg", b"old")
        self.rename(self.renames((b"", b"a .jpg", b"a.jpg")))
        self.rewrite(b"a.jpg", b"longer", 7)
        self.assertEqual(self.undo(), 0)
        self.assertEqual(self.tree()[b"a .jpg"][2][0], 6)

    def test_names_that_lead_elsewhere_are_refused(self):
        for new in (b"", b".", b"..", b"../a.jpg", b"a\0", b"x" * 256):
            with self.subTest(new=new):
                self.new_disk()
                self.make(b"a .jpg", b"old")
                before = self.tree()
                self.assertEqual(self.rename(self.renames((b"", b"a .jpg", new))), 1)
                self.assertEqual(self.tree(), before)

    def test_a_log_is_for_one_list_and_one_run(self):
        self.make(b"a .jpg", b"old")
        self.make(b"b .jpg", b"old")
        self.rename(self.renames((b"", b"a .jpg", b"a.jpg")))
        with self.assertRaises(Stop):
            self.rename(self.renames((b"", b"b .jpg", b"b.jpg")))
        first = clean_names.Log(self.files, self.log, None, True)
        with self.assertRaises(Stop):
            self.undo()
        first.close()
        with self.assertRaises(Stop):
            self.call(clean_names.undo, self.log + "2", True)
        self.assertFalse(os.path.exists(self.log + "2"))
        with open(self.log + "3", "wb") as file:
            file.write(b"something of someone")
        with self.assertRaises(Stop):
            self.call(clean_names.undo, self.log + "3", True)
        self.assertEqual(os.path.getsize(self.log + "3"), 20)

    def test_a_file_of_someone_else_is_no_log(self):
        self.make(b"a .jpg", b"old")
        renames = self.renames((b"", b"a .jpg", b"a.jpg"))
        for data in (b"something of someone", b'{"state":"all renamed"}\n'):
            with open(self.log, "wb") as file:
                file.write(data)
            for function in (lambda: self.rename(renames), self.undo):
                with self.assertRaisesRegex(Stop, "isn't a log of this program"):
                    function()
            with open(self.log, "rb") as file:
                self.assertEqual(file.read(), data)
        self.assertEqual(list(self.tree()), [b"a .jpg"])

    def test_what_is_deepest_comes_first(self):
        # So each path in the log is the one that was there at that moment.
        self.rename(self.nested())
        paths = [raw(line["in"]) for line in self.noted() if line.get("state") == "renaming"]
        self.assertEqual(paths, [b"a  b/c .", b"a  b", b"a  b", b"", b""])

    def one_and_others(self):
        """A file and a folder that somebody or the system is in the way of, and one of each beside them."""
        self.make(b"f ")
        self.make(b"f /a .jpg", b"old")
        self.make(b"f /b .jpg", b"other")
        self.make(b"g ")
        self.make(b"g /c .jpg", b"deep")
        return self.renames((b"", b"f ", b"f"), (b"f ", b"a .jpg", b"a.jpg"), (b"f ", b"b .jpg", b"b.jpg"), (b"", b"g ", b"g"),
                            (b"g ", b"c .jpg", b"c.jpg"))

    def once(self, moment, action):
        """Somebody does something right after a step."""
        def after(change):
            if moment(change):
                self.files.after = lambda change: None
                action()

        self.files.after = after

    def write_as_someone(self, path):
        """As a program that saves a file does it: a new file takes the place of what is there."""
        self.make(b"someone's", b"someone's")
        if self.files.look(join(self.root, path)):
            self.files.unlink(join(self.root, path))
        self.files.link(join(self.root, b"someone's"), join(self.root, path))
        self.files.unlink(join(self.root, b"someone's"))

    def is_someones(self, path):
        seen = self.files.look(join(self.root, path))
        return seen is not None and seen.size == 9

    def test_what_takes_the_old_name_right_after_stays_and_both_ways_end(self):
        last = "unlinked" if "Links" in type(self).__name__ else "renamed"
        for step in {"linked", "unlinked", "renamed"} if last == "unlinked" else {last}:
            # The first change is about the first file.
            for is_interrupted in (False, True):
                with self.subTest(step=step, is_interrupted=is_interrupted):
                    self.new_disk()
                    renames = self.one_and_others()
                    old = b"g " if step == "renamed" and last == "unlinked" else b"f /a .jpg"
                    before = self.tree()

                    def someone():
                        self.write_as_someone(old)
                        if is_interrupted:
                            raise Interrupted()

                    self.once(lambda change: change == step and (old != b"g " or self.files.look(join(self.root, b"g"))), someone)
                    if is_interrupted:
                        with self.assertRaises(Interrupted):
                            self.rename(renames)
                    self.assertEqual(self.rename(renames), 0)
                    self.assertEqual(self.noted()[-1], {"state": "all renamed"})
                    self.assertTrue(self.is_someones(old.replace(b"f ", b"f")))
                    self.assertEqual(sorted(path for path in self.tree() if path not in (b"f/a .jpg", b"g ")),
                                     [b"f", b"f/a.jpg", b"f/b.jpg", b"g", b"g/c.jpg"])
                    # Only this one can't go back, as long as the other is there.
                    self.assertEqual(self.undo(really=False), 1)
                    self.assertEqual(self.undo(), 1)
                    self.assertEqual(self.noted()[-1], {"state": "all undone"})
                    self.assertTrue(self.is_someones(old))
                    self.files.unlink(join(self.root, old))
                    self.assertEqual(self.undo(), 0)
                    self.assertEqual(self.tree(), before)

    def test_what_takes_the_new_name_right_after_stays_and_both_ways_end(self):
        renames = self.one_and_others()
        before = self.tree()
        with_links = "Links" in type(self).__name__
        self.once(lambda change: change == ("linked" if with_links else "renamed"), lambda: self.write_as_someone(b"f /a.jpg"))
        self.assertEqual(self.rename(renames), 1)
        self.assertIn("somebody has moved or replaced it", self.output)
        self.assertEqual(self.noted()[-1], {"state": "all renamed"})
        self.assertEqual(self.rename(renames), 1)
        self.assertEqual(self.undo(), 0)
        self.assertTrue(self.is_someones(b"f /a.jpg"))
        if not with_links:
            # The other program has replaced the file itself.
            del before[b"f /a .jpg"]
        self.assertEqual({path: seen for path, seen in self.tree().items() if path != b"f /a.jpg"}, before)

    def test_what_takes_the_old_name_right_before_isnt_renamed(self):
        renames = self.one_and_others()
        self.once(lambda change: change == "noted" and self.noted()[-1].get("state") == "renaming", lambda: self.write_as_someone(b"f /a .jpg"))
        self.assertEqual(self.rename(renames), 1)
        self.assertIn("another one has its name now", self.output)
        self.assertTrue(self.is_someones(b"f/a .jpg"))
        self.assertEqual(self.undo(), 0)
        self.assertTrue(self.is_someones(b"f /a .jpg"))

    def test_going_back_removes_nothing_of_someone(self):
        renames = self.one_and_others()
        self.rename(renames)
        self.assertTrue(self.interrupt(3, self.undo))
        self.assertEqual(self.noted()[-1]["state"], "undoing")
        self.write_as_someone(b"g")
        self.assertEqual(self.undo(), 0)
        self.assertTrue(self.is_someones(b"g"))
        self.assertEqual(self.noted()[-1], {"state": "all undone"})

    def test_a_folder_that_goes_away_doesnt_stop_either_way(self):
        for step in (2, 4):
            with self.subTest(step=step):
                self.new_disk()
                renames = self.one_and_others()
                self.interrupt(step, self.rename, renames)
                self.files.rename_folder(join(self.root, b"f "), join(self.root, b"away"))
                if step == 2:
                    self.rename(renames)
                    self.assertEqual(self.noted()[-1], {"state": "all renamed"})
                self.undo(really=False)
                self.undo()
                self.assertEqual(self.noted()[-1], {"state": "all undone"})
                self.assertIn(b"g /c .jpg", self.tree())

    def test_a_folder_that_nobody_may_read_doesnt_stop_either_way(self):
        # Before and after the first file in it has its new name, which nobody can see then.
        for step in (3, 4):
            with self.subTest(step=step):
                self.new_disk()
                renames = self.one_and_others()
                before = self.tree()
                self.interrupt(step, self.rename, renames)
                folder = join(self.root, b"f ")
                for function in ("names", "look"):
                    def refusing(path, call=getattr(self.files, function), closed=folder + (b"/" if function == "look" else b"")):
                        if path.startswith(closed):
                            raise PermissionError(errno.EACCES, os.strerror(errno.EACCES), path)
                        return call(path)

                    setattr(self.files, function, refusing)
                self.assertEqual(self.rename(renames), 2)
                self.assertIn("because the system says: " + os.strerror(errno.EACCES), self.output)
                self.assertEqual(self.noted()[-1], {"state": "all renamed"})
                del self.files.names, self.files.look
                self.assertEqual(self.undo(), 0)
                self.assertEqual(self.tree(), before)

    def test_an_old_name_that_leads_to_the_file_again_is_enough_for_going_back(self):
        self.make(b"a .jpg", b"old")
        self.make(b"b .jpg", b"other")
        before = self.tree()
        self.rename(self.renames((b"", b"a .jpg", b"a.jpg"), (b"", b"b .jpg", b"b.jpg")))
        self.files.link(join(self.root, b"a.jpg"), join(self.root, b"a .jpg"))
        # What is about to happen is in the log before it happens, here too.
        self.files.after = lambda change: change != "unlinked" or self.assertEqual(self.noted()[-1]["state"], "undoing")
        self.assertEqual(self.undo(), 0)
        self.assertEqual(self.tree(), before)

    def test_a_second_name_that_somebody_has_made_stays(self):
        self.make(b"a .jpg", b"old")
        renames = self.renames((b"", b"a .jpg", b"a.jpg"))
        self.files.link(join(self.root, b"a .jpg"), join(self.root, b"a.jpg"))
        before = self.tree()
        self.assertEqual(self.rename(renames), 1)
        self.assertEqual(self.undo(), 0)
        self.assertEqual(self.tree(), before)

    def test_only_the_case_changes_also_after_an_interruption(self):
        # On a disk that ignores case, both names find the file at any time.
        if type(self).__name__ == "OnDiskWithLinks" and os.path.exists(self.base.upper()):
            self.skipTest("this disk ignores case, so a file can't have both names")
        for function in (self.rename, self.undo):
            for step in range(1, 9):
                with self.subTest(function=function.__name__, step=step):
                    self.new_disk()
                    self.make(b"B.jpg", b"old")
                    renames, before = self.renames((b"", b"B.jpg", b"b.jpg")), self.tree()
                    if function == self.undo:
                        self.rename(renames)
                    self.interrupt(step, *(self.rename, renames) if function == self.rename else (self.undo,))
                    if function == self.rename:
                        self.assertEqual(self.rename(renames), 0)
                        self.assertEqual(self.tree(), {b"b.jpg": before[b"B.jpg"]})
                    self.assertEqual(self.undo(), 0)
                    self.assertEqual(self.tree(), before)

    def refuse(self, code, *names):
        """The system refuses to rename these."""
        for way in ("link", "rename_folder") if "Links" in type(self).__name__ else ("rename_if_free",):
            def refusing(old, new, call=getattr(self.files, way)):
                if os.path.basename(old) in names:
                    raise OSError(code, os.strerror(code), old)
                call(old, new)

            setattr(self.files, way, refusing)

    def test_what_the_system_refuses_stays_and_the_rest_goes_on(self):
        for code in (errno.EACCES, errno.EPERM, errno.EBUSY, errno.EXDEV):
            with self.subTest(code=errno.errorcode[code]):
                self.new_disk()
                renames = self.one_and_others()
                before = self.tree()
                self.refuse(code, b"a .jpg", b"g ", b"b.jpg")
                self.assertEqual(self.rename(renames), 2)
                self.assertIn("not renamed, because the system says: %s: f /a .jpg" % os.strerror(code), self.output)
                self.assertEqual(self.noted()[-1], {"state": "all renamed"})
                self.assertEqual([line["why"] for line in self.noted() if line.get("state") == "refused"], ["the system says: " + os.strerror(code)] * 2)
                self.assertEqual(sorted(self.tree()), [b"f", b"f/a .jpg", b"f/b.jpg", b"g ", b"g /c.jpg"])
                self.assertEqual(self.undo(), 1)
                self.assertIn("not taken back, because the system says: %s: f /b.jpg" % os.strerror(code), self.output)
                self.assertEqual(sorted(self.tree()), [b"f ", b"f /a .jpg", b"f /b.jpg", b"g ", b"g /c .jpg"])
                # Once it lets go, the rest goes back too.
                for way in ("link", "rename_folder", "rename_if_free"):
                    self.files.__dict__.pop(way, None)
                self.assertEqual(self.undo(), 0)
                self.assertEqual(self.tree(), before)

    def fail(self, function, *paths, times=None):
        """The system says that the disk has an error there, always or so many times. Returns how often it did."""
        call, count = getattr(self.files, function), [0]

        def failing(path):
            if path in [join(self.root, one) for one in paths] and (times is None or count[0] < times):
                count[0] += 1
                raise OSError(errno.EIO, os.strerror(errno.EIO), path)
            return call(path)

        setattr(self.files, function, failing)
        return count

    def test_an_error_after_a_rename_is_tried_once_more(self):
        renames = self.one_and_others()
        before = self.tree()
        self.fail("flush", b"f ", times=1)
        self.assertEqual(self.rename(renames), 0)
        self.fail("flush", b"g ", times=1)
        self.assertEqual(self.undo(), 0)
        self.assertEqual(self.tree(), before)

    def test_an_error_after_a_rename_that_stays_doesnt_stop_either_way(self):
        # Of files, and of folders that have others in them.
        for folder, names in ((b"f ", [b"a .jpg", b"b .jpg"]), (b"", [b"f ", b"g "])):
            with self.subTest(folder=folder):
                self.new_disk()
                renames = self.one_and_others()
                before = self.tree()
                count = self.fail("flush", folder)
                self.assertEqual(self.rename(renames), 2)
                self.assertEqual(count, [4])
                refused = [line for line in self.noted() if line.get("state") == "refused"]
                self.assertEqual([raw(line["old"]) for line in refused], names)
                self.assertEqual({line["why"] for line in refused}, {"the system couldn't confirm it, and says: " + os.strerror(errno.EIO)})
                self.assertEqual(self.noted()[-1], {"state": "all renamed"})
                # A second time, nothing is left to do.
                self.assertEqual(self.rename(renames), 2)
                self.assertEqual(self.undo(), 2)
                self.assertEqual(self.noted()[-1], {"state": "all undone"})
                self.assertEqual(self.tree(), before)
                self.assertEqual(self.states(names), {"refused"})
                self.assertEqual(self.undo(), 0)
                self.assertEqual(self.tree(), before)

    def states(self, names):
        log = clean_names.Log(self.files, self.log)
        return {log.states[number] for number, entry in log.entries.items() if entry.old in names}

    def test_an_error_right_before_a_rename_doesnt_stop_it(self):
        renames = self.one_and_others()
        before, look = self.tree(), self.files.look
        self.once(lambda change: change == "noted" and self.noted()[-1].get("state") == "renaming", lambda: self.fail("look", b"f /a .jpg"))
        self.assertEqual(self.rename(renames), 1)
        self.assertIn("not renamed, because the system says: %s: f /a .jpg" % os.strerror(errno.EIO), self.output)
        self.assertEqual(self.noted()[-1], {"state": "all renamed"})
        self.files.look = look
        self.assertEqual(self.undo(), 0)
        self.assertEqual(self.tree(), before)

    def test_what_nobody_can_look_at_isnt_forgotten(self):
        for name in (b"a.jpg", b"a .jpg"):
            with self.subTest(name=name):
                self.new_disk()
                renames = self.one_and_others()
                before = self.tree()
                if name == b"a .jpg":
                    self.assertEqual(self.rename(renames), 0)
                look = self.files.look
                self.fail("look", b"f /" + name, b"f/" + name)
                if name == b"a.jpg":
                    self.assertEqual(self.rename(renames), 1)
                    self.assertEqual(self.noted()[-1], {"state": "all renamed"})
                self.assertEqual(self.undo(), 1)
                self.assertIn("says: " + os.strerror(errno.EIO), self.output)
                self.assertEqual(self.noted()[-1], {"state": "all undone"})
                self.files.look = look
                self.assertEqual(self.undo(), 0)
                self.assertEqual(self.tree(), before)

    def test_an_interrupted_way_back_that_is_blocked_leaves_the_new_name(self):
        self.make(b"a .jpg", b"old")
        self.rename(self.renames((b"", b"a .jpg", b"a.jpg")))
        self.assertTrue(self.interrupt(1, self.undo))
        self.assertEqual(self.noted()[-1]["state"], "undoing")
        self.make(b"a .jpg", b"someone's")
        self.assertEqual(self.undo(), 1)
        self.assertEqual(clean_names.Log(self.files, self.log).states, {1: "renamed"})

    def test_a_list_that_isnt_complete_is_refused(self):
        self.make(b"a .jpg", b"old")
        renames = self.renames((b"", b"a .jpg", b"a.jpg"))
        with open(renames, "rb") as file:
            lines = file.readlines()
        for part in (lines[:-1], lines[:1] + lines[2:], [dumped({"format": "another"})] + lines[1:]):
            with open(renames, "wb") as file:
                file.writelines(part)
            with self.assertRaises(Stop):
                self.rename(renames)
        self.assertFalse(os.path.exists(self.log))

    # Listing

    def listing(self, plan):
        path = os.path.join(os.path.dirname(self.log), "plan.json")
        with open(path, "w", encoding="utf-8") as file:
            json.dump(plan, file)
        listing = path + ".listing"
        if os.path.exists(listing):
            os.remove(listing)
        self.call(clean_names.make_listing, path, self.root, listing)
        self.listed = listing
        lines = clean_names.read_lines(listing, clean_names.LISTING)[1]
        return {raw(line["in"]): line for line in lines if "in" in line}, [line["wanted"] for line in lines if "wanted" in line]

    def test_the_list_has_every_folder_that_matters(self):
        for folder in (b"a", b"a/b ", b"a/plain", b"a/odd: one", b"a/odd: one/inside: it", b"elsewhere", b"elsewhere/x"):
            self.make(folder)
        self.make(b"a/b /1 .jpg", b"one", time=1500)
        self.make(b"a/b /link", kind=OTHER)
        root = self.root.decode()
        folders, wanted = self.listing([[1, root + "/a", "b ", "b", ["space"]], [0, root + "/a/b ", "1 .jpg", "1.jpg", []],
                                        [0, root + "/gone", {"hex": "ff"}, "x", []]])
        self.assertEqual(set(folders), {b"", b"a", b"a/b ", b"a/odd: one", b"gone"})
        self.assertTrue(folders[b"gone"]["missing"])
        seen = self.files.look(join(self.root, b"a/b /1 .jpg"))
        self.assertEqual(folders[b"a/b "]["entries"][0], {"name": "1 .jpg", "kind": "file", "size": 3, "time": 1500, "inode": seen.inode})
        self.assertEqual(folders[b"a/b "]["entries"][1]["kind"], "other")
        self.assertEqual(wanted[1], {"folder": False, "in": "a/b ", "old": "1 .jpg", "new": "1.jpg"})
        self.assertEqual(wanted[2]["old"], {"hex": "ff"})
        with self.assertRaises(Stop):
            self.listing([[0, root + "2", "1 .jpg", "1.jpg", []]])
        with self.assertRaises(Stop):
            self.listing([[0, root + "/../b", "1 .jpg", "1.jpg", []]])

    def test_what_is_in_a_folder_with_a_made_up_name_is_listed(self):
        with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "shown-names.json"), encoding="utf-8") as file:
            examples = json.load(file)
        made_up, plain = ([name.encode() for name in examples[kind]] for kind in ("made up", "as they are"))
        self.need(*made_up + plain)
        self.make(b"a .jpg", b"one")
        for name in made_up + plain:
            self.make(name)
        folders, _ = self.listing([[0, self.root.decode(), "a .jpg", "a.jpg"]])
        self.assertEqual(set(folders), {b"", *made_up})

    def test_only_files_that_could_be_mistaken_are_read(self):
        second = 1000000000
        for name, data, time in ((b"1 .jpg", b"one", 5 * second), (b"2.jpg", b"two", 5 * second + second // 2), (b"3.jpg", b"tri", 7 * second),
                                 (b"4.jpg", b"four", 5 * second), (b"5.jpg", b"five", 5 * second)):
            self.make(name, data, time=time)
        folders, _ = self.listing([[0, self.root.decode(), "1 .jpg", "1.jpg", []]])
        self.assertEqual([raw(entry["name"]) for entry in folders[b""]["entries"] if "hash" in entry], [b"1 .jpg", b"2.jpg"])

    def test_looking_again_finds_everything_at_its_new_place(self):
        renames = self.nested()
        self.listing([[0, self.root.decode() + "/a  b/c .", "1  2.jpg", "1 2.jpg", []]])
        after = self.listed + ".after"
        with self.assertRaises(Stop):
            self.call(clean_names.look_again, self.log, self.listed, after)
        self.interrupt(9, self.rename, renames)
        with self.assertRaises(Stop):
            self.call(clean_names.look_again, self.log, self.listed, after)
        self.rename(renames)
        self.call(clean_names.look_again, self.log, self.listed, after)
        folders = {raw(line["in"]): line for line in clean_names.read_lines(after, clean_names.LISTING)[1]}
        self.assertEqual(folders[b"a  b/c ."]["now"], "a b/c")
        self.assertEqual([entry["name"] for entry in folders[b"a  b/c ."]["entries"]], ["1 2.jpg", "stays.jpg"])


class InMemory(Rules):
    pass


class InMemoryWithLinks(Rules):
    """A system that can't rename and refuse to replace in one step."""

    def new_disk(self):
        super().new_disk()
        self.files.exclusive = False

    def test_a_folder_never_replaces_one_with_something_in_it(self):
        self.make(b"old")
        renames = self.renames((b"", b"old", b"new"))
        look = self.files.names

        def names(folder):
            result = look(folder)
            if self.noted_state() == "renaming" and b"new" not in result:
                self.make(b"new")
                self.make(b"new/1.jpg", b"there")
            return result

        self.files.names = names
        self.assertEqual(self.rename(renames), 1)
        self.files.names = look
        self.assertEqual(sorted(self.tree()), [b"new", b"new/1.jpg", b"old"])

    def test_an_old_name_that_the_system_keeps_is_reported(self):
        renames = self.one_and_others()
        before = self.tree()
        unlink = self.files.unlink

        def refusing(path):
            if path.endswith((b"a .jpg", b"a.jpg")):
                raise OSError(errno.EACCES, os.strerror(errno.EACCES), path)
            unlink(path)

        self.files.unlink = refusing
        self.assertEqual(self.rename(renames), 1)
        self.assertIn("it has both names now, a .jpg and a.jpg, because the system says: ", self.output)
        self.assertEqual(self.tree()[b"f/a .jpg"], self.tree()[b"f/a.jpg"])
        self.assertEqual(self.undo(really=False), 0)
        self.assertEqual(self.undo(), 1)
        self.assertIn("not taken back, because it has both names now", self.output)
        self.assertEqual(clean_names.Log(self.files, self.log).states[2], "refused")
        self.files.unlink = unlink
        self.assertEqual(self.undo(), 0)
        self.assertEqual(self.tree(), before)

    def test_what_keeps_both_names_on_the_way_back_has_its_old_one(self):
        renames = self.one_and_others()
        before = self.tree()
        self.assertEqual(self.rename(renames), 0)
        unlink = self.files.unlink

        def refusing(path):
            if path.endswith(b"/a.jpg"):
                raise OSError(errno.EACCES, os.strerror(errno.EACCES), path)
            unlink(path)

        self.files.unlink = refusing
        for _ in range(2):
            self.assertEqual(self.undo(), 1)
            self.assertEqual(self.states([b"a .jpg"]), {"refused"})
            why = [line["why"] for line in self.noted() if line.get("state") == "refused"][-1]
            self.assertEqual(why, "it has both names now, a .jpg and a.jpg, because the system says: " + os.strerror(errno.EACCES))
        self.files.unlink = unlink
        self.assertEqual(self.undo(), 0)
        self.assertEqual(self.tree(), before)

    def noted_state(self):
        return self.noted()[-1].get("state") if os.path.exists(self.log) else None


class OnDisk(Rules):
    def new_disk(self):
        self.files = DiskFiles()
        if self.files.exclusive is None:
            self.skipTest("this system can't rename and refuse to replace in one step")
        self.new_folder()

    def new_folder(self):
        folder = tempfile.mkdtemp(dir=self.base)
        self.root = os.path.join(folder, "library").encode()
        os.mkdir(self.root)
        self.log = os.path.join(folder, "names.log")

    def rewrite(self, path, data, time):
        with open(join(self.root, path), "wb") as file:
            file.write(data)
        os.utime(join(self.root, path), ns=(time, time))

    def need(self, *names):
        folder = os.fsencode(tempfile.mkdtemp(dir=self.base))
        try:
            for name in names:
                os.mkdir(os.path.join(folder, name))
        except OSError as error:
            self.skipTest("this disk can't have such names: %s" % error.strerror)

    def test_the_fingerprint_is_chidoris(self):
        # SHA-256 of the first, the middle and the last 64 KiB, as in FileContentHasher.swift.
        data = bytes(range(256)) * 1024
        self.make(b"large", data)
        middle = (len(data) - 65536) // 2
        expected = clean_names.hashlib.sha256(data[:65536] + data[middle:middle + 65536] + data[-65536:]).hexdigest()
        self.assertEqual(self.files.fingerprint(join(self.root, b"large")), expected)

    def test_a_log_in_the_library_is_refused(self):
        self.make(b"a .jpg", b"old")
        renames = self.renames((b"", b"a .jpg", b"a.jpg"))
        self.log = os.path.join(self.root.decode(), "names.log")
        with self.assertRaises(Stop):
            self.rename(renames)
        self.assertEqual(list(self.tree()), [b"a .jpg"])

    def test_the_commands(self):
        self.make(b"a .jpg", b"old")
        renames = self.renames((b"", b"a .jpg", b"a.jpg"))

        def main(*arguments):
            with contextlib.redirect_stdout(io.StringIO()):
                return clean_names.main(list(arguments))

        self.assertEqual(main("rename", renames, self.log), 0)
        self.assertEqual(list(self.tree()), [b"a .jpg"])
        self.assertEqual(main("rename", renames, self.log, "--really"), 0)
        self.assertEqual(list(self.tree()), [b"a.jpg"])
        self.assertEqual(main("undo", self.log), 0)
        self.assertEqual(list(self.tree()), [b"a.jpg"])
        self.assertEqual(main("undo", self.log, "--really"), 0)
        self.assertEqual(list(self.tree()), [b"a .jpg"])
        self.assertEqual(main("rename", renames, self.log, "--really"), 1)
        self.assertEqual(main(), 2)
        self.assertEqual(main("rename", renames), 2)


class OnDiskWithLinks(OnDisk):
    """The system has the call, but the disk refuses it."""

    @staticmethod
    def is_unknown(old, new):
        ctypes.set_errno(errno.EINVAL)
        return -1

    def new_disk(self):
        self.files = DiskFiles()
        self.files.exclusive = self.is_unknown
        self.new_folder()

    def test_a_system_without_the_call(self):
        self.make(b"a .jpg", b"old")
        self.files.exclusive = None
        self.rename(self.renames((b"", b"a .jpg", b"a.jpg")))
        self.assertEqual(list(self.tree()), [b"a.jpg"])


# Only what is made of it.
del Rules

if __name__ == "__main__":
    unittest.main()
