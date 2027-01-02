#!/usr/bin/env bash
# Tests for `just merge`, in a throwaway repository with a fake GitHub: `gh`
# answers from files, through the script's own jq filters, and merges into the
# throwaway origin as GitHub does. `just`, `xcodebuild`, `shellcheck` and `sleep`
# are fakes too.
# Usage: scripts/tests/merge.test.sh
set -euo pipefail
# shellcheck source=scripts/tests/git-environment.sh
. "$(dirname "$0")/git-environment.sh"

scripts="$(cd "$(dirname "$0")/.." && pwd)"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# The red-first check runs through slot.sh, which must not wait for a real slot.
export CHIDORI_SLOT=held LC_ALL=C
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
unset CHIDORI_REQUIRE_FFMPEG CHIDORI_WAITED

# --- Fakes ------------------------------------------------------------------

mkdir "$work/bin"
# event NAME — runs the file on/NAME-COUNT, so that a test can change something
# or kill the script at that moment.
cat > "$work/bin/event" <<'SH'
event() {
  local count
  count=$(($(cat "$WORK/count.$1" 2>/dev/null || echo 0) + 1))
  echo "$count" > "$WORK/count.$1"
  if [[ -e "$WORK/on/$1-$count" ]]; then . "$WORK/on/$1-$count"; fi
}
# Like GitHub, it doesn't notice a GIT_DIR that the script was called with.
origin() { git --git-dir="$WORK/origin.git" "$@"; }
# push_main FILE — somebody else's commit on main.
push_main() {
  local tree
  tree=$( (origin ls-tree main; printf '100644 blob %s\t%s\n' "$(echo "$1" | origin hash-object -w --stdin)" "$1") | origin mktree)
  origin update-ref refs/heads/main "$(origin commit-tree "$tree" -p main -m "other: $1")"
}
# push_pull PR — a new commit on a pull request.
push_pull() {
  origin update-ref "refs/pull/$1/head" "$(origin commit-tree "refs/pull/$1/head^{tree}" -p "refs/pull/$1/head" -m more)"
}
SH
cat > "$work/bin/gh" <<'SH'
#!/usr/bin/env bash
. "$(dirname "$0")/event"
if [[ -e "$WORK/offline" ]]; then echo "error connecting to api.github.com" >&2; exit 1; fi
if [[ -e "$WORK/hangs" ]]; then exec /bin/sleep 100; fi
all="$*"
command="$1 $2"
number=${3:-}
pull="$WORK/pulls/$number"
head() { origin rev-parse "refs/pull/$number/head"; }
refuse() { printf 'hint: something for agents\nX Pull request #%s is not mergeable: %s\n' "$number" "$1" >&2; exit 1; }
filter="" matched="" subject="" body="" sha="" posted="" description=""
while (($# > 0)); do
  case $1 in
    --jq) filter=$2 ;;
    --match-head-commit) matched=$2 ;;
    --subject) subject=$2 ;;
    --body) body=$2 ;;
    */statuses/*) sha=${1##*/} ;;
    state=*) posted=${1#*=} ;;
    description=*) description=${1#*=} ;;
    number=*) number=${1#*=}; pull="$WORK/pulls/$number" ;;
  esac
  shift
done
case "$command" in
  "repo view") echo owner/repo ;;
  "api repos/owner/repo/rules/branches/main")
    jq -n --argjson strict "$(cat "$WORK/strict")" \
      '[{type: "deletion"}, {type: "required_status_checks", parameters: {strict_required_status_checks_policy: $strict}}]' |
      jq -r "$filter" ;;
  "api repos/owner/repo/actions/workflows/ci.yml/runs?"*)
    event nightly
    jq -n --arg conclusion "$(cat "$WORK/nightly")" '{workflow_runs: [{id: 5, status: "completed", conclusion: $conclusion,
      updated_at: (now - 10900 | floor | todate), head_sha: "abcdef0123", html_url: "https://github.com/run/5"}]}' |
      jq -r "$filter" ;;
  "api repos/owner/repo/issues?"*) echo '[]' | jq -r "$filter" ;;
  "api graphql")
    event threads
    [[ "$all" == *" owner=owner "*" name=repo "*"reviewThreads(first: 100)"* ]] || exit 1
    jq '{data: {repository: {pullRequest: {reviewThreads: {nodes: .[:100], pageInfo: {hasNextPage: (length > 100)}}}}}}' \
      "$pull/threads" | jq -r "$filter" ;;
  "api --silent")
    event post
    # GitHub accepts at most 140 characters.
    if ((${#description} > 140)) || [[ "$all" != *"context=Merge check"* ]]; then echo "HTTP 422" >&2; exit 1; fi
    echo "$sha $posted $description" >> "$WORK/statuses"
    event posted ;;
  "pr view")
    event view
    [[ -d "$pull" ]] || exit 1
    jq -n --arg state "$(cat "$pull/state")" --arg head "$(head)" --arg base "$(cat "$pull/base")" \
      --argjson draft "$(cat "$pull/draft")" --argjson labels "$(cat "$pull/labels")" \
      --arg merged "$(cat "$pull/merged")" --arg title "$(cat "$pull/title")" --arg body "$(cat "$pull/body")" \
      '{state: $state, headRefOid: $head, baseRefName: $base, isDraft: $draft, labels: $labels, title: $title,
        body: $body, mergeCommit: (if $merged == "" then null else {oid: $merged} end)}' | jq -r "$filter" ;;
  "pr list")
    for pull in "$WORK/pulls/"*; do
      number=${pull##*/}
      if [[ "$(cat "$pull/state")" != OPEN ]]; then continue; fi
      # Pull requests without any check have an empty list.
      status=$(grep "^$(head) " "$WORK/statuses" | tail -n 1 | cut -d ' ' -f 2 | tr '[:lower:]' '[:upper:]')
      jq -n --arg head "$(head)" --arg status "$status" '{headRefOid: $head, statusCheckRollup:
        (if $status == "" then [] else [{__typename: "CheckRun", name: "Lint", conclusion: "SUCCESS"},
          {__typename: "StatusContext", context: "Merge check", state: $status}] end)}'
    done | jq -s . | jq -r "$filter" ;;
  "pr checks")
    event checks
    # With no check at all, gh fails instead of listing none.
    if [[ "$(cat "$pull/checks")" == none ]]; then echo "no checks reported on the 'topic$number' branch" >&2; exit 1; fi
    jq -r "$filter" "$pull/checks" ;;
  "pr merge")
    event merge
    [[ "$all" == *" --squash "* && "$all" != *--admin* && "$all" != *--auto* ]] || refuse "wrong options"
    [[ "$(cat "$pull/state")" == OPEN ]] || refuse "it isn't open"
    [[ "$(head)" == "$matched" ]] || refuse "Head branch was modified"
    grep "^$matched " "$WORK/statuses" | tail -n 1 | grep -q "^$matched success" || refuse "the base branch policy prohibits the merge."
    jq -e 'all(.[]?; .isResolved)' "$pull/threads" > /dev/null || refuse "the base branch policy prohibits the merge."
    if [[ "$(cat "$WORK/strict")" == true ]] && ! origin merge-base --is-ancestor main "$matched"; then
      refuse "the head branch is not up to date with the base branch."
    fi
    tree=$(origin merge-tree --write-tree main "$matched") || refuse "conflict"
    new=$(printf '%s\n\n%s\n' "$subject" "$body" | origin commit-tree "$tree" -p main)
    origin update-ref refs/heads/main "$new"
    echo MERGED > "$pull/state"
    echo "$new" > "$pull/merged"
    event merged ;;
  *) echo "unexpected: gh $all" >> "$WORK/unexpected"; exit 1 ;;
