#!/usr/bin/env bash
# Tests for the local merge gate, in a throwaway repository with fake `gh`,
# `just` and `xcodebuild` commands. Usage: scripts/tests/local-check.test.sh
set -euo pipefail

scripts="$(cd "$(dirname "$0")/.." && pwd)"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export WORK="$work"
# The fakes need no build slot, so don't wait for a real one.
export CHIDORI_SLOT=held
# The fake `just` notes it, so only what the script itself sets may show.
unset CHIDORI_REQUIRE_FFMPEG
failures=0

mkdir "$work/bin"
# The fake API answers the pull request query from $WORK/pulls.json, through the
# script's own jq filter, and records posted statuses. A CHANGED_PULLS file
# replaces the answer once `just` has run.
cat > "$work/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$*" in
  "repo view"*) echo owner/repo ;;
  *"/pulls"*) jq -r "$4" "$WORK/pulls.json" ;;
  *"/statuses/"*) printf '%s\n' "$*" >> "$WORK/statuses" ;;
esac
GH
cat > "$work/bin/just" <<'JUST'
#!/usr/bin/env bash
echo "just $* ffmpeg=${CHIDORI_REQUIRE_FFMPEG:-}" >> "$WORK/calls"
if [[ -e "$WORK/changed.json" ]]; then mv "$WORK/changed.json" "$WORK/pulls.json"; fi
# scripts/slot.sh ends like this without a slot, or after the time limit.
if [[ -e busy ]]; then exit 75; fi
if [[ -e slow ]]; then exit 124; fi
if [[ -e status ]]; then exit "$(cat status)"; fi
[[ ! -e broken && ! -e "broken-$1" && ! -e untracked ]]
JUST
printf '#!/usr/bin/env bash\necho "Build version 27X1"\n' > "$work/bin/xcodebuild"
chmod +x "$work/bin/"*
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
printf 'echo "red-first" >> "$WORK/calls"\n[[ ! -e not-red ]]\n' > scripts/red-first.sh
git add scripts
git commit --quiet -m base
git push --quiet origin main
# Another pull request's branch, holding code, to stack on.
git checkout --quiet -b lower
mkdir Sources
echo change > Sources/Lower.swift
git add Sources
git commit --quiet -m lower
git push --quiet origin lower

# pulls BASE LABELS_JSON [STATE] [SHA] — prints the API answer for one pull request.
pulls() {
  printf '[{"state":"%s","head":{"sha":"%s"},"base":{"ref":"%s"},"labels":%s}]' \
    "${3:-open}" "${4:-$(git rev-parse HEAD)}" "$1" "$2"
}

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

# expect STATUS LAST_POSTED CALLS NAME — runs the gate on HEAD, then checks its
# exit status, the last posted status, the calls, and that nothing is left over.
# LAST_POSTED "" means no status was posted at all.
expect() {
  local want=$1 posted=$2 calls=$3 name=$4 got=0 output last made
  : > "$work/statuses"
  : > "$work/calls"
  touch untracked
  output=$(bash "$scripts/local-check.sh" 2>&1) || got=$?
  rm untracked
  last=$(tail -n 1 "$work/statuses")
  made=$(paste -sd ';' "$work/calls")
  if [[ $got == "$want" && $made == "$calls" && $last == *"$posted"* &&
    (-n "$posted" || -z "$last") && $(git worktree list | wc -l) -eq 1 &&
    -z "$(git for-each-ref refs/local-check)" ]]; then
    echo "ok: $name"
  else
    printf 'FAILED: %s: exit %s, calls "%s", last status "%s", output:\n%s\n' \
      "$name" "$got" "$made" "$last" "$output"
    failures=$((failures + 1))
  fi
}

check="just check ffmpeg=1"
tests="just test-scripts ffmpeg="
lint="just lint-scripts ffmpeg="

commit main Sources/A.swift
pulls main '[{"name":"ci"}]' > "$work/pulls.json"
expect 0 "state=success -f context=Local check -f description=just check passed with Xcode 27X1" "$check" "passing code, scripts unchanged"

pulls main '[]' closed > "$work/pulls.json"
expect 1 "" "" "closed pull request"
pulls main '[]' open 0000 > "$work/pulls.json"
expect 1 "" "" "commit is not the head"
echo 'not json' > "$work/pulls.json"
expect 1 "" "" "GitHub lookup fails"

pulls main '[]' > "$work/pulls.json"
pulls main '[{"name":"behavior"}]' > "$work/changed.json"
expect 1 "state=failure" "$check" "label added during the run"

