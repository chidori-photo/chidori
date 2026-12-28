#!/usr/bin/env python3
"""Put a list of mutants into Swift sources, each behind a switch (try-mutants.sh).

Usage: mutant-switches.py read  LIST TREE WORK
       mutant-switches.py put   LIST TREE WORK NUMBER
       mutant-switches.py blame LIST TREE WORK BUILD_LOG
       mutant-switches.py rest  LIST TREE WORK [NUMBER...]

TREE is a checkout of the commit, and WORK a folder for notes. `read` checks the list, and
writes `mutants` (number, place, tests and change of each) and `alone` (number and reason of
those that can't have a switch). `put` writes the sources with a switch for each of the
others, or with only NUMBER in its file, without one; 0 is none. `blame` adds those to `alone`
that a failed build complains about, and fails if there is none left to add. `rest` prints
these mutants as a list.

An expression becomes `(on(1) ? (new) : (old))`, a statement `if on(1) { new } else { old }`,
and a part of a text, such as SQL, `\\((on(1) ? "new" : "old"))`. Each is wrapped as the list
has it. If it is only a part of an expression, that would change what the code means also
without a mutant, so what stands around it is checked first.
"""
import io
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
}
"""

BINARY = r"[/=\-+!*%<>&|^~?]+"
# An expression can begin after these, and end before those.
BEFORE_EXPRESSION = re.compile(r"[(\[,]$|\s[-+*/%]?=$|\b(return|throw|if|guard|while|where|switch|try[?!]?|await)$")
AFTER_EXPRESSION = re.compile(r"[)\],:{]|(else|where)\b")
# What can't stand in brackets.
STATEMENT = re.compile(r"\s*(return|throw|if|guard|while|for|switch|do|repeat|break|continue|fallthrough)\b|.*(\n|\s[-+*/%]?=\s)")
# In a block of its own, a name would be gone after it, and `defer` would run too early.
DECLARATION = re.compile(r"(^|[;\n])\s*(guard\b.*\b(let|var|case)\b|(?!(if|while|for|switch|return)\b)[^\n;=]*"
                         r"(?<!\.)\b(let|var|func|struct|class|enum|actor|extension|typealias|import|defer|case|default)\b)")


class Alone(Exception):
    """Why a mutant can't have a switch."""


class Literal:
    """A text in quotes."""

    def __init__(self, pounds, quotes):
        self.pounds, self.quotes, self.indentation = pounds, quotes, ""


def scan(text):
    """The code, in which quotes stand for each text and spaces for each comment, and for each place in
    front of a character what it is in: a text, or None for code. It is False inside an escape or a comment."""
    code, places, stack, i = list(text), [False] * (len(text) + 1), [], 0
    while i < len(text):
        inside = stack[-1] if stack and isinstance(stack[-1], Literal) else None
        places[i] = inside
        length, fill = 1, None
        if inside:
            fill = '"'
            if text.startswith(inside.quotes + inside.pounds, i):
                length = len(inside.quotes + inside.pounds)
                inside.indentation = re.search(r"[ \t]*$", text[:i])[0]
                stack.pop()
            elif text.startswith("\\" + inside.pounds, i):
                length = 1 + len(inside.pounds)
                if text.startswith("(", i + length):
                    code[i:i + length] = fill * length
                    i, fill = i + length, None
                    length = 1
                    stack.append("(")
                else:
                    length += 1
        elif comment := re.compile(r"//[^\n]*").match(text, i):
            length, fill = len(comment[0]), " "
        elif text.startswith("/*", i):
            length, fill = length_of_comment(text, i), " "
        elif quotes := re.compile(r'(#*)("""|")').match(text, i):
            length, fill = len(quotes[0]), '"'
            stack.append(Literal(quotes[1], quotes[2]))
        # A regular expression such as `/a(b)?/`, and not a division.
        elif text[i] == "/" and re.search(r"[(,=:[{]\s*$", text[:i]) and (
                pattern := re.compile(r"/(?![\s/*])(\\.|[^/\\\n])+/").match(text, i)):
            length, fill = len(pattern[0]), '"'
        elif text[i] in "([{":
            stack.append(text[i])
        elif text[i] in ")]}" and stack:
            stack.pop()
        if fill:
            code[i:i + length] = fill * len(text[i:i + length])
        i += length
    if i == len(text):
        places[i] = None
    return "".join(code), places


def length_of_comment(text, i):
    depth = 0
    for match in re.compile(r"/\*|\*/").finditer(text, i):
        depth += 1 if match[0] == "/*" else -1
        if depth == 0:
            return match.end() - i
    return len(text) - i