esac
SH
# The checks fail when the tree holds a file "broken", or both halves of a clash.
cat > "$work/bin/just" <<'SH'
#!/usr/bin/env bash
. "$(dirname "$0")/event"
echo "$1${CHIDORI_REQUIRE_FFMPEG:+ ffmpeg} $(ls Sources | paste -sd ' ' -)" >> "$WORK/calls"
if [[ $1 == check* && -e "$WORK/log" ]]; then cat "$WORK/log" > "$CHIDORI_TEST_LOG"; fi
event "$1"
# As the script tests do, in a repository of their own.
if [[ $1 == test-scripts ]]; then
  git init --quiet "$WORK/own"
  git -C "$WORK/own" config user.name own
fi
if [[ -e status ]]; then exit "$(cat status)"; fi
if [[ -e broken || (-e clash-a && -e clash-b) ]]; then echo "✘ Test aFails() failed"; exit 1; fi
SH
printf '#!/usr/bin/env bash\n[[ ! -e "$WORK/no-xcode" ]] && echo "Build version $(cat "$WORK/xcode")"\n' > "$work/bin/xcodebuild"
printf '#!/usr/bin/env bash\necho "Swift 6.4"\n' > "$work/bin/swift"
printf '#!/usr/bin/env bash\n[[ $1 == -buildVersion ]] && echo 26D1\n' > "$work/bin/sw_vers"
for name in ffmpeg ffprobe; do printf '#!/usr/bin/env bash\nprintf "%s version 9.1\\nbuilt with clang\\n"\n' "$name" > "$work/bin/$name"; done
printf '#!/usr/bin/env bash\n' > "$work/bin/shellcheck"
printf '#!/usr/bin/env bash\n. "$(dirname "$0")/event"\nevent sleep\n' > "$work/bin/sleep"
# It would keep the lock if it had it, so it notes whether it does.
cat > "$work/bin/caffeinate" <<'SH'
#!/usr/bin/env bash
if { : >&9; } 2>/dev/null; then lock=" with the lock"; fi
echo "$*${lock:-}" >> "$WORK/caffeinate"
SH
chmod +x "$work/bin/"{gh,just,xcodebuild,swift,sw_vers,ffmpeg,ffprobe,shellcheck,sleep,caffeinate}
export PATH="$work/bin:$PATH"

# --- Setup ------------------------------------------------------------------

template="$work/template"
mkdir -p "$template"/{pulls,on}
git init --quiet --bare --initial-branch=main "$template/origin.git"
git init --quiet --initial-branch=main "$template/repo"
cd "$template/repo"
git remote add origin ../origin.git
mkdir scripts Sources
cp "$scripts/"{merge,checks,slot,changed-paths,check-pr-title,nightly-result,critical-file}.sh scripts/
cat > scripts/red-first.sh <<'SH'
echo "red-first $(ls Sources | paste -sd ' ' -) against $(git log -1 --format=%s "$1")" >> "$WORK/calls"
. "$(dirname "$(command -v gh)")/event"
event red
if [[ -e red-status ]]; then exit "$(cat red-status)"; fi
SH
echo 0 > Sources/0
printf '%s\n' '# critical' 'Sources/Undo*' > scripts/critical-paths.txt
echo 0 > shared
git add .
git commit --quiet -m base
git push --quiet "$template/origin.git" main
echo false > "$template/strict"
echo success > "$template/nightly"
echo 27X1 > "$template/xcode"
echo "✔ Test run with 9 tests in 2 suites passed after 0.001 seconds." > "$template/log"
touch "$template/calls" "$template/statuses"
cd "$work"

# fresh — forgets the last test's repository and pull requests.
fresh() {
  cd "$work"
  rm -rf "$WORK"
  cp -R "$template" "$WORK"
  cd "$WORK/repo"
}
# pull PR FILE[=CONTENT]... — opens a pull request, from $from or main.
pull() {
  local number=$1 file
  shift
  git checkout --quiet -B "topic$number" "${from:-main}"
  for file in "$@"; do
    mkdir -p "$(dirname "${file%%=*}")"
    echo "${file#*=}" > "${file%%=*}"
    git add -- "${file%%=*}"
  done
  git commit --quiet -m "commit of $number"
  git push --quiet origin "HEAD:refs/pull/$number/head"
  git checkout --quiet main
  mkdir "$WORK/pulls/$number"
  cd "$WORK/pulls/$number"
  echo OPEN > state
  echo main > base
  echo false > draft
  echo '[{"name":"ci"}]' > labels
  echo "feat: add \"$number\" & more" > title
  printf '## What changes\r\n\r\nThing %s.\r\n\r\nFixes #9\r\n\r\n## Checks\r\n\r\n- [x] secret\r\n' "$number" > body
  echo '[{"name":"Pull request title","bucket":"pass"},{"name":"Lint","bucket":"skipping"},{"name":"Merge check","bucket":"fail"},{"name":"Local check","bucket":"fail"}]' > checks
  : > merged
  echo '[]' > threads
  cd "$WORK/repo"
}
# move_away PR FILE — its commit also removes the file.
move_away() {
  git checkout --quiet "topic$1"
  git rm --quiet -- "$2"
  git commit --quiet --amend --no-edit
  git push --quiet --force origin "HEAD:refs/pull/$1/head"
  git checkout --quiet main
}
behavior='[{"name":"m3"},{"name":"behavior"}]'
# at EVENT CODE — runs code in a fake at that moment.
at() { echo "$2" > "$WORK/on/$1"; }
# The script's own process: the fakes kill it through this file.
start() {
  bash "$scripts/merge.sh" "$@" > "$WORK/output" 2>&1 &
  echo $! > "$WORK/pid"
}
run() {
  : > "$WORK/calls"
  got=0
  start "$@"
  wait "$(cat "$WORK/pid")" 2>/dev/null || got=$?
}

# --- Checks -----------------------------------------------------------------

last_status() {
  local head
  head=$(git -C "$WORK/origin.git" rev-parse "refs/pull/$1/head")
  sed -n "s/^$head //p" "$WORK/statuses" | tail -n 1
}
on_main() { git -C "$WORK/origin.git" log --reverse --format=%s main | sed '1d; s/.*(#\(.*\))$/\1/' | paste -sd ' ' -; }
problem() { problems="$problems
  $1"; }
# After every run: nothing is left over, and only merged heads carry a success.
look_for_leftovers() {
  local dir number status
  if [[ $(git worktree list | wc -l) -ne 1 ]]; then problem "a worktree is left"; fi
  if [[ -n "$(git for-each-ref refs/just-merge)" ]]; then problem "a ref is left"; fi
  if [[ -n "$(find "$WORK/merge" -name 'run.*' 2>/dev/null)" ]]; then problem "a temporary folder is left"; fi
  if [[ -e "$WORK/unexpected" ]]; then problem "$(cat "$WORK/unexpected")"; fi
  for dir in "$WORK/pulls/"*; do
    number=${dir##*/}
    status=$(last_status "$number")
    case "$(cat "$dir/state") $status" in
      "MERGED success "* | "OPEN " | "OPEN error "* | "OPEN failure "* | "CLOSED "*) ;;
      *) problem "#$number is $(cat "$dir/state") with the status \"$status\"" ;;
    esac
  done
}
# expect NAME STATUS MERGED CALLS [TEXT]... — checks the last run: its exit
# status, what is on main, what was checked, and texts of its output. A text
# "N: TEXT" is looked for in the last status of pull request N instead.
expect() {
  local name=$1 want=$2 merged=$3 calls=$4 text problems=""
  shift 4
  if [[ $got != "$want" ]]; then problem "exit $got, not $want"; fi
  if [[ "$(on_main)" != "$merged" ]]; then problem "on main: $(on_main)"; fi
  if [[ "$(paste -sd ';' "$WORK/calls")" != "$calls" ]]; then problem "calls: $(paste -sd ';' "$WORK/calls")"; fi
  for text in "$@"; do
    if [[ "$text" =~ ^([0-9]+):\ (.*)$ ]]; then
      if [[ "$(last_status "${BASH_REMATCH[1]}")" != *"${BASH_REMATCH[2]}"* ]]; then
        problem "status of #${BASH_REMATCH[1]}: $(last_status "${BASH_REMATCH[1]}")"
      fi
    elif ! grep -Fq -- "$text" "$WORK/output"; then problem "the output lacks: $text"; fi
  done
  look_for_leftovers
  verdict "$name"
}
verdict() {
  if [[ -z "$problems" ]]; then echo "ok: $1"; else
    printf 'FAILED: %s:%s\n--- output\n%s\n---\n' "$1" "$problems" "$(cat "$WORK/output")"
  fi
}
# check NAME COMMAND...
check() {
  local problems=""
  if ! "${@:2}"; then problem "not true: ${*:2}"; fi
  verdict "$1"
}
# in_background NAME COMMAND... — runs tests in a folder of their own, so that
# many can run at the same time. The last line shows that none is missing.
in_background() {
  export WORK="$work/$1" CHIDORI_MERGE_DIR="$work/$1/merge"
  { "${@:2}"; echo "end of $1"; } > "$work/$1.result" 2>&1 &
}
main_commit() { git -C "$WORK/origin.git" log -1 --format=%h --abbrev=7 "main$1"; }

