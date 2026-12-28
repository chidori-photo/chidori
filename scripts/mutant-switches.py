#!/usr/bin/env python3
"""Put a list of mutants into Swift sources, each behind a switch (try-mutants.sh).

Usage: mutant-switches.py read  LIST TREE WORK
       mutant-switches.py put   LIST TREE WORK [NUMBER]
       mutant-switches.py blame LIST TREE WORK BUILD_LOG

TREE is a checkout of the commit, and WORK a folder for notes. `read` checks the list, and
writes `mutants` (number, place, tests and change of each) and `alone` (number and reason of
those that can't have a switch). `put` writes the sources with a switch for each of the
others, or with only NUMBER in its file, without one. `blame` adds those to `alone` that a
failed build complains about, and fails if there is none left to add.

A place in code becomes `(on(1) ? (new) : (old))` or `if on(1) { new } else { old }`, and one
in a text, such as SQL, `\\(pick(1, "new", "old"))`. Without a mutant the code must mean the
same as before, so the change is widened to a whole expression or statement first. This
knows Swift only roughly: what it gets wrong doesn't compile, and is then built alone.
"""
import re
import subprocess
import sys
from pathlib import Path

SWITCH = """
import Darwin

/// Switches on the mutant that CHIDORI_MUTANT names. While CHIDORI_MUTANTS_REACHED names a
/// folder, it notes there which places run, and in which test target.
private enum ChidoriMutant {
    static let chosen = getenv("CHIDORI_MUTANT").flatMap { Int(String(cString: $0)) }
    static let folder = getenv("CHIDORI_MUTANTS_REACHED").map { String(cString: $0) }
    /// Two threads may both find false, and then note the same.
    nonisolated(unsafe) static let noted = {
        let noted = UnsafeMutablePointer<Bool>.allocate(capacity: SIZE)
        noted.initialize(repeating: false, count: SIZE)
        return noted
    }()

    static func on(_ number: Int) -> Bool {
        if let folder, !noted[number] {
            noted[number] = true
            // A program that a test starts has no target.
            let bundle = CommandLine.arguments.lazy.flatMap { $0.split(separator: "/") }.first { $0.hasSuffix(".xctest") }
            close(open("\\(folder)/\\(number).\\(bundle?.dropLast(7) ?? "")", O_CREAT | O_WRONLY, 0o644))
        }
        return number == chosen
    }
    static func pick(_ number: Int, _ mutated: String, _ original: String) -> String { on(number) ? mutated : original }
}
"""

OPERATORS = "/=-+!*%<>&|^~?"
ASSIGNMENTS = ("=", "+=", "-=", "*=", "/=", "%=")
# What stands before an expression.
BEFORE_EXPRESSION = {"return", "throw", "if", "guard", "while", "where", "switch", "try", "try?", "try!", "await"}
CONTROL = {"return", "throw", "if", "guard", "while", "for", "switch", "do", "repeat", "break", "continue", "fallthrough"}
# In a block of its own, what they declare would be gone after it, and `defer` would run too early.
DECLARATIONS = set("""let var func struct class enum actor extension protocol import typealias init deinit
    subscript case default defer public private fileprivate internal package static final override mutating
    nonmutating lazy weak unowned indirect nonisolated convenience required associatedtype""".split())


class Frame:
    """What is between two brackets or quotes, or the whole file."""

    def __init__(self, kind, start, parent=None, pounds=0, is_multiline=False):
        self.kind, self.start, self.end = kind, start, None
        self.parent, self.pounds, self.is_multiline = parent, pounds, is_multiline

    def is_in_text(self):
        return self.kind == '"' or (self.parent is not None and self.parent.is_in_text())


