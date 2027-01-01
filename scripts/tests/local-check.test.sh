#!/usr/bin/env bash
# Tests for `just local-check`, in a throwaway repository with fake `gh`, `just`,
# `xcodebuild` and `shellcheck` commands. Usage: scripts/tests/local-check.test.sh
set -euo pipefail
# shellcheck source=scripts/tests/git-environment.sh
. "$(dirname "$0")/git-environment.sh"

scripts="$(cd "$(dirname "$0")/.." && pwd)"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export WORK="$work"
# The fakes need no build slot, so don't wait for a real one.
export CHIDORI_SLOT=held
# The fake `just` notes it, so only what the script itself sets may show.
unset CHIDORI_REQUIRE_FFMPEG CHIDORI_NICE
failures=0

mkdir "$work/bin"
# The fake GitHub lists the open pull requests from $WORK/pulls.json, through the
# script's own jq filter. It knows nothing else: the check must not change GitHub.
cat > "$work/bin/gh" <<'GH'
#!/usr/bin/env bash
if [[ "$1 $2" != "pr list" ]]; then echo "gh $*" >> "$WORK/unexpected"; exit 1; fi
while [[ $1 != --jq ]]; do shift; done
jq -r "$2" "$WORK/pulls.json"
GH
cat > "$work/bin/just" <<'JUST'
#!/usr/bin/env bash
# The commit instead of the name that it has for a moment.
if [[ $1 == check-affected ]]; then set -- "$1" "$(git rev-parse "$2")"; fi
echo "just $* ffmpeg=${CHIDORI_REQUIRE_FFMPEG:-} nice=${CHIDORI_NICE:-}" >> "$WORK/calls"
if [[ $1 == check* ]]; then cat "$WORK/log" > "$CHIDORI_TEST_LOG"; fi
# As the script tests do, in a repository of their own.
if [[ $1 == test-scripts ]]; then
  git init --quiet "$WORK/own"
  git -C "$WORK/own" config user.name own
fi
if [[ -e status ]]; then exit "$(cat status)"; fi
[[ ! -e broken && ! -e "broken-$1" && ! -e untracked ]]
JUST
# A file no-NAME breaks the tool.
printf '#!/usr/bin/env bash\n[[ ! -e "$WORK/no-xcodebuild" ]] && echo "Build version 27X1"\n' > "$work/bin/xcodebuild"
printf '#!/usr/bin/env bash\n[[ ! -e "$WORK/no-shellcheck" ]]\n' > "$work/bin/shellcheck"
printf '#!/usr/bin/env bash\n' > "$work/bin/caffeinate"
chmod +x "$work/bin/"*
echo "✔ Test run with 9 tests in 2 suites passed after 0.001 seconds." > "$work/log"
export PATH="$work/bin:$PATH"

git init --quiet --bare --initial-branch=main "$work/origin.git"
git init --quiet --initial-branch=main "$work/repo"
cd "$work/repo"
git config user.name test
git config user.email test@example.invalid
git config commit.gpgsign false
git remote add origin "$work/origin.git"
mkdir scripts
cp "$scripts/changed-paths.sh" scripts/
# main's red-first passes unless the commit holds not-red.
printf 'echo "red-first nice=$CHIDORI_NICE against $(git log -1 --format=%%s "$1")" >> "$WORK/calls"\n[[ ! -e not-red ]]\n' > scripts/red-first.sh
git add scripts
git commit --quiet -m base
git push --quiet origin main
# Another pull request's branch, holding code, to stack on.
git checkout --quiet -b lower
mkdir Sources
echo change > Sources/Lower.swift
git add Sources
git commit --quiet -m lower

# labeled NAME [SHA] — the open pull request of HEAD, or of SHA, has the label.
labeled() {
  printf '[{"headRefOid":"%s","labels":[{"name":"m3"},{"name":"%s"}]}]' "${2:-$(git rev-parse HEAD)}" "$1" > "$work/pulls.json"
}
echo '[]' > "$work/pulls.json"

# commit BASE FILE[=CONTENT]... — commits the files on a new branch from BASE.
commit() {
  local file
  git checkout --quiet -B topic "$1"
  shift
  for file in "$@"; do
    mkdir -p "$(dirname "${file%%=*}")"
    echo "${file#*=}" > "${file%%=*}"
    git add -- "${file%%=*}"
  done
  git commit --quiet -m change
}

# expect STATUS TEXT CALLS NAME — checks HEAD, then the exit status, a text of the
# last line, the calls, that GitHub was only read, and that nothing is left over.
expect() {
  local want=$1 text=$2 calls=$3 name=$4 got=0 output made
  : > "$work/calls"
  rm -f "$work/unexpected"
  touch untracked
  output=$(bash "$scripts/local-check.sh" 2>&1) || got=$?
  rm untracked
  made=$(paste -sd ';' "$work/calls")
  if [[ $got == "$want" && $made == "$calls" && "$(tail -n 1 <<< "$output")" == *"$text"* &&
    ! -e "$work/unexpected" && $(git worktree list | wc -l) -eq 1 &&
    -z "$(git for-each-ref refs/local-check)" ]]; then
    echo "ok: $name"
  else
    printf 'FAILED: %s: exit %s, calls "%s", unexpected "%s", output:\n%s\n' \
      "$name" "$got" "$made" "$(cat "$work/unexpected" 2>/dev/null)" "$output"
    failures=$((failures + 1))
  fi
}