# --- One, two and three -----------------------------------------------------

together() {
  fresh
  pull 1 Sources/1
  base=$(main_commit "")
  run 1
  expect "one pull request" 0 "1" "check ffmpeg 0 1" "#1 merged as $(main_commit "")" \
    "1: success tested on main $base: just check passed with Xcode 27X1"
  check "the squashed commit is GitHub's title, with the body up to the checks" test \
    "$(git -C "$WORK/origin.git" log -1 --format=%B main)" = 'feat: add "1" & more (#1)

## What changes

Thing 1.

Fixes #9'
  check "it was pending meanwhile" grep -q "pending" "$WORK/statuses"
  run 1
  expect "one that is already merged" 0 "1" "" "#1 merged already"

  fresh
  for i in 1 2 3; do pull $i Sources/$i; done
  echo "$behavior" > "$WORK/pulls/1/labels"
  echo "$behavior" > "$WORK/pulls/3/labels"
  at check-1 'cut -d " " -f 2 "$WORK/statuses" | paste -sd " " - > "$WORK/during"'
  base=$(main_commit "")
  run 3 1 2
  expect "three, in the order given, with one check and red-first for each on its own" 0 "3 1 2" \
    "red-first 0 3 against base;red-first 0 1 against base;check ffmpeg 0 1 2 3" \
    "3: success tested with #1 #2 on main $base: just check passed with Xcode 27X1, 0 tests skipped; red-first passed" \
    "2: success tested with #3 #1 on main $base: just check passed with Xcode 27X1"
  check "all are pending during the check" test "$(cat "$WORK/during")" = "pending pending pending"
  check "a head gets its success right before its merge" test \
    "$(cut -d ' ' -f 2 "$WORK/statuses" | paste -sd ' ' -)" = "pending pending pending success success success"

  fresh
  pull 1 docs/a.md
  pull 2 features/b.feature
  run 1 2
  expect "docs only" 0 "1 2" "" "1: docs only, no build"
  fresh
  pull 1 docs/a.md
  pull 2 scripts/b.sh
  run 1 2
  expect "docs beside a script: the whole is judged" 0 "1 2" \
    "check ffmpeg 0;test-scripts 0;lint-scripts 0" "1: scripts tested and linted"

  fresh
  pull 1 Sources/1
  git -C "$WORK/origin.git" update-ref refs/heads/main "$(git -C "$WORK/origin.git" commit-tree 'main^{tree}' -p main -m 'other: x')"
  run 1
  expect "a branch behind main is tested on top of it" 0 "other: x 1" "check ffmpeg 0 1" "#1 merged"

  for arguments in "" "1 2 3 4" "1 1" "x" "0"; do
    # shellcheck disable=SC2086
    run $arguments
    check "refuses the arguments \"$arguments\"" test "$got" -eq 2
  done
}

# --- main's scripts, and what an earlier run left ----------------------------

before() {
  for script in merge checks slot; do
    fresh
    pull 1 Sources/1
    echo "# newer" >> "scripts/$script.sh"
    git commit --quiet -am "newer $script"
    git push --quiet origin main
    run 1
    expect "it isn't main's $script.sh" 1 "newer $script" "" "#1 not merged: scripts/$script.sh here isn't main's" "git worktree add"
    check "and nothing is posted ($script)" test ! -s "$WORK/statuses"
  done
  fresh
  pull 1 Sources/1 broken 'scripts/checks.sh=check_commit() { result=fine; }'
  run 1
  expect "main's scripts judge a pull request that changes them" 1 "" "check ffmpeg 0 1" "1: failure just check failed"

  fresh
  for i in 1 2 3 4; do pull $i Sources/$i; done
  echo CLOSED > "$WORK/pulls/3/state"
  for i in 2 3; do echo "$(git -C "$WORK/origin.git" rev-parse refs/pull/$i/head) success tested" >> "$WORK/statuses"; done
  at check-1 'cp "$WORK/statuses" "$WORK/during"'
  run 1
  expect "a success that a killed run left on another pull request" 0 "1" "check ffmpeg 0 1" "2: error left by an earlier run"
  check "is taken back before the check" grep -q "error left by an earlier run" "$WORK/during"
  check "the others keep what they have" test "$(last_status 3)$(last_status 4)" = "success tested"

  fresh
  for i in 1 2; do pull $i Sources/$i; done
  echo "$behavior" > "$WORK/pulls/1/labels"
  touch "$WORK/no-xcode"
  run 1 2
  expect "a problem of this Mac isn't a failure, and stops everything" 69 "" "" \
    "1: error xcodebuild doesn't work on this Mac" "2: error xcodebuild doesn't work on this Mac"
}

# --- Left out ---------------------------------------------------------------