class Source:
    """Swift text, with the frame of each character. Brackets and quotes belong to what is around them."""

    def __init__(self, text, whole=None):
        self.text = text
        whole = whole or Frame("{", 0)
        self.frames = [whole]
        self.owner = [whole] * len(text)
        self.is_comment = bytearray(len(text))
        self.is_escaped = bytearray(len(text))
        self.read()
        for frame in self.frames:
            if frame.end is None:
                frame.end = len(text)

    def read(self):
        text, stack, i = self.text, [self.frames[0]], 0

        def take(count, frame):
            nonlocal i
            self.owner[i:i + count] = [frame] * len(text[i:i + count])
            i += count

        def enter(frame):
            self.frames.append(frame)
            stack.append(frame)

        while i < len(text):
            frame, char = stack[-1], text[i]
            if frame.kind == '"':
                quotes = ('"""' if frame.is_multiline else '"') + "#" * frame.pounds
                escape = "\\" + "#" * frame.pounds
                if len(stack) > 1 and (text.startswith(quotes, i) or (char == "\n" and not frame.is_multiline)):
                    frame.end = i
                    stack.pop()
                    if char != "\n":
                        take(len(quotes), stack[-1])
                elif text.startswith(escape, i):
                    is_code = text.startswith("(", i + len(escape))
                    self.is_escaped[i:i + len(escape) + 1] = b"\1" * len(text[i:i + len(escape) + 1])
                    take(len(escape) + 1, frame)
                    if is_code:
                        enter(Frame("(", i, frame))
                else:
                    take(1, frame)
            elif text.startswith("//", i) or text.startswith("/*", i):
                end = self.end_of_comment(i)
                self.is_comment[i:end] = b"\1" * (end - i)
                take(end - i, frame)
            elif match := re.compile(r'(#*)("""|")').match(text, i):
                take(len(match[0]), frame)
                enter(Frame('"', i, frame, len(match[1]), match[2] == '"""'))
            elif char == "/" and (length := self.length_of_pattern(i)):
                take(length, frame)
            elif char in "([{":
                take(1, frame)
                enter(Frame(char, i, frame))
            elif len(stack) > 1 and char == {"(": ")", "[": "]", "{": "}"}[frame.kind]:
                frame.end = i
                stack.pop()
                take(1, stack[-1])
            else:
                take(1, frame)

    def end_of_comment(self, i):
        if self.text[i + 1] == "/":
            end = self.text.find("\n", i)
            return len(self.text) if end < 0 else end
        depth = 0
        for match in re.compile(r"/\*|\*/").finditer(self.text, i):
            depth += 1 if match[0] == "/*" else -1
            if depth == 0:
                return match.end()
        return len(self.text)

    def length_of_pattern(self, i):
        """That of a regular expression such as `/a(b)?/` that begins here, or 0 for a division."""
        before = self.text[:i].rstrip()[-1:]
        match = re.compile(r"/(?![\s/*])(?:\\.|[^/\\\n])+/").match(self.text, i)
        return len(match[0]) if match and before in "(,=:[{" else 0

    # Edges of expressions and statements. Each is asked about the place in front of a character.

    def before(self, frame, i):
        i -= 1
        while i >= frame.start and (self.is_comment[i] or self.text[i].isspace()):
            i -= 1
        return i

    def after(self, frame, i):
        while i < frame.end and (self.is_comment[i] or self.text[i].isspace()):
            i += 1
        return i

    def operator_before(self, end):
        start = end
        while start > 0 and self.text[start - 1] in OPERATORS:
            start -= 1
        return self.text[start:end]

    def has_space_before(self, i):
        return i == 0 or self.text[i - 1].isspace()

    def continues_line_before(self, i):
        """Whether a line that begins here belongs to the one before, as `.first` or `&& isShown` does."""
        operator = re.compile("[" + re.escape(OPERATORS) + r"]*").match(self.text, i)[0]
        return self.text[i] in ".,:{" or (operator != "" and self.text[i + len(operator):][:1].isspace())

    def begins_statement(self, frame, i):
        if frame.kind != "{" or i >= frame.end or self.owner[i] is not frame or self.text[i].isspace() or self.is_comment[i]:
            return False
        last = self.before(frame, i)
        # The bracket or quotes that end a frame belong to the one around it too.
        if i > frame.start and self.owner[i - 1] is not frame:
            return False
        if last < frame.start or self.text[last] == ";":
            return True
        if "\n" not in self.text[last + 1:i] or self.continues_line_before(i) or self.text[last] == ",":
            return False
        operator = self.operator_before(last + 1)
        return operator == "" or not self.has_space_before(last + 1 - len(operator))

    def first_word(self, frame, i):
        """That of the statement around this place."""
        while i > frame.start and not self.begins_statement(frame, i):
            i -= 1
        match = re.compile(r"[@#]|\w+").match(self.text, i)
        return match[0] if match else ""

    def left_edge(self, frame, i, is_loose):
        """What begins here: a "statement", an "expression", or nothing. If it is loose, `&&`, `||` and
        `? :` belong to the expression."""
        if self.begins_statement(frame, i):
            return "statement"
        last = self.before(frame, i)
        if last < frame.start:
            return "statement" if frame.kind == "{" else "expression"
        if i < frame.end and self.owner[i] is not frame:
            return None
        tight = None if is_loose else "expression"
        char = self.text[last]
        if char == ",":
            return "expression"
        if char == ":":
            return "statement" if frame.kind == "{" and self.first_word(frame, last) in ("case", "default") else "expression"
        if last + 1 == i:
            return None
        if word := re.search(r"\b[a-z]+[?!]?$", self.text[max(frame.start, last - 10):last + 1]):
            if word[0] in BEFORE_EXPRESSION:
                return "expression"
            if word[0] == "in":
                return "expression" if self.first_word(frame, last) == "for" or frame.kind != "{" else "statement"
        operator = self.operator_before(last + 1)
        if operator in ASSIGNMENTS:
            return "expression"
        if operator in ("&&", "||") or (operator == "?" and self.has_space_before(last)):
            return tight
        return None

    def right_edge(self, frame, i, is_loose):
        """What ends here."""
        if i < frame.end and (self.owner[i] is not frame or self.is_comment[i] and self.is_comment[i - 1]):
            return None
        following = self.after(frame, i)
        if following >= frame.end:
            return "statement" if frame.kind == "{" else "expression"
        if self.begins_statement(frame, following) and following > i or self.text[following] == ";":
            return "statement"
        tight = None if is_loose else "expression"
        rest = self.text[following:following + 5]
        if rest[0] == ",":
            return "expression"
        if following == i:
            return None
        if rest[0] == ":" or re.match(r"(&&|\|\||\?)\s", rest):
            return tight
        if re.match(r"else\b", rest):
            return "expression"
        if rest[0] == "{" and self.first_word(frame, i - 1) in ("if", "else", "while", "for", "switch"):
            return "expression"
        return None

    def own(self, frame, pattern, start, end):
        """Whether the pattern is directly in this frame, and not in brackets, text or a comment."""
        return any(self.owner[match.start()] is frame and not self.is_comment[match.start()]
                   for match in re.compile(pattern).finditer(self.text, start, end))

    def declares(self):
        """Whether one of these statements declares something, or can't be in a block of its own."""
        whole = self.frames[0]
        for i in range(len(self.text)):
            if not self.begins_statement(whole, i):
                continue
            word = re.compile(r"[@#]|\w*").match(self.text, i)[0]
            if word in DECLARATIONS or word in ("@", "#"):
                return True
            if word == "guard" and re.match(r"guard\b[^{]*\b(let|var|case)\b", self.text[i:]):
                return True
        return False


