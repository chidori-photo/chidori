#!/usr/bin/env python3
"""Gives files and folders on the NAS clean names, and can take all of it back (#970).

usage: clean_names.py list PLAN ROOT LISTING          list what the plan is about, for the program on the Mac
       clean_names.py rename RENAMES LOG [--really]   rename what the program on the Mac has found to be sure
       clean_names.py look LOG LISTING AFTER          list the same folders again, for the check on the Mac
       clean_names.py undo LOG [--really]             give everything in the log its old name again

It runs on the NAS and needs nothing but Python 3.6 or later. `rename` and `undo` only say what they
would do, until --really is there. No command ever replaces, deletes or changes the contents of a file.
README.md beside this file has the order of the steps.

PLAN is a JSON list of [is it a folder (0/1), folder that it is in, old name, new name, [reasons]]. A name
or path that is no valid UTF-8 is {"hex": "..."} with its bytes. ROOT is chidori's root folder, as the NAS
calls it.
"""
import ctypes
import errno
import fcntl
import hashlib
import json
import os
import platform
import re
import stat
import struct
import sys
import unicodedata
from collections import namedtuple

SAMPLE = 65536
FILE, FOLDER, OTHER = "file", "folder", "other"
# `time` is in nanoseconds.
Seen = namedtuple("Seen", "kind size time inode")
Entry = namedtuple("Entry", "number is_folder parent old new size time inode")


class Stop(Exception):
    """Why the program ends here. Everything that was done is in the log."""


class NotSupported(Exception):
    """The system or the disk can't rename and refuse to replace something in one step."""


def says(error):
    return "the system says: %s" % error.strerror


# Names


def shown(name):
    """A name or path for JSON. It has the exact bytes in both forms."""
    try:
        return name.decode("utf-8")
    except UnicodeDecodeError:
        return {"hex": name.hex()}


def raw(value):
    if isinstance(value, dict):
        return bytes.fromhex(value["hex"])
    return value.encode("utf-8", "surrogateescape")


def text(name):
    """For the terminal, which mustn't take a name for a command."""
    return "".join(c if c.isprintable() else "\\u{%X}" % ord(c) for c in name.decode("utf-8", "replace"))


def alike(name):
    """Names with the same result are one name to the share and to chidori: case and Unicode form don't count."""
    folded = unicodedata.normalize("NFC", name.decode("utf-8", "surrogateescape")).casefold()
    return unicodedata.normalize("NFC", folded)


def is_name(name):
    return name not in (b"", b".", b"..") and b"/" not in name and b"\0" not in name and len(name) <= 255


def join(*parts):
    return b"/".join(part for part in parts if part)


def has_made_up_name(name):
    """Whether the share may show a made-up name for this one, such as `ABCDE~1.JPG`, whatever it does with single characters.

    `check.py` and `RealName.swift` have the same rule. The tests of all three use the examples in shown-names.json."""
    try:
        decoded = name.decode("utf-8")
    except UnicodeDecodeError:
        return True
    return (any(c <= " " or c.isspace() for c in decoded[:1] + decoded[-1:]) or decoded.endswith(".") or "\x7f" in decoded
            or re.match(r"(con|prn|aux|nul|com[0-9]|lpt[0-9])$", decoded.split(".")[0].lower()) is not None)


def is_shown_differently(name):
    """Whether the share may show another name than this one. Those folders are told apart by what is in them."""
    return has_made_up_name(name) or re.search(br'[\x00-\x1f"*:<>?\\|]', name) is not None


# The disk