left_out() {
  fresh
  pull 1 Sources/1 shared=1
  pull 2 Sources/2 shared=2
  pull 3 Sources/3
  run 1 2 3
  expect "a conflict with an earlier one" 1 "1 3" "check ffmpeg 0 1 3" \
    "#2 not merged: conflicts with main or an earlier one in shared" "2: error conflicts with main or an earlier one in shared"
  fresh
  pull 1 shared=1
  pull 2 Sources/2
  from=topic1 pull 3 shared=3
  run 1
  run 3 2
  expect "a conflict with main" 1 "1 2" "check ffmpeg 0 2" "#3 not merged: conflicts with main or an earlier one in shared"

  fresh
  pull 1 Sources/1
  pull 2 Sources/2 broken
  pull 3 Sources/3
  run 1 2 3
  expect "a red tree with one guilty" 1 "1 3" \
    "check ffmpeg 0 1 2 3;check ffmpeg 0 1;check ffmpeg 0 1 2;check ffmpeg 0 1 3" \
    "#2 not merged: just check failed" "2: failure just check failed" "✘ Test aFails() failed"
  check "the failure of the whole is an error for each head" test \
    "$(grep -c " error just check failed together with" "$WORK/statuses")" -eq 3
  fresh
  pull 1 clash-a
  pull 2 clash-b
  run 1 2
  expect "two that only fail together" 1 "1" "check ffmpeg 0;check ffmpeg 0;check ffmpeg 0" "2: failure"

  fresh
  pull 1 Sources/1
  pull 2 Sources/2 red-status=1
  echo "$behavior" > "$WORK/pulls/2/labels"
  run 1 2
  expect "red-first failing for one" 1 "1" "red-first 0 2 against base;check ffmpeg 0 1" "2: failure red-first failed"
  for status in 75 124 143; do
    fresh
    pull 1 Sources/1 "status=$status"
    pull 2 Sources/2
    run 1 2
    expect "a check without a result says nothing about the heads ($status)" "$status" "" "check ffmpeg 0 1 2" \
      "1: error just check" "2: error just check"
  done

  # What slot.sh prints when the time is up.
  fresh
  pull 1 Sources/1 status=1
  at check-1 'printf "%s\n" "Stopped after 900 seconds: just" "Failed before that: fails()" "Still running: hangs()"'
  run 1
  expect "the output names what failed and what ran when the time was up" 1 "" "check ffmpeg 0 1" \
    "1: failure just check failed" "Failed before that: fails()" "Still running: hangs()"

  for change in "draft true draft" "base lower base" "state CLOSED closed" "title Wrong title"; do
    read -r file value text <<< "$change"
    fresh
    pull 1 Sources/1
    pull 2 Sources/2
    echo "$value" > "$WORK/pulls/1/$file"
    run 1 2
    expect "not ready from the start: $file" 1 "2" "check ffmpeg 0 2" "$text"
  done
  fresh
  pull 1 Sources/1
  echo '[{"name":"Pull request title","bucket":"pass"},{"name":"Workflow lint","bucket":"fail"}]' > "$WORK/pulls/1/checks"
  run 1
  expect "another check is red" 1 "" "" "these checks failed: Workflow lint"
  for checks in '[{"name":"Lint","bucket":"pass"}]' '[{"name":"Pull request title","bucket":"pending"}]'; do
    fresh
    pull 1 Sources/1
    echo "$checks" > "$WORK/pulls/1/checks"
    run 1
    expect "a title check that never comes: $checks" 1 "" "check ffmpeg 0 1" \
      "these checks still aren't done after 5 minutes: Pull request title; call again once they are"
  done
  for bucket in pending fail; do
    fresh
    pull 1 Sources/1
    echo '[{"name":"Pull request title","bucket":"pass"},{"name":"CodeRabbit","bucket":"'$bucket'"}]' > "$WORK/pulls/1/checks"
    run 1
    expect "a review by CodeRabbit that is stuck or failed holds up nothing: $bucket" 0 "1" "check ffmpeg 0 1"
  done
  fresh
  pull 1 docs/1.md
  cp "$WORK/pulls/1/checks" "$WORK/green"
  echo '[]' > "$WORK/pulls/1/checks"
  at sleep-2 'cp "$WORK/green" "$WORK/pulls/1/checks"'
  run 1
  expect "waits for a check that still runs" 0 "1" ""

  fresh
  pull 1 Sources/1
  run 1 7
  expect "a pull request that doesn't exist" 1 "" "" "Can't read #7"

  fresh
  long=$(printf 'long%.0s' {1..50})
  pull 1 "$long"
  from=topic1 pull 2 "$long=other"
  run 1
  run 2
  expect "a reason longer than GitHub allows" 1 "1" "" "2: error conflicts with main or an earlier one in ..."
}

# --- GitHub's own checks ------------------------------------------------------

# lint BUCKET [PR] — a check beside the title's that GitHub doesn't require.
lint() {
  echo '[{"name":"Pull request title","bucket":"pass"},{"name":"Workflow lint","bucket":"'"$1"'"},{"name":"Merge check","bucket":"pending"}]' \
    > "$WORK/pulls/${2:-1}/checks"
}
other_checks() {
  local answer
  fresh
  pull 1 Sources/1
  lint pending
  at check-1 'sed -i.old "s/\"Workflow lint\",\"bucket\":\"pending/\"Workflow lint\",\"bucket\":\"fail/" "$WORK/pulls/1/checks"'
  run 1
  expect "one that runs at the start and fails during the local check" 1 "" "check ffmpeg 0 1" \
    "#1 not merged: these checks failed: Workflow lint" "1: error these checks failed: Workflow lint"
  check "GitHub isn't asked to merge then" test ! -e "$WORK/count.merge"

  fresh
  pull 1 Sources/1
  pull 2 Sources/2
  lint pending
  run 1 2
  expect "one that never ends is named, and the others go on without it" 1 "2" "check ffmpeg 0 1 2;check ffmpeg 0 2" \
    "#1 not merged: these checks still aren't done after 5 minutes: Workflow lint; call again once they are"
  check "it waited 5 minutes" test "$(cat "$WORK/count.sleep")" -ge 60

  fresh
  pull 1 Sources/1
  lint pending
  cp "$WORK/pulls/1/checks" "$WORK/green"
  sed -i.old 's/pending/pass/g' "$WORK/green"
  at check-1 'cp "$WORK/pulls/1/checks" "$WORK/during"'
  at sleep-2 'cp "$WORK/green" "$WORK/pulls/1/checks"'
  run 1
  expect "one that still runs after the local check is waited for" 0 "1" "check ffmpeg 0 1"
  check "the local check ran beside it" grep -q pending "$WORK/during"

  fresh
  pull 1 Sources/1
  lint cancel
  run 1
  expect "a canceled one without a newer run counts as failed" 1 "" "" "these checks failed: Workflow lint"

  fresh
  pull 1 Sources/1
  echo '[{"name":"Pull request title","bucket":"pending"},{"name":"Workflow lint","bucket":"fail"}]' > "$WORK/pulls/1/checks"
  run 1
  expect "a failed one counts also while another still runs" 1 "" "" "these checks failed: Workflow lint"

  fresh
  pull 1 Sources/1
  lint someday
  run 1
  expect "a state that a later gh may have isn't taken for passed" 1 "" "check ffmpeg 0 1" \
    "these checks still aren't done after 5 minutes: Workflow lint"

  # An error, no word at all, and an answer that can't be read.
  for answer in "exit 1" "exit 0" 'echo broken > "$pull/checks"'; do
    fresh
    pull 1 Sources/1
    pull 2 Sources/2
    for i in 1 2 3; do at checks-$i "$answer"; done
    run 1 2
    expect "no answer about the checks isn't taken for checks that still run: $answer" 1 "2" "check ffmpeg 0 2" \
      "#1 not merged: GitHub doesn't say how its checks went"
  done
  fresh
  pull 1 Sources/1
  at check-1 'touch "$WORK/silent"'
  for i in 2 3 4; do at checks-$i '[[ ! -e "$WORK/silent" ]] || exit 1'; done
  run 1
  expect "nor right before the merge" 1 "" "check ffmpeg 0 1" "1: error GitHub doesn't say how its checks went"
  fresh
  pull 1 Sources/1
  at checks-1 'exit 1'
  run 1
  expect "it asks about the checks again when GitHub doesn't answer once" 0 "1" "check ffmpeg 0 1"

  # Right after a push, and where GitHub runs nothing.
  fresh
  pull 1 Sources/1
  cp "$WORK/pulls/1/checks" "$WORK/green"
  echo none > "$WORK/pulls/1/checks"
  at check-1 'cp "$WORK/green" "$WORK/pulls/1/checks"'
  run 1
  expect "no check at all is an answer, not a question that GitHub left open" 0 "1" "check ffmpeg 0 1"
  fresh
  pull 1 Sources/1
  echo none > "$WORK/pulls/1/checks"
  run 1
  expect "but one that nothing ever checks isn't merged" 1 "" "check ffmpeg 0 1" \
    "these checks still aren't done after 5 minutes: Pull request title"
}

# --- The fast lane ------------------------------------------------------------