class Alone(Exception):
    """Why a mutant can't have a switch."""


class Edit:
    """One place of a mutant: what the switch chooses instead of it."""

    def __init__(self, mutant, frame, start, end, new, form):
        self.mutant, self.frame, self.start, self.end, self.new, self.form = mutant, frame, start, end, new, form


class Mutant:
    def __init__(self, number, path, line):
        self.number, self.path, self.line = number, path, line
        self.old, self.new, self.tests = [], [], ""

    def change(self):
        def short(lines):
            text = " ".join(line.strip() for line in lines).strip()
            return text if len(text) <= 60 else text[:57] + "..."
        return f"{short(self.old)}  ->  {short(self.new) or '(left out)'}"

    def place(self, text):
        """Finds the old text, in which only the spaces around each line may differ."""
        pattern = r"[ \t]*\n[ \t]*".join(re.escape(line.strip()) for line in self.old)
        found = [match.span() for match in re.finditer(pattern, text)]
        lines = [(text.count("\n", 0, start) + 1, text.count("\n", 0, end) + 1) for start, end in found]
        if self.line is not None:
            here = [span for span, (first, last) in zip(found, lines) if first <= self.line <= last]
        else:
            here = found
        if len(here) == 1:
            self.start, self.end = here[0]
            self.line = text.count("\n", 0, self.start) + 1
            return None
        others = ", ".join(str(first) for first, _ in lines[:10])
        if not found:
            return f"{self.path} doesn't have this text: {self.old[0].strip()}"
        if not here:
            return f"{self.path} doesn't have this text on line {self.line}, but on: {others}"
        if self.line is not None:
            return f"{self.path}:{self.line} has this text {len(here)} times; write more of the line"
        return f"{self.path} has this text {len(here)} times; add the line to the path: {others}"

    def replacement(self):
        return "\n".join(self.new).strip()

    def edits(self, source):
        """What to switch. Raises Alone if there is no way."""
        text, new = source.text, self.replacement()
        old = text[self.start:self.end]
        head = 0
        while head < min(len(old), len(new)) and old[head] == new[head]:
            head += 1
        tail = 0
        while tail < min(len(old), len(new)) - head and old[-1 - tail] == new[-1 - tail]:
            tail += 1
        start, end = self.start + head, self.end - tail
        new = new[head:len(new) - tail]
        frame = min((frame for frame in reversed(source.frames) if frame.start <= start and end <= frame.end),
                    key=lambda frame: frame.end - frame.start)
        if frame.kind == '"':
            return self.edits_of_text(source, frame, start, end, new)
        return self.edits_of_code(source, frame, start, end, new)

    def edits_of_text(self, source, frame, start, end, new):
        text, owner = source.text, source.owner

        def is_between(i):
            """Not in an escape such as `\\n`, nor in code that is put into the text."""
            if i in (frame.start, frame.end):
                return True
            return owner[i] is frame and owner[i - 1] is frame and not (source.is_escaped[i] and self.is_inside_escape(source, i))
        while not is_between(start):
            start -= 1
            new = text[start] + new
        while not is_between(end):
            new += text[end]
            end += 1
        if any(char == "\n" and owner[i] is not frame for i, char in enumerate(text[start:end], start)):
            raise Alone("the text has code of several lines in it")
        old_lines, new_lines = text[start:end].split("\n"), new.split("\n")
        if any(line.endswith("\\") for line in old_lines[:-1] + new_lines[:-1]):
            raise Alone("a line of the text goes on in the next one")
        # One switch for each line, so that the text keeps its lines.
        last = len(old_lines) - 1
        edits, position = [], start
        for i, line in enumerate(old_lines):
            replacement = new_lines[i:i + 1] if i < last else new_lines[last:]
            replacement = ("\\" + "#" * frame.pounds + "n").join(
                part.strip() if i > 0 or k > 0 else part for k, part in enumerate(replacement))
            first = position + (len(line) - len(line.lstrip()) if i > 0 else 0)
            edits.append(Edit(self, frame, first, position + len(line), replacement, "text"))
            position += len(line) + 1
        return [edit for edit in edits if text[edit.start:edit.end] != edit.new]

    @staticmethod
    def is_inside_escape(source, i):
        """An escape is a backslash with what follows it. Two of them can be side by side."""
        first = i
        while first > 0 and source.is_escaped[first - 1]:
            first -= 1
        while first < i:
            pounds = len(re.compile(r"\\(#*)").match(source.text, first)[1])
            first += 2 + pounds
        return first != i

    def edits_of_code(self, source, frame, start, end, new):
        text = source.text
        is_loose = re.search(r"&&|\|\||\s[?:]\s", text[start:end] + "\n" + new) is not None
        old_start, old_end = start, end
        while not (left := source.left_edge(frame, start, is_loose)):
            start -= 1
        while not (right := source.right_edge(frame, end, is_loose)):
            end += 1
        new = text[start:old_start] + new + text[old_end:end]
        old, changed = text[start:end], Source(new)
        if left == "statement" and right == "statement":
            if Source(old).declares() or changed.declares():
                raise Alone("it changes a declaration")
            word = re.match(r"\s*(\w*)", old)[1]
            has_assignment = source.own(frame, r"\s[-+*/%]?=\s", start, end)
            if not old.strip() or not new.strip() or "\n" in old + new or word in CONTROL or has_assignment:
                return [Edit(self, frame, start, end, new, "statement")]
        is_list = source.own(frame, ",", start, end) or changed.own(changed.frames[0], ",", 0, len(new))
        if old.strip() and new.strip() and not is_list:
            return [Edit(self, frame, start, end, new, "expression")]
        if frame.kind == "{":
            raise Alone("it changes a list, or leaves out only a part of a statement")
        # An argument is added or left out, so the whole call is switched.
        new = text[frame.start - 1:start] + new + text[end:frame.end + 1]
        edits = self.edits_of_text if frame.parent.kind == '"' else self.edits_of_code
        return edits(source, frame.parent, frame.start - 1, frame.end + 1, new)