class Files:
    """Everything that this program does on the disk. The tests have another one, in memory."""

    def __init__(self):
        # Called after each change. The tests end the program there.
        self.after = lambda change: None
        self.exclusive = self.find_exclusive_rename()

    @staticmethod
    def find_exclusive_rename():
        """The system's call that renames only if the new name is free. Both answer 0 if it was done."""
        libc = ctypes.CDLL(None, use_errno=True)
        if sys.platform == "darwin":
            # Only so that all this can be tried on a Mac.
            return lambda old, new: libc.renamex_np(old, new, 4)
        if not sys.platform.startswith("linux"):
            return None
        here, no_replace = -100, 1
        if hasattr(libc, "renameat2"):
            return lambda old, new: libc.renameat2(here, old, here, new, no_replace)
        # An older C library doesn't have it, but the kernel does.
        number = {"x86_64": 316, "aarch64": 276}.get(platform.machine())
        if number is None or struct.calcsize("P") != 8:
            return None
        return lambda old, new: libc.syscall(ctypes.c_long(number), here, old, here, new, no_replace)

    def names(self, folder):
        """The exact names in a folder. None if it isn't there or is no folder, such as a link to one."""
        seen = self.look(folder)
        return os.listdir(folder) if seen and seen.kind == FOLDER else None

    def look(self, path):
        try:
            info = os.lstat(path)
        except (FileNotFoundError, NotADirectoryError):
            return None
        kind = FILE if stat.S_ISREG(info.st_mode) else FOLDER if stat.S_ISDIR(info.st_mode) else OTHER
        return Seen(kind, info.st_size, info.st_mtime_ns, info.st_ino)

    def fingerprint(self, path):
        """chidori's quick fingerprint: SHA-256 of three samples, or of the whole file if it is small."""
        digest = hashlib.sha256()
        with open(path, "rb") as file:
            size = os.fstat(file.fileno()).st_size
            if size <= 3 * SAMPLE:
                digest.update(file.read())
            else:
                for offset in (0, (size - SAMPLE) // 2, size - SAMPLE):
                    file.seek(offset)
                    digest.update(file.read(SAMPLE))
        return digest.hexdigest()

    def rename_if_free(self, old, new):
        if self.exclusive is None:
            raise NotSupported()
        if self.exclusive(old, new) != 0:
            code = ctypes.get_errno()
            if code in (errno.ENOSYS, errno.EINVAL, errno.ENOTSUP, errno.EOPNOTSUPP):
                raise NotSupported()
            raise OSError(code, os.strerror(code), old)
        self.after("renamed")

    def link(self, old, new):
        os.link(old, new)
        self.after("linked")

    def unlink(self, path):
        os.unlink(path)
        self.after("unlinked")

    def rename_folder(self, old, new):
        os.rename(old, new)
        self.after("renamed")

    def flush(self, folder):
        """Waits until the names in the folder are on the disk, and not only in memory."""
        descriptor = os.open(folder, os.O_RDONLY)
        try:
            os.fsync(descriptor)
        finally:
            os.close(descriptor)
        self.after("flushed")

    def write_log(self, descriptor, data):
        while data:
            data = data[os.write(descriptor, data):]
        os.fsync(descriptor)
        self.after("noted")


# Files of this program


def dumped(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode("utf-8") + b"\n"


def write_lines(path, kind, header, lines):
    """All or nothing, with a last line that says that nothing is missing."""
    if os.path.lexists(path):
        raise Stop("%s is there already. Name another file." % path)
    unfinished, count = path + ".unfinished", 0
    with open(unfinished, "wb") as file:
        file.write(dumped(dict(header, format=kind)))
        for line in lines:
            file.write(dumped(line))
            count += 1
        file.write(dumped({"end": count}))
        file.flush()
        os.fsync(file.fileno())
    os.rename(unfinished, path)


def read_lines(path, kind):
    with open(path, "rb") as file:
        lines = [json.loads(line.decode("utf-8")) for line in file]
    if not lines or lines[0].get("format") != kind:
        raise Stop("%s isn't the right file: it has to be a “%s”." % (path, kind))
    if lines[-1] != {"end": len(lines) - 2}:
        raise Stop("%s isn't complete. Copy or make it again." % path)
    return lines[0], lines[1:-1]


LISTING, RENAMES, LOG = "clean names listing 1", "clean names renames 1", "clean names log 1"


def written(entry):
    return {"n": entry.number, "folder": entry.is_folder, "in": shown(entry.parent), "old": shown(entry.old), "new": shown(entry.new),
            "size": entry.size, "time": entry.time, "inode": entry.inode}


def read_entry(line):
    return Entry(line["n"], line["folder"], raw(line["in"]), raw(line["old"]), raw(line["new"]), line["size"], line["time"], line["inode"])


# Listing


def read_plan(path, root):
    with open(path, encoding="utf-8") as file:
        plan = json.load(file)
    wanted = []
    for is_folder, parent, old, new, *_ in plan:
        parent = os.path.normpath(os.path.join(root, raw(parent)))
        if parent != root and not parent.startswith(root.rstrip(b"/") + b"/"):
            raise Stop("The plan has something outside of %s: %s" % (text(root), text(parent)))
        wanted.append((bool(is_folder), parent[len(root):].strip(b"/"), raw(old), raw(new)))
    return wanted


def ancestors(path):
    """The folder itself, and all that it is in, down from the root, which is empty."""
    parts = path.split(b"/") if path else []
    return [b"/".join(parts[:count]) for count in range(len(parts) + 1)]


def described(files, root, folder, planned=()):
    """A folder with everything directly in it. Files that could be mistaken for a planned one get their fingerprint."""
    names = files.names(join(root, folder))
    if names is None:
        return {"in": shown(folder), "missing": True}
    entries, groups = [], {}
    for name in sorted(names):
        seen = files.look(join(root, folder, name))
        if seen is None:
            raise Stop("%s was removed while it was listed. Start again." % text(join(folder, name)))
        entry = {"name": shown(name), "kind": seen.kind, "size": seen.size, "time": seen.time, "inode": seen.inode}
        entries.append(entry)
        if seen.kind == FILE:
            # chidori stores rounded milliseconds, and compares seconds.
            groups.setdefault((seen.size, (seen.time + 500000) // 1000000 // 1000), []).append((name, entry))
    for group in groups.values():
        if len(group) > 1 and any(name in planned for name, _ in group):
            for name, entry in group:
                entry["hash"] = files.fingerprint(join(root, folder, name))
    return {"in": shown(folder), "entries": entries}


def make_listing(files, plan, root, listing):
    wanted = read_plan(plan, os.path.abspath(root))
    # The plan may name the folder by a link to it.
    root = os.path.realpath(root)
    planned, folders = {}, set()
    for is_folder, parent, old, _ in wanted:
        folders.update(ancestors(parent))
        if is_folder:
            folders.add(join(parent, old))
        else:
            planned.setdefault(parent, set()).add(old)

    def lines():
        done, waiting = set(), sorted(folders)
        while waiting:
            folder = waiting.pop()
            if folder in done:
                continue
            done.add(folder)
            line = described(files, root, folder, planned.get(folder, ()))
            yield line
            # Any of these could be the one that chidori knows by a made-up name, so what is in them has to be known.
            if folder in folders:
                waiting += [join(folder, raw(entry["name"])) for entry in line.get("entries", ())
                            if entry["kind"] == FOLDER and is_shown_differently(raw(entry["name"]))]
        for is_folder, parent, old, new in wanted:
            yield {"wanted": {"folder": is_folder, "in": shown(parent), "old": shown(old), "new": shown(new)}}

    write_lines(listing, LISTING, {"root": shown(root)}, lines())
    print("Listed for %d planned names. Nothing was changed." % len(wanted))


# Log


class Log:
    """What is about to happen, is on the disk before it happens. So whoever reads the log knows what can have happened.

    Each entry is in one of these states: None (nothing was done), "renaming", "renamed", "refused", "undoing", "undone".
    """

    def __init__(self, files, path, header=None, really=False):
        """- header: What the log is about, if it may be a new one.
        - really: Whether something is noted. Otherwise, this only reads."""
        self.files, self.entries, self.states, self.last, self.descriptor = files, {}, {}, None, None
        # Those that something can have happened to, whatever was noted about them later.
        self.begun = set()
        if header is None and not os.path.exists(path):
            raise Stop("There is no log at %s." % path)
        if really:
            self.descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
        try:
            if really:
                # Before it is read, or another run could add something in between.
                try:
                    fcntl.flock(self.descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except OSError:
                    raise Stop("Another run uses this log.")
            self.read(path, header)
        except BaseException:
            self.close()
            raise

    def read(self, path, header):
        data = b""
        if os.path.exists(path):
            with open(path, "rb") as file:
                data = file.read()
        first = dumped(dict(header, format=LOG)) if header is not None else None
        # Without its end, a line was never flushed, so nothing had begun that it is about.
        length = data.rfind(b"\n") + 1
        if length == 0:
            if first is None or not first.startswith(data):
                raise Stop("%s isn't a log of this program." % path)
            self.header = json.loads(first.decode("utf-8"))
            if self.descriptor is not None:
                os.ftruncate(self.descriptor, 0)
                self.files.write_log(self.descriptor, first)
                self.files.flush(os.path.dirname(os.path.abspath(path)))
            return
        lines = [json.loads(line.decode("utf-8")) for line in data[:length].splitlines()]
        if lines[0].get("format") != LOG:
            raise Stop("%s isn't a log of this program." % path)
        if first is not None and data[:len(first)] != first:
            raise Stop("The log %s belongs to other renames. Name another file for a new log." % path)
        if self.descriptor is not None and length != len(data):
            os.ftruncate(self.descriptor, length)
        self.header = lines[0]
        for line in lines[1:]:
            self.take(line)

    def take(self, line):
        self.last = line["state"]
        if "n" in line:
            self.states[line["n"]] = line["state"]
            if line["state"] == "renaming":
                self.begun.add(line["n"])
            if "old" in line:
                self.entries[line["n"]] = read_entry(line)

    def close(self):
        if self.descriptor is not None:
            os.close(self.descriptor)
            self.descriptor = None

    def note(self, state, entry=None, **more):
        line = dict(more, state=state)
        if entry is not None:
            line = dict(written(entry), **line) if state in ("renaming", "refused") else dict(line, n=entry.number)
        if self.descriptor is not None:
            self.files.write_log(self.descriptor, dumped(line))
        self.take(line)


# Renaming


class Renamer:
    def __init__(self, files, log, really):
        self.files, self.log, self.really = files, log, really
        self.root = raw(log.header["root"])
        self.folder, self.present = None, set()
        # What the folders that have a new name now were called.
        self.renamed = {join(entry.parent, entry.old): entry.new for number, entry in log.entries.items()
                        if entry.is_folder and log.states[number] in ("renamed", "undoing")}

    def current(self, path):
        """Where a folder is now, by its old path."""
        parts, old = [], b""
        for part in path.split(b"/") if path else []:
            old = join(old, part)
            parts.append(self.renamed.get(old, part))
        return join(self.root, *parts)

    def names(self, folder):
        """The names in the folder. In a dry run, as they would be by now."""
        if folder != self.folder:
            names = self.files.names(folder)
            if names is None:
                self.folder = None
                return None
            self.folder, self.present = folder, set(names)
            self.keys = {}
            for name in names:
                self.keys.setdefault(alike(name), set()).add(name)
        return self.present

    def take_names(self, old, new):
        self.present.discard(old)
        self.keys[alike(old)].discard(old)
        self.present.add(new)
        self.keys.setdefault(alike(new), set()).add(new)

    def has(self, entry, folder, name):
        """Whether this name leads to the entry. Its inode says so, because anybody can use a name at any moment."""
        seen = self.files.look(join(folder, name))
        return seen is not None and seen.inode == entry.inode

    def leads_to(self, entry, name):
        """The same by this exact name. A disk that ignores case also finds it by another one."""
        folder = self.current(entry.parent)
        return self.has(entry, folder, name) and name in (self.files.names(folder) or ())

    def is_ours(self, entry, name):
        """The same, but no if nobody can look. `problem` says so then."""
        try:
            return self.leads_to(entry, name)
        except OSError:
            return False

    def problem(self, entry, old, new, is_undo):
        """Why it can't be renamed now, or None."""
        if not is_name(old) or not is_name(new) or old == new:
            return "a name isn't valid"
        folder = self.current(entry.parent)
        try:
            names = self.names(folder)
            if names is None:
                return "the folder that it is in isn't there"
            seen = self.files.look(join(folder, old))
        except OSError as error:
            return says(error)
        if old not in names or seen is None:
            return "it isn't there"
        if seen.kind != (FOLDER if entry.is_folder else FILE):
            return "it is something else now"
        if seen.inode != entry.inode:
            return "another one has its name now"
        if is_undo:
            # Its contents don't matter for going back. And its old name was there before, so others that are only alike
            # may be beside it.
            return "something else has its old name now" if new in names else None
        if not entry.is_folder and (seen.size, seen.time) != (entry.size, entry.time):
            return "it was changed since it was listed"
        if self.keys.get(alike(new), set()) - {old}:
            return "the new name is taken"
        return None

    def give(self, entry, old, new, is_undo=False):
        """Gives an entry the name `new`. Returns None, or why it doesn't have it.

        That never ends the program, so that a run and its way back always come to their end. Only the log can: without
        a note, nobody would know what was done. Whatever others do meanwhile, only names that lead to the entry itself
        are renamed or removed."""
        begun, done = ("undoing", "undone") if is_undo else ("renaming", "renamed")
        state, folder = self.log.states.get(entry.number), self.current(entry.parent)
        if (is_undo or state == begun) and self.is_ours(entry, new):
            # Such as after an interruption. It can still have the other name too.
            if not self.really:
                self.set_folder_name(entry, new)
                return None
            if state != begun:
                self.log.note(begun, entry)
            return self.finish(entry, done, old, new, "before an interruption")
        problem = self.problem(entry, old, new, is_undo)
        if problem is None and self.really:
            self.log.note(begun, entry)
            problem = self.move(entry, folder, old, new, done)
        if problem is None:
            self.take_names(old, new)
        return problem

    def move(self, entry, folder, old, new, state):
        """Never replaces anything."""
        source, target = join(folder, old), join(folder, new)
        try:
            # The note took a while.
            if not self.has(entry, folder, old):
                return "another one has its name now"
            how = self.rename(entry, folder, source, target)
        except OSError as error:
            # Each way is one call that does all or nothing.
            return says(error)
        return self.finish(entry, state, old, new, how)

    def rename(self, entry, folder, source, target):
        try:
            self.files.rename_if_free(source, target)
            return "in one step"
        except NotSupported:
            pass
        if not entry.is_folder:
            # A second name for the same file. The system refuses that if the name is taken. `finish` takes the old one away.
            self.files.link(source, target)
            return "with a link"
        # A folder can't have two names. But the system never lets a folder replace a file or a folder that has
        # something in it. So if someone made the new name at this very moment, only an empty folder could be lost.
        if os.path.basename(target) in self.files.names(folder):
            raise FileExistsError(errno.EEXIST, os.strerror(errno.EEXIST), target)
        self.files.rename_folder(source, target)
        return "after a look"

    def finish(self, entry, state, old, new, how):
        """Once it has the new name: takes the old one away if it still leads to it, and notes that all is done.

        If the system has an error here twice, the caller notes that instead, and goes on. That is safe, because such an
        entry never counts as renamed: the check on the Mac refuses the run if its old name is gone, and `undo` looks for
        its new one."""
        folder = self.current(entry.parent)
        try:
            problem, seen = self.settle(entry, folder, old, new)
        except OSError:
            try:
                problem, seen = self.settle(entry, folder, old, new)
            except OSError as error:
                problem = "the system couldn't confirm it, and says: %s" % error.strerror
        if problem is not None:
            return problem
        more = {} if entry.is_folder or (seen.size, seen.time) == (entry.size, entry.time) else {"changed": True}
        self.log.note(state, entry, how=how, **more)
        self.set_folder_name(entry, new)
        return None

    def settle(self, entry, folder, old, new):
        """Returns what is wrong, or None, and what has the new name. It can be done twice."""
        seen = self.files.look(join(folder, new))
        if seen is None or seen.inode != entry.inode:
            return "somebody has moved or replaced it at this very moment", seen
        if self.leads_to(entry, old):
            try:
                self.files.unlink(join(folder, old))
            except OSError as error:
                return "it has both names now, %s and %s, because %s" % (text(entry.old), text(entry.new), says(error)), seen
        # First the name, then the note about it. Otherwise a power cut could leave only the note.
        self.files.flush(folder)
        return None, seen

    def set_folder_name(self, entry, new):
        if entry.is_folder:
            path = join(entry.parent, entry.old)
            self.renamed.pop(path, None)
            if new != entry.old:
                self.renamed[path] = new


def in_order(entries):
    """What is deepest comes first. So each path is still the one of the list when its turn comes."""
    return sorted(entries, key=lambda entry: (-len(entry.parent.split(b"/")) if entry.parent else 0, entry.parent, entry.old))


def run_renames(files, renames, log_path, really):
    header, lines = read_lines(renames, RENAMES)
    with open(renames, "rb") as file:
        digest = hashlib.sha256(file.read()).hexdigest()
    entries = [read_entry(line) for line in lines]
    if os.fsencode(os.path.realpath(log_path)).startswith(raw(header["root"]).rstrip(b"/") + b"/"):
        raise Stop("The log would be in the library. Name a file outside of it.")
    done = refused = 0
    log = Log(files, log_path, {"root": header["root"], "run": header["run"], "renames": digest}, really)
    try:
        if set(log.states.values()) & {"undoing", "undone"}:
            raise Stop("These renames were taken back. Begin again with a new list.")
        renamer = Renamer(files, log, really)
        for entry in in_order(entries):
            state = log.states.get(entry.number)
            if state == "refused":
                refused += 1
                continue
            problem = None if state == "renamed" else renamer.give(entry, entry.old, entry.new)
            if problem is not None:
                print("not renamed, because %s: %s" % (problem, text(join(entry.parent, entry.old))))
                if really:
                    log.note("refused", entry, why=problem)
                refused += 1
                continue
            done += 1
            if done % 1000 == 0:
                print("%d of %d" % (done, len(entries)), flush=True)
        if really and log.last != "all renamed":
            log.note("all renamed")
    finally:
        log.close()
    print("%s: %d renamed, %d not." % ("Done" if really else "This was a dry run, and nothing was changed. It would be", done, refused))
    return refused


def undo(files, log_path, really):
    log = Log(files, log_path, None, really)
    left = done = 0
    try:
        renamer = Renamer(files, log, really)
        for entry in reversed(in_order(log.entries.values())):
            state = log.states[entry.number]
            if state == "undone":
                continue
            # The new name can be there all the same: beside an old one that the system has kept, or since an interruption
            # or an error after which nobody could look into the folder.
            if state == "refused":
                if entry.number not in log.begun:
                    continue
                try:
                    if not renamer.leads_to(entry, entry.new):
                        continue
                except OSError:
                    # Nobody knows, so it isn't left out without a word: `give` says why.
                    pass
            # Also if it was interrupted before the note about it, so that what is in it is found.
            renamer.set_folder_name(entry, entry.new)
            problem = renamer.give(entry, entry.new, entry.old, is_undo=True)
            if problem is not None:
                print("not taken back, because %s: %s" % (problem, text(join(entry.parent, entry.new))))
                left += 1
                # It can have its old name all the same, such as beside the new one. Then the catalog has to keep that too.
                has_old = renamer.is_ours(entry, entry.old)
                if has_old:
                    renamer.set_folder_name(entry, entry.old)
                if really and (has_old or state == "refused"):
                    log.note("refused", entry, why=problem)
                elif really and log.states[entry.number] != "renamed":
                    log.note("renamed", entry)
                continue
            done += 1
        if really and log.last != "all undone":
            log.note("all undone")
    finally:
        log.close()
    print("%s: %d taken back, %d not." % ("Done" if really else "This was a dry run, and nothing was changed. It would be", done, left))
    return left


def look_again(files, log_path, listing, after):
    log = Log(files, log_path)
    if log.last not in ("all renamed", "all undone"):
        raise Stop("The log isn't complete. Start `rename` or `undo` once more first.")
    header, lines = read_lines(listing, LISTING)
    if header["root"] != log.header["root"]:
        raise Stop("The listing is about another folder than the log.")
    renamer = Renamer(files, log, False)

    def described_now():
        for line in lines:
            if "in" in line:
                path = renamer.current(raw(line["in"]))
                yield dict(described(files, b"", path), **{"in": line["in"], "now": shown(path[len(renamer.root):].strip(b"/"))})

    write_lines(after, LISTING, {"root": header["root"]}, described_now())
    print("Listed. Nothing was changed.")


def main(arguments):
    really = "--really" in arguments
    arguments = [argument for argument in arguments if argument != "--really"]
    command, rest = (arguments[0], arguments[1:]) if arguments else (None, [])
    files = Files()
    try:
        if command == "list" and len(rest) == 3 and not really:
            make_listing(files, rest[0], os.fsencode(rest[1]), rest[2])
        elif command == "rename" and len(rest) == 2:
            run_renames(files, rest[0], rest[1], really)
        elif command == "look" and len(rest) == 3 and not really:
            look_again(files, *rest)
        elif command == "undo" and len(rest) == 1:
            undo(files, rest[0], really)
        else:
            print(__doc__)
            return 2
    except Stop as stop:
        print("Stopped. %s" % stop)
        return 1
    except OSError as error:
        print("Stopped, because the system says: %s. Nothing is lost. Start the same command again to go on." % error)
        return 1
    except KeyboardInterrupt:
        print("Interrupted. Start the same command again to go on.")
        return 1
    return 0


if __name__ == "__main__":
    # A terminal of the NAS may know no other letters than those of English.
    sys.stdout = open(sys.stdout.fileno(), "w", encoding="utf-8", errors="replace", closefd=False)
    sys.exit(main(sys.argv[1:]))