fast='[{"name":"m3"},{"name":"fast-lane"}]'
fast_lane() {
  fresh
  pull 1 Sources/1 Sources/Undo1
  pull 2 Sources/2
  for i in 1 2; do echo "$fast" > "$WORK/pulls/$i/labels"; done
  run 1 2
  expect "a critical file isn't for the fast lane, which is found before the check" 1 "2" "check ffmpeg 0 2" \
    "#1 not merged: it has the label fast-lane, but Sources/Undo1 is critical"
  fresh
  pull 1 Sources/Undo1
  run 1
  expect "without the label, nothing is said" 0 "1" "check ffmpeg 0 Undo1"
  fresh
  pull 1 Sources/Undo1
  at check-1 "echo '$fast' > \"\$WORK/pulls/1/labels\""
  run 1
  expect "a label that comes during the check" 1 "" "check ffmpeg 0 Undo1" \
    "1: error it has the label fast-lane, but Sources/Undo1 is critical"
  # The branch can't decide what is critical.
  fresh
  pull 1 Sources/Undo1 "scripts/critical-paths.txt=none"
  echo "$fast" > "$WORK/pulls/1/labels"
  run 1
  expect "main's list counts, not the branch's" 1 "" "" "Sources/Undo1 is critical"
  # Somebody else's change to a critical file, merged right before.
  fresh
  pull 1 Sources/Undo1
  pull 2 Sources/2
  echo "$fast" > "$WORK/pulls/2/labels"
  run 1 2
  expect "one merged together with a critical change" 0 "1 2" "check ffmpeg 0 2 Undo1"
  # Git puts the second one's change into the file that the first has moved.
  fresh
  pull 1 Sources/Undo0=0
  move_away 1 Sources/0
  pull 2 Sources/0=changed
  echo "$fast" > "$WORK/pulls/2/labels"
  run 1 2
  expect "a file that became critical by being moved" 1 "1" "check ffmpeg Undo0;test-scripts Undo0;lint-scripts Undo0" \
    "1: scripts tested and linted" "2: error it has the label fast-lane, but Sources/Undo0 is critical"
  # The first also writes the new name into the list, which the second lands on.
  fresh
  pull 1 Sources/Moved=0 "scripts/critical-paths.txt=Sources/Moved"
  move_away 1 Sources/0
  pull 2 Sources/0=changed
  echo "$fast" > "$WORK/pulls/2/labels"
  run 1 2
  expect "a critical file that was moved together with its line in the list" 1 "1" \
    "check ffmpeg Moved;test-scripts Moved;lint-scripts Moved" "2: error it has the label fast-lane, but Sources/Moved is critical"
  # A new list can't let out what the one before it names.
  fresh
  pull 1 "scripts/critical-paths.txt=Sources/Other"
  pull 2 Sources/Undo1
  echo "$fast" > "$WORK/pulls/2/labels"
  run 1 2
  expect "a file that the one before takes off the list" 1 "1" "check ffmpeg 0;test-scripts 0;lint-scripts 0" \
    "2: error it has the label fast-lane, but Sources/Undo1 is critical"
  # Without a pattern in it, nobody can tell.
  fresh
  echo "# nothing" > scripts/critical-paths.txt
  git commit --quiet -am "an empty list"
  git push --quiet origin main
  pull 1 Sources/1
  echo "$fast" > "$WORK/pulls/1/labels"
  run 1
  expect "an empty list" 1 "$(on_main)" "" "1: error nobody can tell whether it changes a critical file"
  fresh
  pull 1 $'Sources/Undo\a1'
  echo "$fast" > "$WORK/pulls/1/labels"
  run 1
  expect "a name with a control character" 1 "" "" "1: but Sources/Undo1 is critical"
}

# --- Review comments ---------------------------------------------------------

# thread RESOLVED FILE — one review thread, as GitHub lists it.
thread() { printf '{"isResolved": %s, "path": "%s", "comments": {"nodes": [{"body": "$(touch pwned) do this"}]}}' "$1" "$2"; }
review_comments() {
  local open i
  open="[$(thread true docs/a.md), $(thread false Sources/1), $(thread false Sources/9)]"
  fresh
  pull 1 Sources/1
  pull 2 Sources/2
  echo "$open" > "$WORK/pulls/1/threads"
  echo "[$(thread true Sources/2)]" > "$WORK/pulls/2/threads"
  run 1 2
  expect "an unresolved review comment is found before the check, and a resolved one refuses nothing" 1 "2" \
    "check ffmpeg 0 2" "#1 not merged: it has an unresolved review comment in Sources/1"
  check "nothing of its text is printed or run" eval '! grep -rq "do this" "$WORK/output" "$WORK/statuses" && [[ ! -e pwned ]]'

  fresh
  pull 1 Sources/1
  echo "$open" > "$WORK/threads"
  at check-1 'cp "$WORK/threads" "$WORK/pulls/1/threads"'
  run 1
  expect "a comment that comes during the check" 1 "" "check ffmpeg 0 1" \
    "1: error it has an unresolved review comment in Sources/1"
  check "GitHub isn't even asked to merge" test ! -e "$WORK/count.merge"
  fresh
  pull 1 Sources/1
  pull 2 Sources/2
  echo "$open" > "$WORK/threads"
  at merged-1 'cp "$WORK/threads" "$WORK/pulls/2/threads"'
  run 1 2
  expect "a comment that comes right before the merge" 1 "1" "check ffmpeg 0 1 2" \
    "2: error it has an unresolved review comment in Sources/1" "main now holds #1 without the others"
  check "GitHub is asked only for the first" test "$(cat "$WORK/count.merge")" -eq 1

  # Without a status of 0, without a word, and without a list.
  for answer in "exit 1" "exit 0" 'echo null > "$pull/threads"'; do
    fresh
    pull 1 Sources/1
    for i in 1 2 3; do at threads-$i "$answer"; done
    run 1
    expect "no answer isn't taken for no comment: $answer" 1 "" "" \
      "#1 not merged: GitHub doesn't say whether it has an unresolved review comment"
  done
  fresh
  pull 1 Sources/1
  at threads-1 'exit 1'
  run 1
  expect "it asks again when GitHub doesn't answer once" 0 "1" "check ffmpeg 0 1"

  fresh
  pull 1 Sources/1
  jq -n --argjson one "$(thread true docs/a.md)" '[range(100) | $one]' > "$WORK/pulls/1/threads"
  pull 2 Sources/2
  jq -n --argjson one "$(thread true docs/a.md)" '[range(101) | $one]' > "$WORK/pulls/2/threads"
  run 1 2
  expect "more review comments than GitHub lists at once" 1 "1" "check ffmpeg 0 1" \
    "#2 not merged: it has more than 100 review threads, too many to tell whether all are resolved"

  fresh
  pull 1 Sources/1
  echo "[$(thread false 'a\u001b[31m\n#1 merged')]" > "$WORK/pulls/1/threads"
  run 1
  expect "a file name can't write lines or colors of its own" 1 "" "" "#1 not merged: it has an unresolved review comment in a?[31m?#1 merged"
}

# --- The nightly run ---------------------------------------------------------

nightly() {
  fresh
  pull 1 Sources/1
  run 1
  expect "it says how the last nightly run ended" 0 "1" "check ffmpeg 0 1" "just merge: The last CI run on main passed 3 hours ago"
  fresh
  pull 1 Sources/1
  echo cancelled > "$WORK/nightly"
  run 1
  expect "a failed nightly run is a warning, and refuses nothing" 0 "1" "check ffmpeg 0 1" \
    "just merge: WARNING: the last CI run on main ended with cancelled 3 hours ago"
  check "the warning is there again at the end" test "$(tail -n 2 "$WORK/output" | grep -c "ended with cancelled")" -eq 1
  fresh
  pull 1 Sources/1
  at nightly-1 'exit 1'
  run 1
  expect "without an answer about it, the merge goes on" 0 "1" "check ffmpeg 0 1" "WARNING: can't tell how the last nightly CI run ended"
}

# --- Skipped tests -----------------------------------------------------------