def outside_brackets(code):
    """The code with spaces for what is in brackets."""
    result, stack = [], []
    for char in code:
        if char in ")]}" and (not stack or stack.pop() + char not in ("()", "[]", "{}")):
            raise Alone("its brackets or quotes don't match")
        result.append(" " if stack else char)
        if char in "([{":
            stack.append(char)
    if stack:
        raise Alone("its brackets or quotes don't match")
    return "".join(result)


def are_statements(before, after):
    """Whether a new line between them ends a statement, unlike one in front of `.first` or `&& isShown`."""
    return not re.search(rf"(\s{BINARY}|,)$", before) and not re.match(rf"[.,:{{]|{BINARY}\s", after)


class Mutant:
    def __init__(self, number, path, line):
        self.number, self.path, self.line = number, path, line
        self.old, self.new, self.tests = [], [], ""

    def change(self):
        def short(lines):
            text = " ".join(line.strip() for line in lines).strip()
            return text if len(text) <= 60 else text[:57] + "..."
        return f"{short(self.old)}  ->  {short(self.new) or '(left out)'}"

    def as_list(self):
        lines = [f"{self.path}:{self.line}"] + ["- " + line for line in self.old] + ["+ " + line for line in self.new]
        return "\n".join(lines + ([f"tests: {self.tests}"] if self.tests else [])) + "\n"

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

    def wrap(self, text, code, places):
        """Sets what comes before and after the old text. Raises Alone if there is no way."""
        new, literal = self.replacement(), places[self.start]
        if literal is False or places[self.end] is False:
            raise Alone("it begins or ends inside an escape or a comment")
        if literal is not places[self.end]:
            raise Alone("it begins in a text and ends in code, or the other way round")
        if literal:
            # In quotes of the same kind, both mean what they do now.
            begin, end = literal.pounds + literal.quotes, literal.quotes + literal.pounds
            if literal.quotes == '"""':
                begin, end = f"{begin}\n{literal.indentation}", f"\n{literal.indentation}{end}"
            self.before = f"\\{literal.pounds}((ChidoriMutant.on({self.number}) ? {begin}{new}{end} : {begin}"
            self.after = f"{end}))"
            return
        # A comment at the end would hide what follows.
        old_code, new_code = (code.rstrip("; \t\n") for code in (code[self.start:self.end], scan(new)[0]))
        self.end, new = self.start + len(old_code), new[:len(new_code)]
        if self.is_statement(text, code, outside_brackets(old_code), outside_brackets(new_code)):
            self.before, self.after = f"if ChidoriMutant.on({self.number}) {{ {new} }} else {{ ", " }"
        else:
            self.before, self.after = f"(ChidoriMutant.on({self.number}) ? ({new}) : (", "))"

    def is_statement(self, text, code, old, new):
        """Or else an expression."""
        before, after = code[:self.start].rstrip(), code[self.end:].lstrip()
        begins_line = "\n" in code[len(before):self.start] and are_statements(before, code[self.start:])
        ends_line = "\n" in code[self.end:len(code) - len(after)] and are_statements(code[:self.end], after)
        begins = begins_line or before[-1:] in ("", "{", ";", ":") or re.search(r"\bin$", before)
        ends = ends_line or after[:1] in ("", "}", ";")
        if begins and (DECLARATION.search(old) or DECLARATION.search(new)):
            raise Alone("it changes a declaration")
        if not new and not (begins and ends):
            raise Alone("only a whole statement or a part of a text can be left out")
        neighbor = None
        if not begins and not BEFORE_EXPRESSION.search(before):
            neighbor = f"`{text[:self.start].split()[-1]}` comes right before it"
        elif not ends and not AFTER_EXPRESSION.match(after):
            neighbor = f"`{text[self.end:].split()[0]}` comes right after it"
        if neighbor:
            raise Alone(f"it isn't a whole expression or statement: {neighbor}")
        if begins and ends and (not new or STATEMENT.match(old) or STATEMENT.match(new)):
            return True
        if "," in old + new:
            raise Alone("it changes a list; name one item, or all with the brackets")
        return False


def write_switches(out, spans, text, mutants, start, end):
    """Writes the text between two places. A mutant inside another, or at the same place, is in its old text."""
    while mutants:
        first, rest = mutants[0], mutants[1:]
        out.write(text[start:first.start])
        begin = out.tell()
        out.write(first.before)
        end_of_own = out.tell()
        inside = [mutant for mutant in rest if mutant.end <= first.end]
        write_switches(out, spans, text, inside, first.start, first.end)
        out.write(first.after)
        spans.append((first.number, begin, end_of_own, out.tell()))
        start, mutants = first.end, rest[len(inside):]
    out.write(text[start:end])


