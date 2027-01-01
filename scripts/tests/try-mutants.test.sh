#!/usr/bin/env bash
# Tests for scripts/try-mutants.sh, through `just mutants`, in a throwaway repository and with
# a fake `swift`, and for the switches that it puts into the code, with the real compiler.
# Usage: scripts/tests/try-mutants.test.sh
set -euo pipefail
# shellcheck source=scripts/tests/git-environment.sh
. "$(dirname "$0")/git-environment.sh"

root="$(cd "$(dirname "$0")/../.." && pwd)"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export WORK="$work" CHIDORI_SLOT_DIR="$work/slots"
unset CHIDORI_TEST_LOG CHIDORI_SLOT CHIDORI_NICE GITHUB_ACTIONS
failures=0

check() {
  if "${@:2}"; then
    echo "ok: $1"
  else
    printf 'FAILED: %s; the output was:\n%s\n' "$1" "$(cat "$work/output" 2>/dev/null)"
    failures=$((failures + 1))
  fi
}
says() { grep -Fq -- "$1" "$work/output"; }
is() { if [[ "$1" != "$2" ]]; then diff <(echo "$1") <(echo "$2"); fi; }

# The switches, in a real program. Each line that it prints shows one of the changed places.
# With a mutant switched on, only its line may change, to what is behind "# prints".
cat > "$work/main.swift" <<'SWIFT'
struct Failure: Error {}
final class Window {
    var shown: [Int] = [1, 2]
    var title: String? = "Rome" { didSet { if title == nil { shown = [9] } } }
    func close() { shown.removeAll(); title = "closed" }
    func open(_ id: Int, inFront: Bool = false) -> String { "\(id) \(inFront)" }
}
func isEnough(_ stars: Int, _ least: Int) -> Bool { stars >= least }
func all(_ a: Bool, _ b: Bool, _ c: Bool) -> Bool {
    return a && b && c
}
func total(_ a: Int, _ b: Int, _ c: Int) -> Int { (a + b) * c - a + b }
func name(_ isFirst: Bool) -> String { isFirst ? "first" : "last" }
func checked(_ number: Int) throws -> Int {
    guard number > 0 else { throw Failure() }
    return number // The same.
}
func half(_ number: Int) throws -> Int { number / 2 }
func twice(_ number: Int) throws -> Int { try half(number) * 2 }
func sql(_ kind: String) -> String {
    """
    SELECT "id" FROM items
    WHERE rating >= 3
        AND kind = '\([kind, "x"].joined(separator: ", "))'
        AND missing = 0
    """
}
func order(_ number: Int) -> String {
    switch number {
    case 0: "none"
    case 1, 2:
        "few"
    default: "many"
    }
}
func evenOnes(_ numbers: [Int]) -> [Int] {
    numbers
        .filter { $0.isMultiple(of: 2) }
        .sorted(by: >)
}
func steps() -> [String] {
    var done: [String] = []
    func note(_ step: String) { done.append(step) }
    note("a")
    note("b") // The second.
    note("a")
    if done.count > 2, done[0] == "a" { done.append("c") }
    return done
}
func count(_ kind: Int) -> Int {
    var count = 1
    switch kind {
    case 0: count = 5
    default: break
    }
    return count
}
func hasBracket(_ text: String) -> Bool { text.contains(/["(]/) && !text.isEmpty }
func larger(_ one: Int, _ other: Int) -> Int {
    return max(
        one,
        other
    ) + 1
}
func folded() -> String {
    """
    one \
    line
    \(max(
        1,
        2
    )) of 2
    """
}
func lines(_ name: String) -> String { "\(name)\n\(name)" }
enum Size: Int { case small = 1, large }
/// Like the queries in the catalog: what is put into the text also adds a value to a list.
func query(_ least: Int) -> String {
    var values: [Int] = []
    func argument(_ value: Int) -> String { values.append(value); return "?\(values.count)" }
    let sql = """
        SELECT id FROM items
        WHERE kind = \(argument(1))
            AND rating >= \(argument(least))
        """
    let order = "ORDER BY \(argument(7))"
    return "\(sql) \(order) \(values)"
}

print("isEnough", isEnough(3, 3), isEnough(2, 3))
print("all", all(false, false, true), all(true, true, true), all(false, true, false))
print("total", total(5, 3, 2))
print("name", name(true), name(false))
print("checked", (try? checked(0)) ?? -1, (try? checked(2)) ?? -1)
print("twice", (try? twice(2)) ?? -1)
print("sql", sql("raw").split(separator: "\n").joined(separator: "|"))
print("order", order(0), order(1), order(3))
print("evenOnes", evenOnes([1, 2, 4]))
print("steps", steps().joined())
let window = Window()
window.title = nil
print("title", window.shown)
window.close()
print("close", window.shown, window.title ?? "none")
print("open", window.open(1, inFront: true))
print("count", count(0), count(1))
print("hasBracket", hasBracket("("))
print("larger", larger(1, 2))
print("folded", folded().debugDescription)
print("lines", lines("a").debugDescription)
print("size", Size.small.rawValue)
print("query", query(3).split(separator: "\n").joined(separator: "|"))
SWIFT
cat > "$work/switches.txt" <<'LIST'
main.swift
- stars >= least
+ stars > least
# prints: isEnough false false

main.swift
- a && b && c
+ a && b || c
# prints: all true true false

main.swift
- "first"
+ "1st"
# alone: it isn't a whole expression or statement

main.swift
- isFirst ? "first" : "last"
+ isFirst ? "last" : "first"
# prints: name last first

main.swift
- guard number > 0 else { throw Failure() }
# prints: checked 0 2

# A comment at the end must not hide what follows.
main.swift
- return number // The same.
+ return number + 1 // The same.
# prints: checked -1 3

main.swift
- try half(number) * 2
+ try half(number) * 3
# prints: twice 3

# In a text, any part will do.
main.swift
- WHERE rating >=
+ WHERE rating >
# prints: sql SELECT "id" FROM items|WHERE rating > 3|    AND kind = 'raw, x'|    AND missing = 0

# Two at the same place.
main.swift
- WHERE rating >=
+ WHERE rating <
# prints: sql SELECT "id" FROM items|WHERE rating < 3|    AND kind = 'raw, x'|    AND missing = 0

# Text with code and quotes in it, and several lines.
main.swift
-         AND kind = '\([kind, "x"].joined(separator: ", "))'
-         AND missing = 0
+         AND "kind" = '\(kind)'
# prints: sql SELECT "id" FROM items|WHERE rating >= 3|    AND "kind" = 'raw'

# One inside another.
main.swift
- [kind, "x"].joined(separator: ", ")
+ [kind, "x"].joined(separator: "+")
# prints: sql SELECT "id" FROM items|WHERE rating >= 3|    AND kind = 'raw+x'|    AND missing = 0

# What is put into the text runs only for the one that is switched on.
main.swift
- AND rating >= \(argument(least))
# prints: query SELECT id FROM items|WHERE kind = ?1|     ORDER BY ?2 [1, 7]

main.swift
- rating >= \(argument(least))
+ rating > \(argument(least + 1))
# prints: query SELECT id FROM items|WHERE kind = ?1|    AND rating > ?2 ORDER BY ?3 [1, 4, 7]

main.swift
- ORDER BY \(argument(7))
+ ORDER BY \(argument(8)) DESC
# prints: query SELECT id FROM items|WHERE kind = ?1|    AND rating >= ?2 ORDER BY ?3 DESC [1, 3, 8]

main.swift:30
- "none"
+ "zero"
# prints: order zero few many

main.swift
- "few"
+ "some"
# prints: order none some many

main.swift
- numbers
-         .filter { $0.isMultiple(of: 2) }
-         .sorted(by: >)
+ numbers
+         .sorted(by: >)
# prints: evenOnes [4, 2, 1]

main.swift
- $0.isMultiple(of: 2)
+ $0.isMultiple(of: 4)
# prints: evenOnes [4]

# A shared function that one of its callers doesn't call.
main.swift:46
- note("a")
# prints: steps ab

main.swift
- done[0] == "a"
+ done[0] == "b"
# prints: steps aba

# State that outlives its use.
main.swift
- shown.removeAll();
# prints: close [9] closed

main.swift
- if title == nil { shown = [9] }
# prints: title [1, 2]

main.swift
- title = "closed"
+ title = "shut"
# prints: close [] shut

main.swift
- window.open(1, inFront: true)
+ window.open(1)
# prints: open 1 false

main.swift
- note("b") // The second.
+ note("c") // The third.
# prints: steps acac

main.swift
- count = 5
+ break
# prints: count 1 1

main.swift
- text.contains(/["(]/) && !text.isEmpty
+ text.contains(/["(]/) && text.isEmpty
# prints: hasBracket false

main.swift
- \n\(name)
+ \t\(name)
# prints: lines "a\ta"

# A line of the text that goes on in the next one, and code of several lines in it.
main.swift
- one \
-     line
+ two \
+     lines
# prints: folded "two lines\n2 of 2"

main.swift
- \(max(
-         1,
-         2
-     )) of
+ \(max(
+         3,
+         4
+     )) from
# prints: folded "one line\n4 from 2"

# These have no switch, and the rest stays as it is.
main.swift
- case small = 1
+ case small = 2
# alone: it changes a declaration

main.swift
- var done: [String] = []
# alone: it changes a declaration

main.swift
- return done
+ return missing
# alone: with a switch: cannot find 'missing' in scope

main.swift
- rating >= 3
-         AND
+ stars < 4 AND
# alone: its place crosses that of 8

# With a switch, these would change the program also without a mutant, or mean something else.
main.swift
- b && c
+ b || c
# alone: it isn't a whole expression or statement

main.swift
- a && b
+ a || b
# alone: it isn't a whole expression or statement

main.swift
- c - a
+ a - c
# alone: it isn't a whole expression or statement

main.swift
- .sorted(by: >)
+ .sorted(by: <)
# alone: it isn't a whole expression or statement

main.swift
- 1, inFront: true
+ 2, inFront: true
# alone: it changes a list; name one item, or all with the brackets

main.swift
- , inFront: true
# alone: only a whole statement or a part of a text can be left out

main.swift
- Failure() }
+ Window() }
# alone: its brackets or quotes don't match

main.swift
- n\(name)
+ t\(name)
# alone: it begins or ends inside an escape or a comment

main.swift
- 1,
-         2
-     )) of
+ 3,
+         4
+     )) from
# alone: it begins in a text and ends in code, or the other way round
LIST

if [[ $(uname) == Darwin ]]; then
  git init --quiet "$work/program"
  cp "$work/main.swift" "$work/program"
  git -C "$work/program" add .
  git -C "$work/program" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false \
    commit --quiet -m program
  mkdir "$work/notes"
  switches() { /usr/bin/python3 "$root/scripts/mutant-switches.py" "$1" "$work/switches.txt" "$work/program" "$work/notes" "${@:2}"; }
  # Not in a build slot: these are four runs of the compiler, one after another, each on this one
  # small file. That takes seconds on one core, and waiting for a slot can take 15 minutes.
  compile() { swiftc -swift-version 6 -suppress-warnings -o "$work/$1" "$work/program/main.swift" > "$work/output" 2>&1; }
  compile original
  "$work/original" > "$work/without"
  check "the switches are put in" switches read
  switches put 0
  # As the script does: those that the compiler complains about lose their switch.
  while ! compile switched; do
    if ! switches blame "$work/output"; then break; fi
    switches put 0
  done
  is_unchanged() { CHIDORI_MUTANT=0 "$work/switched" 2>&1 | diff "$work/without" -; }
  check "without a mutant the program does the same" is_unchanged
  # prints NUMBER TEXT — the lines that this mutant changes.
  prints() { is "$2" "$(CHIDORI_MUTANT=$1 "$work/switched" 2>&1 | diff "$work/without" - | sed -n 's/^> //p')"; }
  number=0
  while IFS= read -r line; do
    case $line in
      main.swift*) number=$((number + 1)) ;;
      "# prints: "*) check "mutant $number does what it says" prints "$number" "${line#\# prints: }" ;;
      "# alone: "*) check "mutant $number has no switch" grep -q "^$number	${line#\# alone: }" "$work/notes/alone" ;;
    esac
  done < "$work/switches.txt"
  check "the others have one" is "3 31 32 33 34 35 36 37 38 39 40 41 42 43" "$(cut -f 1 "$work/notes/alone" | sort -n | paste -sd " " -)"
  switches put 31
  compile alone
  check "one without a switch is put in as it is" is "size 2" "$("$work/alone" | diff "$work/without" - | sed -n 's/^> //p')"
  touch -t 200101010000 "$work/program/main.swift"
  switches put 31
  check "a file that stays the same isn't written, and so not built again" test "$work/without" -nt "$work/program/main.swift"
  mkdir "$work/noted"
  CHIDORI_MUTANTS_REACHED="$work/noted" "$work/switched" > /dev/null
  check "it notes which places run" test -e "$work/noted/1"
