#!/usr/bin/env bash
# Tests for scripts/quick-check.sh, through `just quick`, in a throwaway repository
# and with a fake `swift`. Usage: scripts/tests/quick-check.test.sh
set -euo pipefail
# shellcheck source=scripts/tests/git-environment.sh
. "$(dirname "$0")/git-environment.sh"

root="$(cd "$(dirname "$0")/../.." && pwd)"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export WORK="$work"
# The fake needs no build slot, so don't wait for a real one.
export CHIDORI_SLOT=held
unset CHIDORI_TEST_LOG
failures=0

# `swift test` writes the IDs of the tests that the filters choose to $WORK/ran, one
# for each file with tests, in the form that the real one has. It ends with $STATUS.
mkdir "$work/bin"
cat > "$work/bin/swift" <<'SH'
#!/usr/bin/env bash
if [[ "$1" != test ]]; then exit 0; fi
filters=()
while (($# > 0)); do
  if [[ $1 == --filter ]]; then filters+=("$2"); shift; fi
  shift
done
# Perl, because grep doesn't know all that Swift's regular expressions can do.
grep -rl '@Test' Tests | LC_ALL=C sort | sed -E 's#^Tests/([^/]+)/(.*/)?([^/]+)$#\1.Suite/works()/\3:3:6#' |
  perl -ne 'BEGIN { @filters = splice @ARGV } $id = $_; print if grep { $id =~ /$_/ } @filters' \
    "${filters[@]}" > "$WORK/ran"
echo "✔ Test run with 1 test in 0 suites passed after 0.001 seconds."
exit "${STATUS:-0}"
SH
# Hosted Linux has none; with-temporary-home.test.sh tests the real one.
printf '#!/usr/bin/env bash\nwhile [[ "$1" == -* ]]; do shift 2; done\nexec "$@"\n' > "$work/bin/sandbox-exec"
printf '#!/usr/bin/env bash\necho 27.3\n' > "$work/bin/xcrun"
chmod +x "$work/bin/swift" "$work/bin/xcrun" "$work/bin/sandbox-exec"
export PATH="$work/bin:$PATH"

git init --quiet --initial-branch=main "$work/repo"
cd "$work/repo"
git config user.name test
git config user.email test@example.invalid
git config commit.gpgsign false
cp "$root/Justfile" .
cp -R "$root/scripts" .
# with_tests FILE... — writes test files, each different from all before.
with_tests() {
  local file
  for file in "$@"; do
    mkdir -p "$(dirname "$file")"
    printf '@Suite struct Suite {\n  // %s\n  @Test func works() {}\n}\n' "$((++written))" > "$file"
  done
}
written=0
with_tests Tests/ChidoriAppTests/{Undo/Undo,Undo/ManyUndo,Undo/Undo+Labels,Loupe,Old}Tests.swift \
  Tests/ChidoriDomainTests/UndoTests.swift Tests/ChidoriNewTests/NewTests.swift
echo "struct Window {}" > Tests/ChidoriAppTests/Window.swift
git add .
git commit --quiet -m base
git checkout --quiet -b topic

# quick NAME STATUS [ARGUMENT...] — runs it, and compares the tests that ran with the
# IDs in the standard input. The output is in $work/output.
quick() {
  local name=$1 want=$2 got=0
  shift 2
  rm -f "$work/ran"
  just "${recipe:-quick}" "$@" > "$work/output" 2>&1 || got=$?
  if [[ $got == "$want" ]] && diff - "$work/ran"; then
    echo "ok: $name"
  else
    printf 'FAILED: %s: exit %s, output:\n%s\n' "$name" "$got" "$(cat "$work/output")"
    failures=$((failures + 1))
  fi
}
says() {
  if grep -Fq -- "$1" "$work/output"; then
    echo "ok: it says \"$1\""
  else
    printf 'FAILED: it says "%s"; output:\n%s\n' "$1" "$(cat "$work/output")"
    failures=$((failures + 1))
  fi
}

echo "struct Window { let width = 1 }" > Tests/ChidoriAppTests/Window.swift
quick "without a changed app test, everything but the app's tests" 0 main <<'IDS'
ChidoriDomainTests.Suite/works()/UndoTests.swift:3:6
ChidoriNewTests.Suite/works()/NewTests.swift:3:6
IDS
says "a release run all"
says "  none"

with_tests Tests/ChidoriAppTests/Undo/UndoTests.swift
git rm --quiet Tests/ChidoriAppTests/OldTests.swift
git commit --quiet --all -m "feat: do it"
with_tests Tests/ChidoriAppTests/Undo/Undo+LabelsTests.swift Tests/ChidoriAppTests/AddedTests.swift
quick "committed, uncommitted and new app tests run too" 0 main <<'IDS'
ChidoriAppTests.Suite/works()/AddedTests.swift:3:6
ChidoriAppTests.Suite/works()/Undo+LabelsTests.swift:3:6
ChidoriAppTests.Suite/works()/UndoTests.swift:3:6
ChidoriDomainTests.Suite/works()/UndoTests.swift:3:6
ChidoriNewTests.Suite/works()/NewTests.swift:3:6
IDS
says "Tests/ChidoriAppTests/Undo/Undo+LabelsTests.swift"

# With --areas, as just merge runs it, the area counts, however small the change to its code.
git reset --quiet --hard
git clean --quiet --force
mkdir -p Sources/ChidoriApp/Undo Sources/ChidoriServices/Loupe
echo "struct Undo {}" > Sources/ChidoriApp/Undo/Undo.swift
echo "struct Service {}" > Sources/ChidoriServices/Loupe/Service.swift
echo "struct Root {}" > Sources/ChidoriApp/Root.swift
git add Sources
git commit --quiet -m "feat: undo"
recipe=check-affected quick "all app tests of an area whose code changed" 0 main <<'IDS'
ChidoriAppTests.Suite/works()/ManyUndoTests.swift:3:6
ChidoriAppTests.Suite/works()/Undo+LabelsTests.swift:3:6
ChidoriAppTests.Suite/works()/UndoTests.swift:3:6
ChidoriDomainTests.Suite/works()/UndoTests.swift:3:6
ChidoriNewTests.Suite/works()/NewTests.swift:3:6
IDS
quick "just quick leaves them out" 0 main <<'IDS'
ChidoriAppTests.Suite/works()/UndoTests.swift:3:6
ChidoriDomainTests.Suite/works()/UndoTests.swift:3:6
ChidoriNewTests.Suite/works()/NewTests.swift:3:6
IDS
git reset --quiet --hard HEAD~

# What main got since doesn't count.
git reset --quiet --hard
git clean --quiet --force
git checkout --quiet main
with_tests Tests/ChidoriAppTests/LoupeTests.swift
git commit --quiet --all -m "feat: something else"
git checkout --quiet topic
STATUS=1 quick "a failed test fails it, and changes on main don't count" 1 main <<'IDS'
ChidoriAppTests.Suite/works()/UndoTests.swift:3:6
ChidoriDomainTests.Suite/works()/UndoTests.swift:3:6
ChidoriNewTests.Suite/works()/NewTests.swift:3:6
IDS

# A file with this line is about the whole app, so it runs whatever changed.
git checkout --quiet main
with_tests Tests/ChidoriAppTests/{App/Size,Browser/Chosen}Tests.swift
for file in Tests/ChidoriAppTests/{App/Size,Browser/Chosen}Tests.swift; do
  echo "// just quick always runs this file." >> "$file"
done
git add Tests
git commit --quiet -m "test: the whole app"
git checkout --quiet -b whole
quick "the tests about the whole app always run" 0 main <<'IDS'
ChidoriAppTests.Suite/works()/SizeTests.swift:3:6
ChidoriAppTests.Suite/works()/ChosenTests.swift:3:6
ChidoriDomainTests.Suite/works()/UndoTests.swift:3:6
ChidoriNewTests.Suite/works()/NewTests.swift:3:6
IDS

exit $((failures > 0))