skipped() {
  fresh
  pull 1 Sources/1
  run 1
  expect "no test was skipped" 0 "1" "check ffmpeg 0 1" "1: Xcode 27X1, 0 tests skipped"
  check "the display stays on until the script ends, once and without the lock" test \
    "$(cat "$WORK/caffeinate")" = "-d -w $(cat "$WORK/pid")"

  fresh
  pull 1 Sources/1
  pull 2 Sources/2 broken
  run 1 2
  check "also when it checks more than once" test "$(wc -l < "$WORK/caffeinate")" -eq 1

  # Three pull requests, so that the status is as long as it gets.
  fresh
  for i in 1111 2222 3333; do
    pull $i Sources/$i "scripts/$i.sh"
    echo "$behavior" > "$WORK/pulls/$i/labels"
  done
  cat > "$WORK/log" <<'LOG'
➜ Test titleFits() skipped: "macOS draws no windows while the display sleeps"
➜ Test "The message can be read" skipped: "The display is asleep"
✔ Test run with 9 tests in 2 suites passed after 0.001 seconds.
➜ Test readsVideos() skipped: "ffmpeg is not installed"
➜ Test readsMore() skipped: "ffmpeg is not installed"
➜ Test later() skipped.
✔ Test run with 7 tests in 2 suites passed after 0.001 seconds.
LOG
  run 1111 2222 3333
  expect "the status and the output say how many were skipped, and why" 0 "1111 2222 3333" \
    "red-first 0 1111 against base;red-first 0 2222 against base;red-first 0 3333 against base;check ffmpeg 0 1111 2222 3333;test-scripts 0 1111 2222 3333;lint-scripts 0 1111 2222 3333" \
    "1111: 5 tests skipped (display asleep; ...); ..." \
    "5 tests were skipped:" \
    "macOS draws no windows while the display sleeps: titleFits()" \
    'The display is asleep: "The message can be read"' \
    "ffmpeg is not installed: readsVideos(), readsMore()" "no reason given: later()"

  fresh
  pull 1 Sources/1
  echo '➜ Test one() skipped: "This Mac has no camera with a removable card"' >> "$WORK/log"
  run 1
  expect "one long reason is cut between two words" 0 "1" "check ffmpeg 0 1" "1: 1 test skipped (This Mac has no camera with a ...)" \
    "This Mac has no camera with a removable card: one()"

  for log in "" "Build complete!"; do
    fresh
    pull 1 Sources/1
    if [[ -n $log ]]; then echo "$log" > "$WORK/log"; else rm "$WORK/log"; fi
    run 1
    expect "a log without a test run doesn't count as none skipped: \"$log\"" 0 "1" "check ffmpeg 0 1" \
      "1: Xcode 27X1, skipped tests unknown"
  done
}

# --- Changes during the check -----------------------------------------------

changes() {
  for change in \
    'push_pull 1|new commits' \
    "echo '$behavior' > \"\$WORK/pulls/1/labels\"|label" \
    'echo "Wrong title" > "$WORK/pulls/1/title"|title' \
    'echo "[{\"name\":\"Pull request title\",\"bucket\":\"fail\"}]" > "$WORK/pulls/1/checks"|Pull request title' \
    'echo true > "$WORK/pulls/1/draft"|draft' \
    'echo lower > "$WORK/pulls/1/base"|base'; do
    fresh
    pull 1 Sources/1
    pull 2 Sources/2
    at check-1 "${change%|*}"
    run 1 2
    if [[ $change == push_pull* ]]; then
      check "the tested head doesn't stay pending" grep -q "error it has new commits" "$WORK/statuses"
    fi
    expect "changed during the check: ${change##*|}" 1 "2" "check ffmpeg 0 1 2;check ffmpeg 0 2" "#1 not merged" "${change##*|}"
  done
  fresh
  pull 1 Sources/1
  pull 2 Sources/2
  at merged-1 'push_pull 2'
  run 1 2
  expect "a head that changes between the merges leaves a main that nobody tested" 1 "1" "check ffmpeg 0 1 2" \
    "main now holds #1 without the others it was tested with"

  fresh
  pull 1 Sources/1
  pull 2 Sources/2
  at check-1 'push_pull 2'
  run 1 2
  expect "when a later one changed, the first isn't merged without a check of its own" 1 "1" \
    "check ffmpeg 0 1 2;check ffmpeg 0 1" "#2 not merged: it has new commits"

  fresh
  pull 1 Sources/1
  at merge-1 'push_pull 1'
  run 1
  expect "a head that changes at the last moment" 1 "" "check ffmpeg 0 1" "#1 not merged: it has new commits"

  fresh
  pull 1 Sources/1
  pull 2 Sources/2
  at check-1 'push_main x'
  run 1 2
  expect "main moved once" 0 "other: x 1 2" "check ffmpeg 0 1 2;check ffmpeg 0 1 2" "main moved"
  fresh
  pull 1 Sources/1
  echo "$behavior" > "$WORK/pulls/1/labels"
  at check-1 'push_main x'
  at check-2 'push_main y'
  run 1
  expect "main moved twice" 1 "other: x other: y" \
    "red-first 0 1 against base;check ffmpeg 0 1;check ffmpeg 0 1" "main moved twice" "1: error main moved twice"
  fresh
  pull 1 Sources/1
  pull 2 Sources/2
  at merged-1 'push_main x'
  run 1 2
  expect "main moved between the merges" 0 "1 other: x 2" "check ffmpeg 0 1 2;check ffmpeg 0 1 2"

  fresh
  pull 1 Sources/1
  pull 2 Sources/2
  at merge-1 'push_main x'
  run 1 2
  expect "a tree that differs after the merge" 1 "other: x 1" "check ffmpeg 0 1 2" \
    "isn't what was tested" "#2 not merged"
}

# --- GitHub hesitates or refuses --------------------------------------------

hesitation() {
  fresh
  pull 1 Sources/1
  at merge-1 'echo "GraphQL: Base branch was modified. Review and try the merge again. (mergePullRequest)" >&2; exit 1'
  run 1
  expect "GitHub needs a second try" 0 "1" "check ffmpeg 0 1"
  fresh
  pull 1 Sources/1
  at merged-1 'echo OPEN > "$pull/state"; echo "error: EOF" >&2; exit 1'
  at sleep-1 'echo MERGED > "$WORK/pulls/1/state"'
  run 1
  expect "the answer to the merge got lost" 0 "1" "check ffmpeg 0 1" "#1 merged as"
  fresh
  pull 1 Sources/1
  pull 2 Sources/2
  at merged-1 'echo OPEN > "$pull/state"'
  at sleep-2 'echo MERGED > "$WORK/pulls/1/state"'
  run 1 2
  expect "GitHub shows the merge late" 0 "1 2" "check ffmpeg 0 1 2"
  fresh
  pull 1 Sources/1
  for i in 1 2 3 4 5 6 7 8 9; do at merge-$i 'refuse "a conversation is unresolved"'; done
  run 1
  expect "GitHub refuses" 1 "" "check ffmpeg 0 1" "GitHub refused: X Pull request #1 is not mergeable: a conversation" "1: error GitHub refused"

  fresh
  echo true > "$WORK/strict"
  pull 1 Sources/1
  pull 2 Sources/2
  run 1 2
  expect "the ruleset still wants branches up to date" 1 "1" "check ffmpeg 0 1" \
    "#2 not merged: it is behind main, and GitHub still requires branches to be up to date"

  fresh
  pull 1 Sources/1
  at check-1 'touch "$WORK/offline"'
  run 1
  problems=""
  if [[ $got -eq 0 || -n "$(on_main)" ]]; then problem "exit $got, on main: $(on_main)"; fi
  if ! grep -q "^#1 .*GitHub doesn't answer" "$WORK/output"; then problem "it doesn't say why"; fi
  verdict "without a network nothing is merged"
  rm -f "$WORK/offline"
  run 1
  expect "with a network again, a second call goes on" 0 "1" "check ffmpeg 0 1"
}