check="just check ffmpeg=1 nice=0"
tests="just test-scripts ffmpeg= nice="
lint="just lint-scripts ffmpeg= nice="
red="red-first nice=0 against base"

commit main Sources/A.swift
expect 0 ": passed (just check passed with Xcode 27X1, 0 tests skipped; red-first not run, because no open pull request with this commit has the behavior label)" \
  "$check" "passing code, no pull request yet"
cp "$work/log" "$work/none-skipped"
echo '➜ Test titleFits() skipped: "The display is asleep"' >> "$work/log"
expect 0 "Xcode 27X1, 1 test skipped (display asleep); red-first" "$check" "a skipped test"
mv "$work/none-skipped" "$work/log"
labeled ci
expect 0 "red-first not run" "$check" "another label"
labeled behavior 0000
expect 0 "red-first not run" "$check" "the label on a pull request with another commit"
labeled behavior
expect 0 ": passed (just check passed with Xcode 27X1, 0 tests skipped; red-first passed)" "$check;$red" "behavior label"
echo 'not json' > "$work/pulls.json"
expect 1 "GitHub doesn't answer" "" "GitHub lookup fails"

commit main not-red 'scripts/red-first.sh=exit 0'
labeled behavior
expect 1 ": failed (red-first failed)" "$check;$tests;$lint;$red" "red-first comes from main"
echo '[]' > "$work/pulls.json"

commit main broken
expect 1 ": failed (just check failed)" "$check" "failing check"
commit main status=75
expect 75 ": no result (just check got no build slot; run it again)" "$check" "no build slot isn't a failure"
commit main status=124
expect 124 ": no result (just check took too long; run it again)" "$check" "the time limit isn't a failure"
# Ctrl-C, and slot.sh when it is stopped.
for status in 130 143; do
  commit main "status=$status"
  expect "$status" ": no result (just check was interrupted; run it again)" "$check" "an interrupted check isn't a failure ($status)"
done
# 134 and 141: a crash and a broken pipe, which come back every time.
for status in 128 134 141; do
  commit main "status=$status"
  expect 1 ": failed (just check failed)" "$check" "another status is a failure ($status)"
done

commit main docs/a.md
touch "$work/no-xcodebuild"
expect 0 "docs only, no build" "" "docs only, which needs no Xcode"
commit main Sources/A.swift
expect 69 ": no result (xcodebuild doesn't work on this Mac)" "" "a broken Xcode isn't a failure"
rm "$work/no-xcodebuild"
commit main scripts/new.sh
touch "$work/no-shellcheck"
expect 69 ": no result (shellcheck doesn't work on this Mac)" "$check" "a missing ShellCheck isn't a failure"
rm "$work/no-shellcheck"

commit main 'scripts/changed-paths.sh=echo true'
expect 0 "just check passed" "$check;$tests;$lint" "the classifier comes from main"

commit lower docs/a.md
expect 0 "just check passed" "$check" "docs stacked on unmerged code"

# Only the affected app tests run, unless those are a quarter of them or more.
git checkout --quiet -B with-tests main
for area in Undo Loupe Browser; do
  mkdir -p "Tests/ChidoriAppTests/$area"
  echo "@Test func $area() {}" > "Tests/ChidoriAppTests/$area/${area}Tests.swift"
done
printf '@Test func more() {}\n@Test func most() {}\n@Test func all() {}\n' > Tests/ChidoriAppTests/Browser/MoreTests.swift
mkdir -p Tests/ChidoriAppTests/Support "Tests/ChidoriAppTests/Größe 2"
echo "struct HostedApp {}" > Tests/ChidoriAppTests/Support/HostedApp.swift
echo "@Test func home() {}" > Tests/ChidoriAppTests/Support/HomeTests.swift
echo "@Test func size() {}" > "Tests/ChidoriAppTests/Größe 2/SizeTests.swift"
cp "$scripts/"{quick-check,with-temporary-home}.sh scripts/
echo "check-affected:" > Justfile
git add Justfile scripts
git add Tests
git commit --quiet -m "with tests"
git push --quiet origin with-tests:main
git fetch --quiet
affected="just check-affected $(git rev-parse with-tests) ffmpeg=1 nice=0"
commit with-tests Sources/ChidoriApp/Undo/A.swift
expect 0 ": passed (just check-affected passed with Xcode 27X1, 0 tests skipped" "$affected" "one area of the app"
commit with-tests Sources/ChidoriDomain/A.swift
expect 0 "just check-affected passed" "$affected" "nothing of the app"
commit with-tests Sources/ChidoriApp/Browser/A.swift
expect 0 "just check passed" "$check" "an area with half of the app's tests"
commit with-tests Sources/ChidoriApp/Undo/A.swift "Sources/ChidoriApp/Größe 2/A.swift" Tests/ChidoriAppTests/Loupe/LoupeTests.swift=@Test \
  Tests/ChidoriAppTests/Support/New.swift