pulls gone '[]' > "$work/pulls.json"
expect 128 "state=pending" "" "a run that dies replaces the old status"

pulls main '[{"name":"m3"},{"name":"behavior"}]' > "$work/pulls.json"
expect 0 "red-first passed" "$check;red-first" "behavior label"

commit main not-red 'scripts/red-first.sh=exit 0'
pulls main '[{"name":"behavior"}]' > "$work/pulls.json"
expect 1 "state=failure -f context=Local check -f description=red-first failed" "$check;$tests;$lint;red-first" "red-first comes from main"

commit main broken
pulls main '[{"name":"behavior"}]' > "$work/pulls.json"
expect 1 "description=just check failed" "$check" "failing check"

commit main busy
pulls main '[]' > "$work/pulls.json"
expect 75 "state=error -f context=Local check -f description=just check got no build slot; run it again" "$check" "no build slot isn't a failure"
commit main slow
pulls main '[]' > "$work/pulls.json"
expect 124 "state=error -f context=Local check -f description=just check took too long; run it again" "$check" "the time limit isn't a failure"
# Ctrl-C, and slot.sh when it is stopped.
for status in 130 143; do
  commit main "status=$status"
  pulls main '[]' > "$work/pulls.json"
  expect "$status" "state=error -f context=Local check -f description=just check was interrupted; run it again" "$check" "an interrupted check isn't a failure ($status)"
done
# 134 and 141: a crash and a broken pipe, which come back every time.
for status in 128 134 141; do
  commit main "status=$status"
  pulls main '[]' > "$work/pulls.json"
  expect 1 "state=failure -f context=Local check -f description=just check failed" "$check" "another status is a failure ($status)"
done

commit main docs/a.md
pulls main '[]' > "$work/pulls.json"
expect 0 "docs only, no build" "" "docs only"

commit main 'scripts/changed-paths.sh=echo true'
pulls main '[]' > "$work/pulls.json"
expect 0 "just check passed" "$check;$tests;$lint" "the classifier comes from main"

commit lower docs/a.md
pulls lower '[]' > "$work/pulls.json"
expect 0 "just check passed" "$check" "docs stacked on unmerged code"

commit main scripts/new.sh
pulls main '[]' > "$work/pulls.json"
expect 0 "just check passed with Xcode 27X1; scripts tested and linted" "$check;$tests;$lint" "a changed script"
# Paths count from the top of the repository, wherever the check is started.
mkdir -p docs
cd docs
expect 0 "scripts tested and linted" "$check;$tests;$lint" "a changed script, started in another folder"
cd ..
commit main Justfile
pulls main '[]' > "$work/pulls.json"
expect 0 "scripts tested and linted" "$check;$tests;$lint" "a changed Justfile"
# The release scripts read these two, and the script tests use the real ones.
for file in Sources/ChidoriApp/App/AppBuild.swift Assets/AppIcon/Chidori.icns .shellcheckrc; do
  commit main "$file"
  pulls main '[]' > "$work/pulls.json"
  expect 0 "scripts tested and linted" "$check;$tests;$lint" "a changed $file"
done
commit main scripts/new.sh broken-test-scripts
pulls main '[]' > "$work/pulls.json"
expect 1 "state=failure -f context=Local check -f description=just test-scripts failed" "$check;$tests" "failing script tests"
commit main scripts/new.sh broken-lint-scripts
pulls main '[]' > "$work/pulls.json"
expect 1 "state=failure -f context=Local check -f description=just lint-scripts failed" "$check;$tests;$lint" "a script that ShellCheck rejects"
commit main scripts/README.md
pulls main '[]' > "$work/pulls.json"
expect 0 "docs only, no build; scripts tested and linted" "$tests;$lint" "docs beside the scripts"

# Without a common commit, git can't say what changed.
git checkout --quiet --orphan unrelated
git commit --quiet -m unrelated
pulls main '[]' > "$work/pulls.json"
expect 0 "scripts tested and linted" "$check;$tests;$lint" "git can't tell whether scripts changed"

# main's own changes since the branch started aren't the pull request's.
commit main scripts/later.sh
git push --quiet origin topic:main
commit main Sources/A.swift
pulls main '[]' > "$work/pulls.json"
expect 0 "Xcode 27X1" "$check" "only main changed the scripts"

if ((failures > 0)); then
  echo "$failures local-check test(s) failed" >&2
  exit 1
fi