# The mutant's own change, or its whole switch, which can hold those of others, from one mark to
# the next OUT. They are only there until the lines are known.
OWN, SHARED, IN, OUT = "\ue000", "\ue001", "\ue002", "\ue003"


def marked(kind, number, text):
    return f"{kind}{number}{IN}{text}{OUT}"


def quoted(text, frame):
    pounds = "#" * frame.pounds
    if not frame.pounds:
        source = Source(text, Frame('"', 0, is_multiline=True))
        text = "".join("\\" + char if char == '"' and source.owner[i] is source.frames[0] and not source.is_escaped[i] else char
                       for i, char in enumerate(text))
    return f'{pounds}"{text}"{pounds}'


def switched(edit, old):
    """The code that chooses between the old text and the mutant."""
    frame, number = edit.frame, edit.mutant.number
    line = "" if frame.is_in_text() else "\n"

    def bracketed(text):
        # A comment at the end would hide the bracket.
        return "(" + text + ("\n" if "//" in text and line else "") + ")"
    if edit.form == "text":
        result = "\\" + "#" * frame.pounds + f"(ChidoriMutant.pick({number}, {quoted(edit.new, frame)}, {quoted(old, frame)}))"
    elif edit.form == "statement":
        mutated = marked(OWN, number, f"if ChidoriMutant.on({number}) {{ {line}{edit.new}{line} }}")
        result = f"{mutated} else {{ {line}{old}{line} }}{line}"
    else:
        mutated = marked(OWN, number, f"ChidoriMutant.on({number}) ? {bracketed(edit.new)} :")
        result = f"({line}{mutated}{line or ' '}{bracketed(old)})"
    return marked(SHARED, number, result)