expect 0 "just check passed" "$check" "four areas with half of them together, two only by their tests"
commit with-tests Sources/ChidoriApp/Undo/A.swift Tests/ChidoriAppTests/Loupe/LoupeTests.swift=@Test
expect 0 "just check passed" "$check" "two areas with a quarter of them together"
commit with-tests Tests/ChidoriAppTests/Support/New.swift
expect 0 "just check-affected passed" "$affected" "a new helper for tests"
commit with-tests "Sources/ChidoriApp/Größe 2/A.swift"
expect 0 "just check-affected passed" "$affected" "an area with a space and an umlaut"
commit with-tests Tests/ChidoriAppTests/Loupe/NewTests.swift=@Test
expect 0 "just check-affected passed" "$affected" "a new test file"
commit with-tests Sources/ChidoriApp/Onboarding/A.swift
expect 0 "just check passed" "$check" "an area without tests of its own"
git checkout --quiet -B topic with-tests
git mv Tests/ChidoriAppTests/Loupe/LoupeTests.swift Tests/ChidoriAppTests/Loupe/LoupeViewTests.swift
git commit --quiet -m change
expect 0 "just check passed" "$check" "a renamed test file"
for file in Package.swift Package.resolved .swiftpm/a Tests/TestHome/a.c Tests/ChidoriAppTests/Support/HostedApp.swift; do
  commit with-tests "$file"
  expect 0 "just check passed" "$check" "what decides how tests are built or run: $file"
done
for file in Justfile scripts/run-tests.sh scripts/quick-check.sh scripts/with-temporary-home.sh; do
  commit with-tests "$file"
  expect 0 "just check passed" "$check;$tests;$lint" "what decides how tests are built or run: $file"
done
commit with-tests Sources/ChidoriApp/Undo/A.swift broken
expect 1 ": failed (just check-affected failed)" "$affected" "a failing check of the affected tests"
git push --quiet --force origin main:main
git fetch --quiet

commit main scripts/new.sh
expect 0 "just check passed with Xcode 27X1, 0 tests skipped; scripts tested and linted" "$check;$tests;$lint" "a changed script"
# Paths count from the top of the repository, wherever the check is started.
mkdir -p docs
cd docs
expect 0 "scripts tested and linted" "$check;$tests;$lint" "a changed script, started in another folder"
cd ..
commit main Justfile
expect 0 "scripts tested and linted" "$check;$tests;$lint" "a changed Justfile"
# The release scripts read the first ones, and the script tests use the real ones.
for file in Sources/ChidoriApp/App/AppBuild.swift Assets/AppIcon/Chidori.icon/icon.json Assets/AppIcon/Chidori.icon/Assets/new.svg .shellcheckrc; do
  commit main "$file"
  expect 0 "scripts tested and linted" "$check;$tests;$lint" "a changed $file"
done
commit main scripts/new.sh broken-test-scripts
expect 1 ": failed (just test-scripts failed)" "$check;$tests" "failing script tests"
commit main scripts/new.sh broken-lint-scripts
expect 1 ": failed (just lint-scripts failed)" "$check;$tests;$lint" "a script that ShellCheck rejects"
commit main scripts/README.md
expect 0 "docs only, no build; scripts tested and linted" "$tests;$lint" "docs beside the scripts"

# Without a common commit, git can't say what changed.
git checkout --quiet --orphan unrelated
git commit --quiet -m unrelated
expect 0 "scripts tested and linted" "$check;$tests;$lint" "git can't tell whether scripts changed"

# main's own changes since the branch started aren't the pull request's.
commit main scripts/later.sh
git push --quiet origin topic:main
commit main Sources/A.swift
expect 0 "Xcode 27X1, 0 tests skipped; red-first" "$check" "only main changed the scripts"

# Git sets GIT_DIR and more for what it calls. Each time in a new repository, so that
# damage from the first doesn't hide that of the second.
commit main scripts/new.sh
for caller in from_hook from_rebase; do
  cp -R "$work/repo" "$work/$caller"
  git -C "$work/$caller" worktree add --quiet -b linked "$work/$caller.linked"
  if "$caller" "$work/$caller.linked" bash "$scripts/local-check.sh"; then
    echo "ok: it leaves the repository alone when git calls it ($caller)"
  else
    printf 'FAILED: it leaves the repository alone when git calls it (%s); output:\n%s\n' "$caller" "$(cat "$work/output")"
    failures=$((failures + 1))
  fi
done

if ((failures > 0)); then
  echo "$failures local-check test(s) failed" >&2
  exit 1
fi