def crosses(one, other):
    """Whether two places overlap, and neither is inside the other."""
    first, second = sorted((one, other), key=lambda mutant: (mutant.start, -mutant.end))
    return second.start < first.end < second.end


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
    """The mutants, each with its place, and the texts by path."""
    mutants, problems = read_list(list_path)
    texts = {path: original(tree, path) for path in {mutant.path for mutant in mutants}}
    for mutant in mutants:
        text = texts[mutant.path]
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
    return mutants, texts


def read(list_path, tree, work):
    mutants, texts = load(list_path, tree)
    (work / "mutants").write_text("".join(
        f"{mutant.number}\t{mutant.path}:{mutant.line}\t{mutant.tests}\t{mutant.change()}\n" for mutant in mutants))
    scans = {path: scan(text) for path, text in texts.items() if path.endswith(".swift")}
    alone, wrapped = [], []
    for mutant in mutants:
        try:
            if mutant.path not in scans:
                raise Alone("it isn't Swift")
            mutant.wrap(texts[mutant.path], *scans[mutant.path])
            for other in wrapped:
                if other.path == mutant.path and crosses(mutant, other):
                    raise Alone(f"its place crosses that of {other.number}")
            wrapped.append(mutant)
        except Alone as reason:
            alone.append(f"{mutant.number}\t{reason}\n")
    (work / "alone").write_text("".join(alone))


def put(list_path, tree, work, number):
    mutants, texts = load(list_path, tree)
    alone = {int(line.split("\t")[0]) for line in (work / "alone").read_text().splitlines()}
    notes = []
    for path, text in texts.items():
        chosen = [mutant for mutant in mutants if mutant.path == path and mutant.number == int(number)]
        switchable = [mutant for mutant in mutants if mutant.path == path and mutant.number not in alone]
        if chosen:
            text = text[:chosen[0].start] + chosen[0].replacement() + text[chosen[0].end:]
        elif switchable:
            code, places = scan(text)
            for mutant in switchable:
                mutant.wrap(text, code, places)
            out, spans = io.StringIO(newline=""), []
            switchable.sort(key=lambda mutant: (mutant.start, -mutant.end))
            write_switches(out, spans, text, switchable, 0, len(text))
            text = out.getvalue() + SWITCH.replace("SIZE", str(len(mutants) + 1))
            notes += ["\t".join(map(str, (path, *span))) + "\n" for span in spans]
        file = Path(tree) / path
        # So that only what changed is built again.
        if file.read_bytes() != text.encode():
            file.write_bytes(text.encode())
    (work / "spans").write_text("".join(notes))


# The compiler's own form, and the one that `swift build` makes of it.
ERROR = re.compile(r"^(?:(/.+?\.swift):([0-9]+):([0-9]+): error:|error: (/.+?\.swift):([0-9]+):([0-9]+):?) (.*)$", re.M)


def blame(list_path, tree, work, log):
    """Finds the mutants at the places of the errors, or else those in the same file, or else all."""
    spans = [line.split("\t") for line in (work / "spans").read_text().splitlines()]
    spans = [(path, *map(int, numbers)) for path, *numbers in spans]
    reasons = {}
    for match in ERROR.finditer(Path(log).read_text(errors="replace")):
        file, line, column, reason = match[1] or match[4], int(match[2] or match[5]), int(match[3] or match[6]), match[7]
        here = [span for span in spans if file.endswith("/" + span[0])]
        if not here:
            continue
        lines = (Path(tree) / here[0][0]).read_bytes().split(b"\n")
        # The compiler counts bytes in a line.
        place = len(b"\n".join(lines[:line - 1] + [lines[line - 1][:column - 1]]).decode(errors="replace"))
        own = [span for span in here if span[2] <= place < span[3]]
        around = [span for span in here if span[2] <= place < span[4]]
        for span in own or around or here:
            reasons.setdefault(span[1], reason)
    if not reasons:
        reasons = {span[1]: "the build with all switches failed" for span in spans}
    with open(work / "alone", "a") as file:
        for number, reason in sorted(reasons.items()):
            file.write(f"{number}\twith a switch: {reason}\n")
    sys.exit(0 if reasons else 1)


def rest(list_path, tree, work, *numbers):
    mutants, _ = load(list_path, tree)
    for mutant in mutants:
        if str(mutant.number) in numbers:
            print(mutant.as_list())


if __name__ == "__main__":
    command, list_path, tree, work = sys.argv[1:5]
    {"read": read, "put": put, "blame": blame, "rest": rest}[command](list_path, tree, Path(work), *sys.argv[5:])