def with_switches(text, edits, start, end):
    """The text between two places. A mutant inside another, or at the same place, is in its old text."""
    result = []
    edits = sorted(edits, key=lambda edit: (edit.start, -edit.end, edit.mutant.number))
    while edits:
        first = edits.pop(0)
        inside = [edit for edit in edits if edit.end <= first.end]
        old = with_switches(text, inside, first.start, first.end)
        result += [text[start:first.start], switched(first, old)]
        start = first.end
        edits = [edit for edit in edits if edit not in inside]
    return "".join(result + [text[start:end]])


def without_marks(text):
    """The text, and for each mark its kind, its mutant and its first and last line."""
    clean, open_marks, places, line = [], [], [], 1
    for token in re.split(f"([{OWN}{SHARED}][0-9]+{IN}|{OUT})", text):
        if token[:1] in (OWN, SHARED) and token:
            open_marks.append((token[0], int(token[1:-1]), line))
        elif token == OUT:
            kind, number, first = open_marks.pop()
            places.append((kind, number, first, line))
        else:
            clean.append(token)
            line += token.count("\n")
    return "".join(clean), places


def overlap(one, other):
    """Whether two places cross. One inside the other is fine, and so are equal ones."""
    if (one.start, one.end) == (other.start, other.end):
        return False
    if one.start == one.end or other.start == other.end:
        return one.start <= other.end and other.start <= one.end
    is_apart = one.end <= other.start or other.end <= one.start
    is_inside = (one.start <= other.start and other.end <= one.end) or (other.start <= one.start and one.end <= other.end)
    return not is_apart and not is_inside


def read_list(path):
    mutants, problems = [], []
    # Not splitlines(), which also ends a line at characters that may be in a text.
    for number, line in enumerate(Path(path).read_text().split("\n"), 1):
        if not line.strip() or line.startswith("#"):
            continue
        if line[0] in "-+" or line.startswith("tests:"):
            if not mutants:
                problems.append(f"line {number}: a path has to come first")
            elif line.startswith("tests:"):
                mutants[-1].tests = line[6:].strip()
            else:
                lines = mutants[-1].old if line[0] == "-" else mutants[-1].new
                lines.append(line[2:] if line[1:2] == " " else line[1:])
        else:
            match = re.fullmatch(r"(.+?)(?::([0-9]+))?", line.strip())
            mutants.append(Mutant(len(mutants) + 1, match[1], int(match[2]) if match[2] else None))
    if not mutants and not problems:
        problems.append("the list is empty")
    return mutants, problems


def original(tree, path):
    """The file as the commit has it, or None."""
    result = subprocess.run(["git", "-C", tree, "show", f"HEAD:./{path}"], capture_output=True)
    return result.stdout.decode() if result.returncode == 0 else None