# unknown NAME [STATUS] — the last run doesn't know whether #1 was merged.
unknown() {
  local problems=""
  if [[ $got -ne ${2:-1} ]]; then problem "exit $got"; fi
  if grep -q "#1 not merged" "$WORK/output"; then problem "it says that #1 isn't merged"; fi
  if ! grep -q "^#1 nobody knows whether it was merged: look at https://github.com/owner/repo/pull/1.*just check on origin/main" "$WORK/output"; then
    problem "it doesn't say what to look at"
  fi
  if ! grep -q "^#2 not merged" "$WORK/output"; then problem "it doesn't say that #2 isn't merged"; fi
  if [[ "$(paste -sd ';' "$WORK/calls")" != "check ffmpeg 0 1 2" ]]; then problem "it goes on"; fi
  verdict "$1"
}
unanswered() {
  fresh
  pull 1 Sources/1
  pull 2 Sources/2
  at merged-1 'touch "$WORK/offline"; echo "error: EOF" >&2; exit 1'
  run 1 2
  unknown "merged, but the network is gone before GitHub says so"
  fresh
  pull 1 Sources/1
  pull 2 Sources/2
  at merged-1 'touch "$WORK/offline"; echo "error: EOF" >&2; exit 1'
  at sleep-6 'rm "$WORK/offline"'
  run 1 2
  expect "merged, and the network comes back" 0 "1 2" "check ffmpeg 0 1 2" "#1 merged as"
  fresh
  pull 1 Sources/1
  pull 2 Sources/2
  at merge-1 'echo "GraphQL: Something went wrong while executing your query. Please try again" >&2; exit 1'
  run 1 2
  unknown "GitHub gives no clear answer, and never shows a merge"
  check "the success is taken back" test "$(last_status 1 | cut -d ' ' -f 1)" = error
  fresh
  pull 1 Sources/1
  pull 2 Sources/2
  at merge-1 'touch "$WORK/offline"; kill -TERM "$(cat "$WORK/pid")"; exit 1'
  run 1 2
  unknown "stopped while GitHub merges" 143
  fresh
  pull 1 Sources/1
  pull 2 Sources/2
  at merge-1 'echo "GraphQL: Merge already in progress (mergePullRequest)" >&2; exit 1'
  run 1 2
  unknown "GitHub still merges, and never shows it"
  fresh
  pull 1 Sources/1
  pull 2 Sources/2
  at merge-1 'touch "$WORK/offline"; refuse "a conversation is unresolved"'
  run 1 2
  unknown "refused, but then nobody can see whether it stays so"
  fresh
  pull 1 Sources/1
  pull 2 Sources/2
  at merged-1 'echo "GraphQL: Base branch was modified. (mergePullRequest)" >&2; exit 1'
  run 1 2
  expect "merged in spite of a refusal" 0 "1 2" "check ffmpeg 0 1 2" "#1 merged as"

  fresh
  pull 1 Sources/1
  pull 2 Sources/2
  at merge-2 'push_pull 2'
  run 1 2
  expect "the second is refused for good" 1 "1" "check ffmpeg 0 1 2" "#2 not merged: it has new commits" \
    "main now holds #1 without the others it was tested with"
  fresh
  pull 1 Sources/1
  pull 2 Sources/2
  at merged-2 'touch "$WORK/offline"; exit 1'
  run 1 2
  problems=""
  if ! grep -q "^#1 merged as" "$WORK/output" || ! grep -q "^#2 nobody knows.*main holds #1 alone. In either case, run just check" "$WORK/output"; then
    problem "it reports something else"
  fi
  if grep -q "main now holds" "$WORK/output"; then problem "it claims to know what main holds"; fi
  verdict "the second merge gets no answer"
}
# GitHub hangs once the check runs, and then the script gets SIGTERM twice.
hanging() {
  local problems="" i
  fresh
  pull 1 Sources/1
  pull 2 Sources/2
  at check-1 'touch "$WORK/hangs" "$WORK/checking"; exec /bin/sleep 60'
  start 1 2
  for ((i = 0; i < 200; i++)); do if [[ -e "$WORK/checking" ]]; then break; fi; /bin/sleep 0.1; done
  kill -TERM "$(cat "$WORK/pid")"
  /bin/sleep 3
  kill -TERM "$(cat "$WORK/pid")" || problem "it ended too early"
  for ((i = 0; i < 300; i++)); do if ! kill -0 "$(cat "$WORK/pid")" 2>/dev/null; then break; fi; /bin/sleep 0.1; done
  if ((i == 300)); then problem "it still runs after 30 seconds"; kill -9 "$(cat "$WORK/pid")"; fi
  if [[ -e "$WORK/count.sleep" ]]; then problem "it waits before trying again"; fi
  if ! grep -q "^#2 not merged" "$WORK/output"; then problem "a pull request isn't reported"; fi
  verdict "a second SIGTERM ends it, also while GitHub hangs"
}

# --- Stopped, killed, called twice ------------------------------------------

# stopped SIGNAL MOMENT — kills the script at that moment, and calls it again.
stopped() {
  local signal=$1 moment=$2 code problems="" child="" i
  fresh
  pull 1 Sources/1
  pull 2 Sources/2
  echo "$behavior" > "$WORK/pulls/1/labels"
  code="kill -$signal \"\$(cat \"\$WORK/pid\")\""
  # These would run for minutes: SIGTERM must reach them too.
  if [[ $moment == red-1 || $moment == check-1 ]]; then
    code="echo \$\$ > \"\$WORK/child\"; $code; exec /bin/sleep 60"
  fi
  at "$moment" "$code"
  run 1 2
  if [[ $got -lt 128 ]]; then problem "exit $got"; fi
  if [[ -e "$WORK/child" ]]; then child=$(cat "$WORK/child"); fi
  if [[ $signal == TERM ]]; then
    look_for_leftovers
    if [[ -n $child ]] && kill -0 "$child" 2>/dev/null; then problem "the check still runs"; fi
    if ! grep -q "^#1 " "$WORK/output" || ! grep -q "^#2 " "$WORK/output"; then problem "a pull request isn't reported"; fi
  fi
  rm -f "$WORK/on/"*
  # After SIGKILL, a request to merge that is under way keeps the lock until it
  # ends. A check that nobody stopped must not.
  for ((i = 0; i < 100; i++)); do
    run 1 2
    if [[ $got -ne 75 ]]; then break; fi
    /bin/sleep 0.1
  done
  if [[ $got -ne 0 || "$(on_main)" != "1 2" ]]; then problem "second call: exit $got, on main: $(on_main)"; fi
  look_for_leftovers
  if [[ -n $child ]]; then kill "$child" 2>/dev/null || true; fi
  verdict "SIG$signal at $moment, and called again"
}
called_twice() {
  fresh
  pull 1 Sources/1
  pull 2 Sources/2
  at check-1 'touch "$WORK/checking"; while [[ ! -e "$WORK/go" ]]; do /bin/sleep 0.1; done'
  start 1
  first=$(cat "$WORK/pid")
  for ((i = 0; i < 200; i++)); do if [[ -e "$WORK/checking" ]]; then break; fi; /bin/sleep 0.1; done
  second=0
  said=$(bash "$scripts/merge.sh" 2 2>&1) || second=$?
  check "a second call at the same time refuses" test "$second" -eq 75
  check "it says who runs" grep -Eq "process $first.*#1" <<< "$said"
  # slot.sh reads the process and the lock in the same file. All slots are free here.
  env -u CHIDORI_SLOT -u GITHUB_ACTIONS CHIDORI_SLOT_DIR="$WORK/slots" \
    bash "$scripts/slot.sh" --all 60 true 2> "$WORK/benchmark" &
  benchmark=$!
  for ((i = 0; i < 200; i++)); do if [[ -s "$WORK/benchmark" ]] || ! kill -0 "$benchmark" 2>/dev/null; then break; fi; /bin/sleep 0.1; done
  kill "$benchmark" 2>/dev/null || true
  wait "$benchmark" 2>/dev/null || true
  check "a benchmark makes way for the first one" grep -q "lets others go first while a merge" "$WORK/benchmark"
  touch "$WORK/go"
  got=0
  wait "$first" || got=$?
  expect "the first call isn't disturbed" 0 "1" "check ffmpeg 0 1"
  run 2
  expect "afterwards the second one runs" 0 "1 2" "check ffmpeg 0 1 2"
}

# --- Waiting for a build slot -------------------------------------------------