else
  echo "skipped: the switches in a real program, which need macOS"
fi

# The whole script, with a fake `swift`. The tests are the lines of $WORK/tests: the ID, and the
# numbers of the mutants that make it fail. $WORK/reaches has a mutant and a test target that
# gets there in each line.
mkdir "$work/bin"
cat > "$work/bin/swift" <<'SH'
#!/usr/bin/env bash
# asks — a merge comes now, and waits for a slot.
asks() {
  touch "$WORK/merge.asked"
  for ((i = 0; i < 300; i++)); do if grep -qs "Waiting for a build slot" "$WORK/merge.says"; then break; fi; sleep 0.1; done
}
if [[ $1 == build ]]; then
  if [[ -n ${BUILD_ASKS:-} ]]; then asks; fi
  printf '%s\n' "$*" >> "$WORK/build.arguments"
  if [[ -n ${BUILD_STATUS:-} ]]; then exit "$BUILD_STATUS"; fi
  sum=$(cat $(find Sources -name '*.swift' | sort) | cksum)
  if [[ $sum != "$(tail -n 1 "$WORK/builds" 2>/dev/null)" ]]; then echo "$sum" >> "$WORK/builds"; fi
  # In the two forms that the real one has. What the compiler refuses: a raw value that isn't constant, and a name that nobody knows.
  awk -v folder="$PWD" '
    place = index($0, "case one = (") { print "error: " folder "/" FILENAME ":" FNR ":" place + 11 " raw value must be a literal"; bad = 1 }
    /sideways/ { print folder "/" FILENAME ":" FNR ":" index($0, " : (") + 4 ": error: no type fits"; bad = 1 }
    /farAway/ { print folder "/" FILENAME ":1:1: error: this has another type"; bad = 1 }
    /unknown/ { print "error: SwiftCompile " folder "/" FILENAME " failed"; print folder "/" FILENAME ":" FNR ":" index($0, "unknown") ": error: cannot find it in scope"; bad = 1 }
    END { if (bad) print "error: Build failed"; exit bad }' $(find Sources -name '*.swift' | sort)
  status=$?
  if [[ -n ${READ_ONLY:-} ]]; then chmod a-w "$READ_ONLY"; fi
  exit $status