def load(list_path, tree):
    """The mutants, each with its place, and the sources by path."""
    mutants, problems = read_list(list_path)
    sources = {path: original(tree, path) for path in {mutant.path for mutant in mutants}}
    for mutant in mutants:
        text, problem = sources[mutant.path], None
        if text is None:
            problem = f"the commit has no file {mutant.path}"
        elif not "".join(mutant.old).strip():
            problem = "a line with - has to say what is changed"
        elif [line.strip() for line in mutant.old] == [line.strip() for line in mutant.new]:
            problem = "it changes nothing"
        else:
            problem = mutant.place(text)
        if problem:
            problems.append(f"mutant {mutant.number}: {problem}")
    if problems:
        print("\n".join(f"error: {problem}" for problem in problems), file=sys.stderr)
        sys.exit(2)
    return mutants, {path: Source(text) for path, text in sources.items()}


def read(list_path, tree, work):
    mutants, sources = load(list_path, tree)
    alone, edits = [], {path: [] for path in sources}
    for mutant in mutants:
        try:
            if not mutant.path.endswith(".swift"):
                raise Alone("it isn't Swift")
            own = mutant.edits(sources[mutant.path])
            for other in edits[mutant.path]:
                if any(overlap(edit, other) for edit in own):
                    raise Alone(f"its place crosses that of {other.mutant.number}")
            edits[mutant.path] += own
        except Alone as reason:
            alone.append(f"{mutant.number}\t{reason}\n")
    (work / "mutants").write_text("".join(
        f"{mutant.number}\t{mutant.path}:{mutant.line}\t{mutant.tests}\t{mutant.change()}\n" for mutant in mutants))
    (work / "alone").write_text("".join(alone))


def numbers_alone(work):
    return {int(line.split("\t")[0]) for line in (work / "alone").read_text().splitlines()}


def put(list_path, tree, work, number=None):
    mutants, sources = load(list_path, tree)
    alone, places = numbers_alone(work), []
    for path, source in sources.items():
        text = source.text
        chosen = [mutant for mutant in mutants if mutant.path == path and mutant.number == number]
        switchable = [mutant for mutant in mutants if mutant.path == path and mutant.number not in alone]
        if chosen:
            text = text[:chosen[0].start] + chosen[0].replacement() + text[chosen[0].end:]
        elif switchable:
            edits = [edit for mutant in switchable for edit in mutant.edits(source)]
            text, marks = without_marks(with_switches(text, edits, 0, len(text)))
            text += SWITCH.replace("SIZE", str(len(mutants) + 1))
            places += [f"{path}\t{'own' if kind == OWN else 'shared'}\t{mutant}\t{first}\t{last}\n"
                       for kind, mutant, first, last in marks]
        file = Path(tree) / path
        # So that only what changed is built again.
        if file.read_bytes() != text.encode():
            file.write_bytes(text.encode())
    (work / "places").write_text("".join(places))


# The compiler's own form, and the one that `swift build` makes of it.
ERROR = re.compile(r"^(?:(/.+?\.swift):([0-9]+):[0-9]+: error:|error: (/.+?\.swift):([0-9]+):[0-9]+:?) (.*)$", re.M)


def blame(list_path, tree, work, log):
    """Finds the mutants at the lines of the errors, or else those in the same file, or else all."""
    places = [line.split("\t") for line in (work / "places").read_text().splitlines()]
    reasons = {}
    for match in ERROR.finditer(Path(log).read_text(errors="replace")):
        path, line = match[1] or match[3], int(match[2] or match[4])
        here = [place for place in places if path.endswith("/" + place[0])]
        at_line = [place for place in here if int(place[3]) <= line <= int(place[4])]
        for place in [place for place in at_line if place[1] == "own"] or at_line or here:
            reasons.setdefault(int(place[2]), match[5])
    if not reasons:
        reasons = {int(place[2]): "the build with all switches failed" for place in places}
    with open(work / "alone", "a") as file:
        for number, reason in sorted(reasons.items()):
            file.write(f"{number}\twith a switch: {reason}\n")
    sys.exit(0 if reasons else 1)


if __name__ == "__main__":
    command, list_path, tree, work = sys.argv[1:5]
    rest = sys.argv[5:]
    if command == "put":
        rest = [int(number) for number in rest]
    {"read": read, "put": put, "blame": blame}[command](list_path, tree, Path(work), *rest)