# hold NAME SLOT... — another process has these slots, until let_go NAME.
hold() {
  local slot
  (
    # Below 10, because macOS's bash 3.2 closes higher ones in what it starts.
    for slot in "${@:2}"; do
      exec 6>>"$CHIDORI_SLOT_DIR/$slot"
      if [[ -x /usr/bin/lockf ]]; then /usr/bin/lockf -s -t 0 6; else flock -n 6; fi
      # The next one needs a descriptor of its own.
      case $slot in 1) exec 7>&6 ;; 2) exec 8>&6 ;; esac
    done
    touch "$WORK/holds.$1"
    exec /bin/sleep 600
  ) &
  echo $! > "$WORK/holder.$1"
  while [[ ! -e "$WORK/holds.$1" ]]; do /bin/sleep 0.1; done
}
# With the real slot.sh, in slots of this test's own. The fake sleep takes no time.
# The slot for red-first gets free first, and those for the check SECONDS later.
slots() {
  unset CHIDORI_SLOT GITHUB_ACTIONS
  export CHIDORI_SLOT_DIR="$WORK/slots"
  fresh
  mkdir "$WORK/slots"
  pull 1 Sources/1
  echo "$behavior" > "$WORK/pulls/1/labels"
  hold red 3
  hold check 1 2
  at sleep-3 'kill "$(cat "$WORK/holder.red")" 2>/dev/null || true'
  at "sleep-$1" 'kill "$(cat "$WORK/holder.check")"'
  at check-1 'echo 3 > "$WORK/count.sleep"; cp "$CHIDORI_WAITED" "$WORK/waited"; cp "$WORK/output" "$WORK/before"; bash scripts/slot.sh --two 60 true || exit'
}
waiting() {
  slots 1000
  run 1
  expect "it waits for a slot for more than 15 minutes" 0 "1" "red-first 0 1 against base;check ffmpeg 0 1" "#1 merged"
  check "and says so once a minute" test "$(grep -c '^Waiting for a build slot' "$WORK/output")" -ge 17
  check "also for red-first" grep -q '^Waiting for a build slot' "$WORK/before"
  check "whose wait counts too" test "$(cat "$WORK/waited")" -ge 2
  slots 100
  at view-1 'echo 3590 > "$(echo "$WORK"/merge/run.*)/waited"'
  run 1
  expect "it gives up after an hour, red-first and the check together" 75 "" "red-first 0 1 against base;check ffmpeg 0 1" \
    "No build slot was free for 60 minutes." "1: error just check got no build slot"
  kill "$(cat "$WORK/holder.check")" 2>/dev/null || true
}

# --- Called by git -----------------------------------------------------------

# Git sets GIT_DIR and more for what it calls.
called_by_git() {
  local caller
  for caller in from_hook from_rebase; do
    fresh
    pull 1 scripts/1.sh
    git worktree add --quiet -b linked "$WORK/linked" topic1
    check "it leaves the repository alone when git calls it ($caller)" "$caller" "$WORK/linked" bash "$scripts/merge.sh" 1
    check "and merges ($caller)" test "$(on_main)" = 1
  done
}

# --- The note for just release ------------------------------------------------

# noted — whether the note is for main as it is now.
noted() {
  local tree
  tree=$(git -C "$WORK/origin.git" rev-parse 'main^{tree}')
  diff <(printf '%s\n' "$tree" "26D1" "Build version 27X1" "Swift 6.4" "ffmpeg version 9.1" "ffprobe version 9.1") \
    <(sed 1d "$CHIDORI_MERGE_DIR/passed") &&
    [[ "$(head -n 1 "$CHIDORI_MERGE_DIR/passed")" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}$ ]]
}
# not_noted NAME STATUS MERGED — the last run went like this and left no note.
not_noted() {
  local problems=""
  if [[ $got != "$2" || "$(on_main)" != "$3" ]]; then problem "exit $got, on main: $(on_main)"; fi
  if [[ -e "$CHIDORI_MERGE_DIR/passed" ]]; then problem "a note: $(cat "$CHIDORI_MERGE_DIR/passed")"; fi
  verdict "no note: $1"
}
# two FILE [FILE] — a new start with a pull request for each.
two() {
  fresh
  pull 1 "$1"
  if (($# > 1)); then pull 2 "$2"; fi
}
note() {
  two Sources/1
  run 1
  check "it notes the files that it tested, the tools, and when" noted
  cp "$CHIDORI_MERGE_DIR/passed" "$WORK/before"
  pull 2 docs/2.md
  run 2
  check "a merge of documents leaves the note as it is" cmp "$WORK/before" "$CHIDORI_MERGE_DIR/passed"
  check "which is then for other files than main's" eval '! noted > "$WORK/difference"'

  two Sources/1 scripts/2.sh
  run 1 2
  check "after several, the note is for main with all of them" noted
  two Sources/1 broken
  run 1 2
  check "one is merged and the next fails by itself: the note is for main with the first" noted
  # The tools are those that the check started with.
  two Sources/1
  at check-1 'echo 27X2 > "$WORK/xcode"'
  run 1
  check "a new Xcode during the check isn't the one in the note" noted

  two docs/1.md
  run 1
  not_noted "documents only" 0 "1"
  # The second round runs no check, and the first one's result isn't its own.
  two Sources/1 docs/2.md
  at merged-1 'push_main x'
  run 1 2
  not_noted "documents only, after a check whose merges main interrupted" 0 "1 other: x 2"
  two Sources/1
  echo '➜ Test one() skipped: "The display is asleep"' >> "$WORK/log"
  run 1
  not_noted "a test was skipped" 0 "1"
  two Sources/1
  echo "Build complete!" > "$WORK/log"
  run 1
  not_noted "nobody knows whether a test was skipped" 0 "1"
  two broken
  run 1
  not_noted "the check failed" 1 ""
  # A release still runs all tests then.
  fresh
  mkdir -p Tests/ChidoriAppTests/{Undo,Loupe,Browser,Filter,Ratings}
  for area in Undo Loupe Browser Filter Ratings; do echo "@Test" > "Tests/ChidoriAppTests/$area/Tests.swift"; done
  git add Tests
  git commit --quiet -m "with tests"
  git push --quiet origin main
  pull 1 Sources/ChidoriApp/Undo/A.swift
  run 1
  check "one area of the app: only the affected tests ran" grep -q "just check-affected passed with Xcode 27X1, 0 tests skipped" "$WORK/statuses"
  not_noted "only the affected tests ran" 0 "with tests 1"
  two Sources/1
  at check-1 'push_pull 1'
  run 1
  not_noted "the check passed, but nothing was merged" 1 ""
  two Sources/1
  at merge-1 'push_main x'
  run 1
  not_noted "main isn't what was tested" 1 "other: x 1"
  two Sources/1 Sources/2
  at merge-2 'push_pull 2'
  run 1 2
  not_noted "main lacks one that was tested with it" 1 "1"
  two Sources/1 Sources/2
  at merged-1 'kill -KILL "$(cat "$WORK/pid")"'
  run 1 2
  not_noted "killed between two merges" 137 "1"
  two Sources/1
  at merged-1 'kill -TERM "$(cat "$WORK/pid")"'
  run 1
  not_noted "stopped before main was compared" 143 "1"
}

# --- Run --------------------------------------------------------------------

for signal in TERM KILL; do
  for moment in view-1 post-1 posted-1 posted-2 red-1 check-1 checks-4 posted-3 merge-1 merged-1 posted-4 merge-2 merged-2; do
    in_background "$signal-$moment" stopped "$signal" "$moment"
  done
  wait
done
for group in together before left_out other_checks fast_lane review_comments nightly skipped note changes hesitation unanswered hanging called_twice waiting called_by_git; do
  in_background "$group" "$group"
done
wait
failures=0
for result in "$work"/*.result; do
  sed '$ { /^end of /d; }' "$result"
  failures=$((failures + $(grep -c "^FAILED" "$result" || true)))
  if [[ "$(tail -n 1 "$result")" != "end of "* ]]; then
    echo "FAILED: $(basename "$result" .result) stopped in the middle"
    failures=$((failures + 1))
  fi
done
if ((failures > 0)); then
  echo "$failures merge test(s) failed" >&2
  exit 1
fi