fi
echo "$CHIDORI_MUTANT $*" >> "$WORK/runs"
rm -rf "$WORK/seen.$CHIDORI_MUTANT"
cp -R Sources "$WORK/seen.$CHIDORI_MUTANT"
held=0
for i in 1 2 3; do
  if [[ -x /usr/bin/lockf ]]; then /usr/bin/lockf -s -t 0 15; else flock -n 15; fi 15>"$WORK/slots/$i" || held=$((held + 1))
done
echo "$held" >> "$WORK/held"
# slot.sh makes this folder where it also ends what takes too long.
if [[ $CHIDORI_SLOT_DIR == "$WORK/slots" || ! -e $CHIDORI_SLOT_DIR/1 ]]; then touch "$WORK/unlimited"; fi
filters=() skips=()
while (($#)); do
  case $1 in
    --filter) filters+=(-e "$2"); shift ;;
    --skip) skips+=(-e "$2"); shift ;;
  esac
  shift
done
tests=$(grep -E "${filters[@]:-.}" "$WORK/tests")
if ((${#skips[@]})); then tests=$(grep -Ev "${skips[@]}" <<< "$tests"); fi
if [[ -n ${CHIDORI_MUTANTS_REACHED:-} ]]; then
  while read -r number target; do
    if grep -q "^$target\." <<< "$tests"; then touch "$CHIDORI_MUTANTS_REACHED/$number"; fi
  done < "$WORK/reaches"
fi
echo "◇ Test run started."
status=0 count=0
while read -r id numbers; do
  if [[ -z $id ]]; then continue; fi
  name=${id#*/} count=$((count + 1))
  name=${name%%/*}
  echo "◇ Test $name started."
  if [[ " $numbers " != *" $CHIDORI_MUTANT "* ]]; then echo "✔ Test $name passed after 0.001 seconds."; continue; fi
  case $name in
    crashes*) echo "error: Exited with unexpected signal code 5"; echo "error: Process 'x' exited with unexpected signal code 5"; exit 1 ;;
    hangs*) echo $$ > "$WORK/hanging"; exec sleep "${HANGS:-30}" ;;
    failsAndCrashes*) if [[ $CHIDORI_MUTANT == 0 ]]; then echo "error: Process 'x' exited with unexpected signal code 5"; exit 1; fi ;;
    failsAndSkips*)
      if [[ $CHIDORI_MUTANT == 0 ]]; then echo "➜ Test $name skipped: \"The display is asleep\""; continue; fi
      ;;
    asks*) if [[ $CHIDORI_MUTANT != 0 ]]; then asks; fi ;;
    late*) echo "${LATE:-0}" > "$WORK/clock"; echo "✔ Test $name passed after 0.001 seconds."; continue ;;
  esac
  case $name in
    stops*) exit 124 ;;
    quits*) echo "error: The helper is missing"; exit 1 ;;
  esac
  echo "✘ Test $name failed after 0.001 seconds with 1 issue."
  status=1
done <<< "$tests"
if ((status)); then word=failed; else word=passed; fi
echo "✔ Test run with $count tests in 1 suite $word after 0.001 seconds."
exit $status
SH
# Hosted Linux has none; with-temporary-home.test.sh tests the real one.
printf '#!/usr/bin/env bash\nwhile [[ "$1" == -* ]]; do shift 2; done\nexec "$@"\n' > "$work/bin/sandbox-exec"
printf '#!/usr/bin/env bash\necho 27.3\n' > "$work/bin/xcrun"
# The display may sleep. It notes for which process it has to stay on.
printf '#!/usr/bin/env bash\necho "$*" >> "$WORK/awake"\n' > "$work/bin/caffeinate"
# $WORK/clock has the seconds that it is ahead.
cat > "$work/bin/date" <<'SH'
#!/usr/bin/env bash
if [[ $* != +%s ]]; then exec /bin/date "$@"; fi
echo $(($(/bin/date +%s) + $(cat "$WORK/clock" 2>/dev/null || echo 0)))
SH
chmod +x "$work"/bin/*
export PATH="$work/bin:$PATH"

git init --quiet --initial-branch=main "$work/repo"
cd "$work/repo"
git config user.name test
git config user.email test@example.invalid
git config commit.gpgsign false
cp "$root/Justfile" .
cp -R "$root/scripts" .
# So that the time limits show.
sed -i.old $'1a\\\necho "$*" >> "$WORK/limits"\n' scripts/slot.sh
rm scripts/slot.sh.old
mkdir -p Sources/ChidoriDomain
cat > Sources/ChidoriDomain/Rule.swift <<'SWIFT'
enum Place: Int { case one = 1 }
func fits(_ a: Int, _ b: Int) -> Bool { a >= b }
func query() -> String { "SELECT id FROM items WHERE rating <> 0" }
func close() {
    selection.removeAll()
    selection.removeAll()
}
SWIFT
echo '{"first": 1}' > Sources/ChidoriDomain/Names.json
echo 'func isOdd(_ a: Int) -> Bool { a % 2 == 1 }' > Sources/ChidoriDomain/Other.swift
git add .
git commit --quiet -m base
commit=$(git rev-parse --short=8 HEAD)

# mutants [--all] — tries the list in the standard input. Sets $status and writes $work/output.
mutants() {
  rm -rf "$work"/{builds,runs,held,limits,awake,build.arguments} "$work"/seen.*
  cat > "$work/list"
  status=0
  just mutants "$@" "$work/list" > "$work/output" 2>&1 || status=$?
}
left_nothing() { [[ $(git worktree list | wc -l) -eq 1 && -z "$(git status --porcelain)" ]]; }

cat > "$work/tests" <<'TESTS'
ChidoriDomainTests.RuleTests/fits()/RuleTests.swift:3:6 1
ChidoriDomainTests.PlaceTests/isConstant()/PlaceTests.swift:3:6 5
ChidoriDomainTests.PlaceTests/crashes()/PlaceTests.swift:9:6 7
ChidoriServicesTests.OtherTests/works()/OtherTests.swift:3:6
ChidoriAppTests.QueryTests/finds()/QueryTests.swift:3:6 2
TESTS
cp "$work/tests" "$work/tests.all"
cat > "$work/reaches" <<'REACHES'
1 ChidoriDomainTests
2 ChidoriDomainTests
2 ChidoriAppTests
3 ChidoriDomainTests
3 ChidoriServicesTests
7 ChidoriDomainTests
REACHES
mutants --all <<'LIST'
# A comment.
Sources/ChidoriDomain/Rule.swift
- a >= b
+ a > b
tests: RuleTests

Sources/ChidoriDomain/Rule.swift
- rating <> 0
+ rating = 0
tests: RuleTests

Sources/ChidoriDomain/Rule.swift:5
- selection.removeAll()

Sources/ChidoriDomain/Rule.swift:6
- selection.removeAll()

Sources/ChidoriDomain/Rule.swift:1
- 1
+ 2
tests: PlaceTests

Sources/ChidoriDomain/Rule.swift
- a >= b
+ unknown

Sources/ChidoriDomain/Rule.swift
- a >= b
+ a < b
LIST
check "a survivor fails it" test "$status" -eq 1
all_builds_use_helper() {
  [[ -s "$work/build.arguments" ]] &&
    ! grep -Fvq -- " -Xlinker -platform_version -Xlinker macos -Xlinker 26.0 -Xlinker 27.3" "$work/build.arguments"
}
check "every build uses the SDK helper" all_builds_use_helper
check "a test that fails is named" grep -Eq 'noticed: fits\(\) \([0-9]+ s\)' "$work/output"
check "in SQL, and noticed only by the app's tests" grep -Fq 'noticed: finds()' "$work/output"
check "a survivor names the tests that ran" says "SURVIVED: it was tried with all tests but the app's"
check "a survivor that no test gets to" says "SURVIVED: no test gets there"
check "one that doesn't build leaves the others at its place in the build" says "Built with 5 of 7 mutants behind switches"
check "a constant is built on its own, and says why" says "Built on its own later: 5, because with a switch: raw value must be a literal"
check "and noticed" says "noticed: isConstant()"
check "as it is, without a switch" grep -Fxq "enum Place: Int { case one = 2 }" "$work/seen.5/ChidoriDomain/Rule.swift"
check "one that doesn't build is no result" says "no result: it doesn't build: cannot find it in scope"
check "neither is a crash" says "no result: with all tests but the app's, the tests crashed"
check "the sum names the commit" says "Of 7 mutants of commit $commit, 3 noticed, 2 survived, 2 without a result."
# One that fails, one with the switches, and one each for 5 and 6 with the switches between
# them, because the app's tests run last.
check "the mutants with a switch share one build" is 6 "$(wc -l < "$work/builds" | tr -d " ")"
check "with --all, the named tests run first, then the others, and then the app's, until one fails" is \
  "$(printf '%s\n' '1 --filter RuleTests' '2 --filter RuleTests' '2 --skip ^ChidoriAppTests\.' '2 --filter ^ChidoriAppTests\.' \
    '3 --skip ^ChidoriAppTests\.' '3 --filter ^ChidoriAppTests\.')" \
  "$(sed -nE 's/^([123]) .*(--(filter|skip) [^ ]+) .*/\1 \2/p' "$work/runs" | sort -s -k 1,1)"
check "what failed runs once more without the mutant" grep -Eq '^0 .*--filter \[\./\]fits\\\(\\\)/ ' "$work/runs"
check "the app's tests may take longer" is "600 1800" \
  "$(sed -nE 's/^([0-9]+) env CHIDORI_MUTANT=3 .*/\1/p' "$work/limits" | paste -sd ' ' -)"
check "it takes one slot" is 1 "$(sort -u "$work/held")"
check "every test run has a time limit of its own" test ! -e "$work/unlimited"
check "it leaves nothing behind" left_nothing

mutants --all <<'LIST'
Sources/ChidoriDomain/Rule.swift
- a >= b
+ farAway

Sources/ChidoriDomain/Other.swift
- a % 2 == 1
+ a % 2 == 0

Sources/ChidoriDomain/Names.json
- 1
+ 2
LIST
check "an error elsewhere in the file is taken for that of its mutants" says "Built on its own later: 1, because with a switch: this has another type"
check "but not for that of others" says "Built with 1 of 3 mutants"
check "what isn't Swift has no switch" says "Built on its own later: 3, because it isn't Swift"

mutants --all <<'LIST'
Sources/ChidoriDomain/Rule.swift
- a >= b
+ sideways

Sources/ChidoriDomain/Rule.swift
- rating <> 0
+ rating = 0
LIST
check "an error in the old text is that of the mutant around it" says "Built with 1 of 2 mutants"

cat > "$work/one" <<'LIST'
Sources/ChidoriDomain/Rule.swift
- a >= b
+ a > b
tests: RuleTests
LIST
READ_ONLY=Sources/ChidoriDomain/Names.json mutants --all <<'LIST'
Sources/ChidoriDomain/Names.json
- 1
+ 2
LIST
check "a change that can't be written is no result" says "no result: the change couldn't be put in"

mutants < "$work/one"
check "it passes if every mutant is noticed" test "$status" -eq 0

# Each mutant names its tests, and only those run. OtherTests don't get to the second one, but
# the tests of the first do.
sed 's/ 1$//' "$work/tests.all" > "$work/tests"
mutants <<'LIST'
Sources/ChidoriDomain/Rule.swift
- a >= b
+ a > b
tests: RuleTests

Sources/ChidoriDomain/Rule.swift
- rating <> 0
+ rating = 0
tests: OtherTests
LIST
check "one that its tests don't notice names them" says "SURVIVED: it was tried with RuleTests"
check "one that they don't get to says so" says "SURVIVED: none of its tests gets there (OtherTests)"
check "the other tests don't run" is "1 RuleTests,2 OtherTests" \
  "$(sed -E 's/^([0-9]+) .*--filter ([^ ]+) .*/\1 \2/' "$work/runs" | paste -sd , -)"
check "it says how to try those" says "just mutants --all"
check "that fails it too" test "$status" -eq 1
check "the display stays on, for tests that take pictures" test -e "$work/awake"
cp "$work/tests.all" "$work/tests"

for name in stops quits; do
  echo "ChidoriDomainTests.RuleTests/$name()/RuleTests.swift:9:6 1" > "$work/tests"
  mutants < "$work/one"
  case $name in
    stops) check "a time limit is no result" says "no result: with RuleTests, the test run took too long; run it again" ;;
    quits) check "neither is a run that fails without a failed test" says "the test run failed without a failed test: error: The helper is missing" ;;
  esac
done
sed 's/ 1$//' "$work/tests.all" > "$work/tests"
mutants --all < "$work/one"
check "a survivor names all tests that got there" says "SURVIVED: it was tried with RuleTests; all tests but the app's"
: > "$work/reaches"
mutants --all < "$work/one"
check "or says that none did" says "SURVIVED: no test gets there"
mutants <<'LIST'
Sources/ChidoriDomain/Rule.swift:1
- 1
+ 2
tests: RuleTests
LIST
check "of one without a switch, nobody knows that" says "SURVIVED: it was tried with RuleTests"
printf '1 ChidoriDomainTests\n' > "$work/reaches"
cp "$work/tests.all" "$work/tests"
mutants < "$work/one"
check "one that is noticed names the test" says "noticed: fits() ("
check "which has to pass without it" is "0 1" "$(cut -d ' ' -f 1 "$work/runs" | sort -u | paste -sd ' ' -)"
BUILD_STATUS=124 mutants < "$work/one"
check "a build that takes too long ends it" test "$status" -eq 124
check "it says so" says "the build took too long; run it again"

# isBroken() fails without a mutant too. Another suite has a test with the same name, which passes.
cat >> "$work/tests" <<'TESTS'
ChidoriDomainTests.BrokenTests/isBroken()/BrokenTests.swift:9:6 0 1 2
ChidoriDomainTests.SoundTests/isBroken()/SoundTests.swift:9:6
ChidoriDomainTests.ManyTests/one()/ManyTests.swift:1:6 4
ChidoriDomainTests.ManyTests/two()/ManyTests.swift:2:6 4
ChidoriDomainTests.ManyTests/three()/ManyTests.swift:3:6 4
ChidoriDomainTests.ManyTests/four()/ManyTests.swift:4:6 4
ChidoriDomainTests.ManyTests/five()/ManyTests.swift:5:6 4
TESTS
mutants --all <<'LIST'
Sources/ChidoriDomain/Rule.swift
- a >= b
+ a > b

Sources/ChidoriDomain/Rule.swift
- rating <> 0
+ rating = 0
tests: BrokenTests

Sources/ChidoriDomain/Other.swift
- a % 2 == 1
+ a % 2 == 0

Sources/ChidoriDomain/Rule.swift:5
- selection.removeAll()
tests: ManyTests
LIST
check "a test that also fails without the mutant shows nothing" says "no result: without the mutant, these don't pass either: isBroken()"
check "and that isn't a pass" test "$status" -eq 1
check "but another test that fails does, and is the only one named" says "noticed: fits() ("
check "at most three are named" says "noticed: one(), two(), three() and 2 more ("
for name in failsAndCrashes failsAndSkips; do
  echo "ChidoriDomainTests.RuleTests/$name()/RuleTests.swift:9:6 0 1" > "$work/tests"
  mutants < "$work/one"
  case $name in
    failsAndCrashes) check "neither does one that crashes without the mutant" says "no result: failsAndCrashes() failed, but without the mutant, the tests crashed" ;;
    failsAndSkips) check "nor one that is skipped then" says "no result: without the mutant, these don't pass either: failsAndSkips()" ;;
  esac
done
cp "$work/tests.all" "$work/tests"

mutants <<'LIST'
Sources/ChidoriDomain/Rule.swift
- a >= b
+ a > b
tests: NoSuchTests
LIST
check "tests that don't exist show nothing" says "no test has such a name"

rm -rf "$work/slots"
mutants <<'LIST'
Sources/ChidoriDomain/Rule.swift
- a <= b
+ a < b

Sources/ChidoriDomain/Rule.swift
- selection.removeAll()

Sources/ChidoriDomain/Missing.swift
- a
+ b

Sources/ChidoriDomain/Rule.swift
- a >= b
+ a >= b
LIST
check "a list with mistakes is refused" test "$status" -eq 2
check "before it takes a slot" test ! -e "$work/slots"
check "a text that isn't there" says "mutant 1: Sources/ChidoriDomain/Rule.swift doesn't have this text: a <= b"
check "a text that is there twice" says "mutant 2: Sources/ChidoriDomain/Rule.swift has this text 2 times; add the line to the path: 5, 6"
check "a file that isn't there" says "mutant 3: the commit has no file Sources/ChidoriDomain/Missing.swift"
check "a change that is none" says "mutant 4: it changes nothing"
check "it leaves nothing behind then" left_nothing

# many COUNT — a list with this many mutants, which name no tests.
many() { for ((i = 0; i < $1; i++)); do printf 'Sources/ChidoriDomain/Rule.swift\n- a >= b\n+ a > b\n\n'; done; }
mutants < <(many 16)
check "a list that is too long is refused" test "$status" -eq 2
check "it says how many are too many" says "the list has 16 mutants, and at most 15 are tried"
check "and what to do" says "Leave out simple cases"
mutants --all < <(many 16)
check "with --all too" test "$status" -eq 2
mutants < <(many 15)
check "a mutant without tests is refused" test "$status" -eq 2
check "it says which one" says "mutant 15: it names no tests"
check "15 aren't too many" is 0 "$(grep -c "at most 15" "$work/output")"
check "these too are refused before it takes a slot" test ! -e "$work/slots"

# Stopped while a test runs.
echo "ChidoriDomainTests.RuleTests/hangs()/RuleTests.swift:9:6 1" >> "$work/tests"
has_ended() { ! kill -0 "$(cat "$work/hanging")" 2>/dev/null; }
# In a slot, and then as in a terminal, where slot.sh isn't there to end everything.
for held in "" held; do
  rm -f "$work/hanging"
  CHIDORI_SLOT=$held bash scripts/try-mutants.sh "$work/one" > "$work/output" 2>&1 &
  script=$!
  for ((i = 0; i < 300; i++)); do if [[ -s "$work/hanging" ]]; then break; fi; sleep 0.1; done
  kill "$script"
  status=0
  wait "$script" || status=$?
  check "it can be stopped" test "$status" -eq 143
  check "its tests end too" has_ended
  check "it says what it didn't try" says "0 without a result, 1 not tried"
  check "it leaves nothing behind then either" left_nothing
done
sed -i.old '$d' "$work/tests"

# The time is over, before a test run and in the middle of one.
cat > "$work/tests" <<'TESTS'
ChidoriDomainTests.RuleTests/fits()/RuleTests.swift:3:6 1
ChidoriDomainTests.LateTests/late()/LateTests.swift:3:6 2
ChidoriDomainTests.HangTests/hangs()/HangTests.swift:3:6 3
TESTS
cat > "$work/three" <<'LIST'
Sources/ChidoriDomain/Rule.swift
- a >= b
+ a > b
tests: RuleTests

# A comment.
Sources/ChidoriDomain/Rule.swift
- rating <> 0
+ rating = 0
tests: LateTests

Sources/ChidoriDomain/Rule.swift
- selection.removeAll()
- selection.removeAll()
tests: HangTests
LIST
for late in 3000 2996; do
  rm -f "$work/list.rest"
  LATE=$late mutants --all < "$work/three"
  rm -f "$work/clock"
  check "after 50 minutes it ends" test "$status" -eq 124
  check "what it has tried by then counts" says ", 1 noticed, 0 survived, 0 without a result, 2 not tried."
  check "it says how to go on" says "just mutants --all $work/list.rest"
done
cat > "$work/expected" <<'LIST'
Sources/ChidoriDomain/Rule.swift:3
- rating <> 0
+ rating = 0
tests: LateTests

Sources/ChidoriDomain/Rule.swift:5
- selection.removeAll()
- selection.removeAll()
tests: HangTests

LIST
check "the rest is a list with those that it didn't try" diff "$work/expected" "$work/list.rest"
rm "$work/list.rest"
LATE=3000 mutants < "$work/three"
rm -f "$work/clock"
check "without --all, one whose tests passed is decided at once" says ", 1 noticed, 1 survived, 0 without a result, 1 not tried."
check "and going on needs no --all" says "just mutants $work/list.rest"
LATE=3000 mutants --all < "$work/three"
rm -f "$work/clock"
cat > "$work/tests" <<'TESTS'
ChidoriDomainTests.LateTests/fits()/LateTests.swift:3:6 1
ChidoriDomainTests.HangTests/late()/HangTests.swift:3:6 2
TESTS
LATE=3000 just mutants --all "$work/list.rest" > "$work/output" 2>&1 || true
rm -f "$work/clock"
check "which it takes" says "Of 2 mutants of commit $(git rev-parse --short=8 HEAD), 1 noticed, 0 survived, 0 without a result, 1 not tried."
check "and shortens" is "$(tail -n 5 "$work/expected")" "$(cat "$work/list.rest")"
echo 'ChidoriDomainTests.RuleTests/late()/RuleTests.swift:3:6 1' > "$work/tests"
LATE=3000 mutants --all < "$work/three"
rm -f "$work/clock"
check "if it decided none, fewer may help" says "Nothing was decided. Try fewer at once"

# Waiting for a slot takes from the same time.
rm -f "$work/free"
mkdir -p "$work/slots"
hold() { if [[ -x /usr/bin/lockf ]]; then /usr/bin/lockf -s "$1"; else flock "$1"; fi; }
(
  exec 16>"$work/slots/1" 17>"$work/slots/2" 18>"$work/slots/3"
  hold 16 && hold 17 && hold 18 && touch "$work/taken"
  while [[ ! -e "$work/free" ]]; do sleep 0.1; done
) &
until [[ -e "$work/taken" ]]; do sleep 0.1; done
rm -f "$work/builds"
bash scripts/try-mutants.sh "$work/three" > "$work/output" 2>&1 &
script=$!
for ((i = 0; i < 300; i++)); do if says "Waiting for a build slot"; then break; fi; sleep 0.1; done
echo 3000 > "$work/clock"
touch "$work/free"
status=0
wait "$script" || status=$?
rm -f "$work/clock"
check "waiting for a slot is part of the 50 minutes" test "$status" -eq 124
check "so nothing is built after them" test ! -e "$work/builds"
check "it leaves nothing behind after them" left_nothing

# One list at a time. The second waits without a slot, and goes on once the first has ended,
# also if that one was killed.
wait_until() { for ((i = 0; i < 300; i++)); do if "$@"; then return; fi; sleep 0.1; done; return 1; }
slots_held() {
  local i held=0
  for i in 1 2 3; do
    if [[ -x /usr/bin/lockf ]]; then /usr/bin/lockf -s -t 0 15; else flock -n 15; fi 15>>"$work/slots/$i" || held=$((held + 1))
  done
  echo "$held"
}
echo 'ChidoriDomainTests.RuleTests/hangs()/RuleTests.swift:9:6 1' > "$work/tests"
rm -f "$work/hanging"
# Longer than all that follows can take. It is killed at the end.
HANGS=1200 bash scripts/try-mutants.sh "$work/one" > "$work/first" 2>&1 &
first=$!
wait_until test -s "$work/hanging"
first_tree=$(git worktree list --porcelain | sed -n 's/^worktree //p' | tail -n 1)
bash scripts/try-mutants.sh "$work/one" > "$work/output" 2>&1 &
script=$!
check "a second list waits, and says for whom" wait_until says "Waiting for the list of mutants that is tried in $PWD"
check "it takes no slot meanwhile" is 1 "$(slots_held)"
echo 2200 > "$work/clock"
status=0
wait "$script" || status=$?
rm -f "$work/clock"
check "it stops while there is still time to wait for a slot" test "$status" -eq 124
check "it says that it did nothing" says "Too little is left of the 50 minutes, and nothing was tried."
bash scripts/try-mutants.sh "$work/one" > "$work/output" 2>&1 &
script=$!
wait_until says "Waiting for the list of mutants"
kill "$script"
status=0
wait "$script" || status=$?
check "one that waits can be stopped" test "$status" -eq 143
check "both leave nothing behind but what the first one has" is 2 "$(git worktree list | wc -l | tr -d ' ')"
bash scripts/try-mutants.sh "$work/one" > "$work/output" 2>&1 &
script=$!
wait_until says "Waiting for the list of mutants"
in_slot=$(pgrep -P "$first")
kill -9 "$first"
wait "$first" 2>/dev/null || true
cp "$work/tests.all" "$work/tests"
has_turn() { ! { if [[ -x /usr/bin/lockf ]]; then /usr/bin/lockf -s -t 0 15; else flock -n 15; fi; } 15>>"$work/slots/mutants"; }
check "what a killed list had started goes on in its slot, so its turn isn't over" has_turn
# slot.sh ends all of it.
kill "$in_slot"
status=0
wait "$script" || status=$?
check "it goes on after the first one crashed" test "$status" -eq 0
git worktree remove --force "$first_tree"
rm -rf "$(dirname "$first_tree")"

# A merge or release goes first, between two mutants. Others have two slots, so that it waits
# for that of the list. What it starts there runs in the meantime. None of these processes
# outlives the folder, also if a test here ends early.
cat > "$work/merge" <<'SH'
#!/usr/bin/env bash
echo merge >> "$WORK/runs"
wc -l < "$WORK/builds" | tr -d " " > "$WORK/merge.builds"
if [[ -n ${AHEAD:-} ]]; then echo "$AHEAD" > "$WORK/clock"; fi
while [[ -n ${LASTS:-} && -e "$WORK" && ! -e "$WORK/merge.end" ]]; do sleep 0.05; done
SH
chmod +x "$work/merge"
# merge_comes SLOT.SH SLOT... — others take these slots, and once a test called asks… runs, a
# merge in another worktree waits for one, with the slot.sh there.
merge_comes() {
  local slot
  rm -f "$work"/{builds,limits,runs,awake,clock,three.rest} "$work"/merge.* "$work"/taken.*
  for slot in "${@:2}"; do
    (
      hold 16 && touch "$work/taken.$slot"
      while [[ -e "$work" && ! -e "$work/merge.over" ]]; do sleep 0.1; done
    ) 16>>"$work/slots/$slot" &
    wait_until test -e "$work/taken.$slot"
  done
  (
    while [[ -e "$work" && ! -e "$work/merge.asked" ]]; do sleep 0.05; done
    CHIDORI_NICE=0 bash "$1" 60 "$work/merge" 2> "$work/merge.says"
  ) &
}
merge_is_over() {
  touch "$work/merge.asked" "$work/merge.end" "$work/merge.over"
  # Nothing else runs in the background by then.
  wait
  rm -f "$work/clock"
}
# order — which mutant each test run had, 0 for none, and when the merge had the slot.
order() { cut -d ' ' -f 1 "$work/runs" | paste -sd ' ' -; }
mkdir "$work/older" "$work/newer"
cp "$root/scripts/slot.sh" "$work/newer"
sed 's/a merge or release check/a merge check/' "$root/scripts/slot.sh" > "$work/older/slot.sh"
check "the older slot.sh has the older name" grep -q '"a merge check"' "$work/older/slot.sh"
cat > "$work/tests" <<'TESTS'
ChidoriDomainTests.RuleTests/asks()/RuleTests.swift:3:6 1
ChidoriDomainTests.LateTests/fits()/LateTests.swift:3:6 2
ChidoriDomainTests.HangTests/fits()/HangTests.swift:3:6 3
TESTS
for slot in older newer; do
  # It takes longer than the list has left of its 50 minutes.
  AHEAD=3100 merge_comes "$work/$slot/slot.sh" 1 2
  status=0
  bash scripts/try-mutants.sh "$work/three" > "$work/output" 2>&1 &
  script=$!
  wait "$script" || status=$?
  check "a merge gets the slot after the mutant that is tried ($slot slot.sh), and none is tried twice" is "1 0 merge 2 0 3 0" "$(order)"
  check "the list says so, and keeps its slot when nobody waits" is 1 \
    "$(grep -Fxc "A merge or release waits for a build slot, so it goes first." "$work/output")"
  check "the list goes on, and the wait doesn't end it early" test "$status" -eq 0
  check "it still has all results" says "Of 3 mutants of commit $(git rev-parse --short=8 HEAD), 3 noticed, 0 survived, 0 without a result."
  check "its first build isn't repeated" is 1 "$(grep -c "^Built with" "$work/output")"
  check "the display stays on until the list ends, also while it waits" is "-d -w $script" "$(cat "$work/awake")"
  check "it leaves nothing behind then either" left_nothing
  merge_is_over
done

# With --all, and with one that has no switch: its tests have failed, but not yet run without it.
cat > "$work/tests" <<'TESTS'
ChidoriDomainTests.RuleTests/fits()/RuleTests.swift:3:6
ChidoriDomainTests.PlaceTests/asks()/PlaceTests.swift:3:6 2
ChidoriServicesTests.OtherTests/works()/OtherTests.swift:3:6 1
ChidoriAppTests.QueryTests/finds()/QueryTests.swift:3:6
TESTS
printf '3 ChidoriDomainTests\n' > "$work/reaches"
merge_comes "$work/newer/slot.sh" 1 2
cat > "$work/stages" <<'LIST'
Sources/ChidoriDomain/Rule.swift
- a >= b
+ a > b
tests: RuleTests

Sources/ChidoriDomain/Rule.swift:1
- 1
+ 2
tests: PlaceTests

Sources/ChidoriDomain/Rule.swift
- rating <> 0
+ rating = 0
tests: RuleTests
LIST
bash scripts/try-mutants.sh --all "$work/stages" > "$work/output" 2>&1 || true
check "with --all, no tests run again that a mutant had before" is "1 3 2 merge 0 1 0 3 3" "$(order)"
check "nor are those forgotten" says "SURVIVED: it was tried with RuleTests; all tests but the app's"
check "one whose tests had failed is decided" grep -Eq 'noticed: asks\(\) \([0-9]+ s, and [0-9]+ s for its build\)' "$work/output"
merge_is_over

# The same while the app's tests run: what failed there has as long without the mutant.
cat > "$work/tests" <<'TESTS'
ChidoriDomainTests.PlaceTests/isConstant()/PlaceTests.swift:3:6
ChidoriAppTests.QueryTests/asks()/QueryTests.swift:3:6 1
TESTS
sed -n 6,9p "$work/stages" > "$work/constant"
merge_comes "$work/newer/slot.sh" 1 2
bash scripts/try-mutants.sh --all "$work/constant" > "$work/output" 2>&1 || true
check "a merge can come before the app's tests run without the mutant" is "1 1 1 merge 0" "$(order)"
check "they may take as long then as they did with it" is 1800 "$(sed -nE 's/^([0-9]+) env CHIDORI_MUTANT=0 .*/\1/p' "$work/limits")"
check "and decide it" says "noticed: asks()"
merge_is_over

# The tools of agents wait for an hour.
cat > "$work/tests" <<'TESTS'
ChidoriDomainTests.RuleTests/asks()/RuleTests.swift:3:6 1
ChidoriDomainTests.LateTests/late()/LateTests.swift:3:6 2
ChidoriDomainTests.HangTests/fits()/HangTests.swift:3:6 3
TESTS
AHEAD=1000 merge_comes "$work/newer/slot.sh" 1 2
status=0
LATE=3300 bash scripts/try-mutants.sh "$work/three" > "$work/output" 2>&1 || status=$?
check "after 55 minutes in all it ends, however long it waited" test "$status" -eq 124
check "what it hasn't tried by then is a list of its own" says "1 noticed, 1 survived, 0 without a result, 1 not tried."
merge_is_over
LASTS=yes AHEAD=3300 merge_comes "$work/newer/slot.sh" 1 2
status=0
bash scripts/try-mutants.sh "$work/three" > "$work/output" 2>&1 || status=$?
check "also while it still waits" test "$status" -eq 75
check "it says why" says "No build slot was free in time."
check "and how to go on" says "just mutants $work/three.rest"
merge_is_over
# Nothing is decided yet when the merge comes.
LASTS=yes AHEAD=3300 merge_comes "$work/newer/slot.sh" 1 2
status=0
BUILD_ASKS=yes bash scripts/try-mutants.sh "$work/three" > "$work/output" 2>&1 || status=$?
check "a list can also end so before its first mutant" is "75 merge" "$status $(order)"
check "it says then how to go on" says "Nothing was decided. Try it again later: just mutants $work/three"
check "and has no other list for that" test ! -e "$work/three.rest"
merge_is_over

# A mutant that doesn't build takes another build for the rest.
cat > "$work/refused" <<'LIST'
Sources/ChidoriDomain/Rule.swift
- a >= b
+ unknown
tests: RuleTests

Sources/ChidoriDomain/Rule.swift
- rating <> 0
+ rating = 0
tests: LateTests
LIST
merge_comes "$work/newer/slot.sh" 1 2
BUILD_ASKS=yes bash scripts/try-mutants.sh "$work/refused" > "$work/output" 2>&1 || true
check "a merge gets the slot between the first builds" is 1 "$(cat "$work/merge.builds")"
check "what the first one refused stays out of the next" says "Built with 1 of 2 mutants behind switches"
check "and the list goes on with both" says "0 noticed, 1 survived, 1 without a result."
merge_is_over

LASTS=yes merge_comes "$work/newer/slot.sh" 1 2
bash scripts/try-mutants.sh "$work/three" > "$work/output" 2>&1 &
script=$!
check "it waits like everybody else" wait_until says "Waiting for a build slot"
kill "$script" 2>/dev/null || true
status=0
wait "$script" || status=$?
check "it can be stopped while it waits" test "$status" -eq 143
check "what it had tried counts" says "1 noticed, 0 survived, 0 without a result, 2 not tried."
check "it leaves nothing behind after that" left_nothing
merge_is_over
# The signal comes when its first turn in the slot has ended and the next one hasn't begun.
merge_comes "$work/newer/slot.sh" 1 2
cat > "$work/signal" <<'SH'
export() {
  builtin export "$@"
  if [[ $1 == CHIDORI_WAIT_UNTIL=* ]]; then kill $$; fi
}
SH
BASH_ENV="$work/signal" bash scripts/try-mutants.sh "$work/three" > "$work/output" 2>&1 || true
check "nor does it miss a signal just before it waits" says "1 noticed, 0 survived, 0 without a result, 2 not tried."
merge_is_over
# The same a moment later, when it has looked for a signal and is about to start that turn.
merge_comes "$work/newer/slot.sh" 1 2
cat > "$work/signal" <<'SH'
set -T
trap 'if [[ $BASH_COMMAND == status=0 && ${stopped:-} == no && -n ${CHIDORI_WAIT_UNTIL:-} ]]; then kill $$; fi' DEBUG
SH
BASH_ENV="$work/signal" bash scripts/try-mutants.sh "$work/three" > "$work/output" 2>&1 || true
check "nor one just before it starts" says "1 noticed, 0 survived, 0 without a result, 2 not tried."
merge_is_over

# Inside something else that has a slot, as in a terminal, it has none to give back.
merge_comes "$work/newer/slot.sh" 1 2 3
CHIDORI_SLOT=held bash scripts/try-mutants.sh "$work/three" > "$work/output" 2>&1 &
script=$!
ended() { ! kill -0 "$script" 2>/dev/null; }
check "without a slot of its own, it goes on" wait_until ended
kill "$script" 2>/dev/null || true
wait "$script" || true
check "and lets nobody go first" is "1 0 2 3 0" "$(order)"
merge_is_over
cp "$work/tests.all" "$work/tests"

echo 'let broken = unknown' >> Sources/ChidoriDomain/Rule.swift
git commit --quiet --all -m broken
mutants < "$work/one"
check "a commit that doesn't build is no result" says "The commit doesn't build, also without a mutant."
check "and not a pass" test "$status" -eq 1

if ((failures > 0)); then
  echo "$failures try-mutants test(s) failed" >&2
  exit 1
fi
