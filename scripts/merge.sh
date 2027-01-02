#!/usr/bin/env bash
# Merge up to three finished pull requests after testing them together once
# (docs/CI.md). One is the usual case, and works the same.
#
# Usage: scripts/merge.sh PR [PR [PR]]
#
# It puts them on top of main in a temporary worktree, each squashed to one
# commit as GitHub will do it, checks the result, and merges them in that order.
# Whatever changes meanwhile, on GitHub or in main, means testing again or not
# merging. It changes nobody's branch. Tests: scripts/tests/merge.test.sh
set -euo pipefail
# shellcheck source=scripts/checks.sh
. "$(dirname "$0")/checks.sh"

todo=" "
for pr in "$@"; do
  # Numbers also index the arrays below, where 08 would be an octal number.
  if [[ ! $pr =~ ^[1-9][0-9]*$ || $todo == *" $pr "* ]]; then todo=" "; break; fi
  todo="$todo$pr "
done
if [[ $todo == " " ]] || (($# > 3)); then
  echo "usage: $0 PR [PR [PR]]" >&2
  exit 2
fi

# One at a time: two would test on top of a main that the other one changes. As
# in slot.sh, the lock belongs to the open file and ends with this process. A
# second call refuses instead of waiting: the first may need over an hour, and agents'
# tools give up earlier. It tries for two seconds, because a benchmark that waits looks at
# this lock for a moment (slot.sh).
work=$merge_dir
mkdir -p "$work"
exec 9>>"$work/lock"
if [[ -x /usr/bin/lockf ]]; then lock=(/usr/bin/lockf -s -t 2 9); else lock=(flock -w 2 9); fi
if ! "${lock[@]}"; then
  echo "Another just merge runs: $(cat "$work/lock"). Call again when it is done." >&2
  exit 75
fi
echo "process $$, since $(date +%H:%M), with$(printf ' #%s' "$@")" > "$work/lock"
# "9>&-" closes it for what can outlive this script and would keep the lock: the
# checks, if this is killed, and git's cleaning up in the background after a fetch.

# By number of the pull request: the head that is tested, its squashed commit on
# top of the others, its labels, whether red-first passed, the last status posted
# on the head, and how it ended.
heads=() steps=() needs=() red=() posted=() outcome=()
together=yes  # "no" once they are tested one at a time
restarted=no
failed=0
untested=""   # merged, but the main it left was never tested by itself
asked=""      # GitHub was asked to merge this one, and nobody knows the outcome
ending="just merge stopped early; call it again"
recheck="run just check on origin/main in a new worktree"
hurry=""      # set by a second signal: don't ask GitHub any more
child=""
logs=0
repo=""
nightly=""    # how the last CI run on main ended

say() { echo "just merge: $*"; }
# die STATUS REASON — ends the run; finish() tells the pull requests that are left.
die() { ending=$2; say "$2"; exit "$1"; }
# bash handles a signal only after the command in the foreground, so nothing that
# waits for a server may take forever. Without --foreground, Ctrl-C wouldn't reach
# the command.
limited() { timeout --foreground -s KILL "$@"; }
# Never redirect a call of these functions, only a subshell: a redirection would
# also hold for what a signal runs meanwhile, and swallow the last lines.
gh() { [[ -z $hurry ]] && limited 20 gh "$@"; }
# fetch REF NAME — as refs/just-merge/NAME.
fetch() { (limited 120 git fetch --quiet --refmap= origin "+$1:refs/just-merge/$2") 9>&-; }
# attempt TIMES COMMAND... — for GitHub, which can be slow to notice things.
attempt() {
  local i
  for ((i = 1; ; i++)); do
    if "${@:2}"; then return 0; fi
    if ((i >= $1)) || [[ -n $hurry ]]; then return 1; fi
    sleep 5
  done
}

# In the background, because bash handles a signal only once a command in the
# foreground has ended. The output would bury the steps, so it goes to a file.
run_in() {
  local status=0
  logs=$((logs + 1))
  (exec 9>&-; cd "$1" && exec "${@:2}") > "$work/log.$logs" 2>&1 &
  child=$!
  wait "$child" || status=$?
  child=""
  if ((status != 0)); then
    say "failed with status $status; the log is $work/log.$logs"
    grep -E '✘|error:|FAILED|No build slot|Stopped after|Failed before that|Still running|First commit|SC[0-9]+' "$work/log.$logs" | tail -n 20 || true
  fi
  return "$status"
}
# just and slot.sh pass the signal on to everything they started.
interrupted() {
  trap 'hurry=yes' TERM INT HUP
  if [[ -n $child ]]; then kill "$child" 2>/dev/null || true; wait "$child" || true; fi
  exit "$1"
}

# Also removes what a killed run left behind. The logs stay until the next run.
clean() {
  local path ref
  for path in "$work"/run.*/tree.*; do git worktree remove --force "$path" >/dev/null 2>&1 || true; done
  rm -rf "$work"/run.*
  for ref in $(git for-each-ref --format='%(refname)' refs/just-merge); do git update-ref -d "$ref" || true; done
}
finish() {
  local code=$? pr unsure
  set +e
  trap 'hurry=yes' TERM INT HUP
  # With one merged before it, main was never tested as it is, whatever happened to this.
  unsure="If it was"
  if [[ -n $untested ]]; then unsure="If it wasn't, main holds$untested alone. In either case"; fi
  for pr in $todo; do
    if look "$pr" && [[ $state == MERGED ]]; then
      leave_out "$pr" error "merged as ${merged:0:7}, but nobody compared main with what was tested: $recheck"
    elif [[ $pr == "$asked" ]]; then
      mark "$pr" error "nobody knows whether it was merged"
      settle "$pr" "nobody knows whether it was merged: look at https://github.com/$repo/pull/$pr. $unsure, $recheck"
    else
      leave_out "$pr" error "$ending"
    fi
  done
  clean
  if [[ -n $untested && -z $asked ]]; then
    failed=1
    say "main now holds$untested without the others it was tested with: $recheck, and tell the maintainer if it fails."
  fi
  # Again, because few read the first lines after a long run.
  if [[ $nightly == WARNING* ]]; then say "$nightly"; fi
  for pr in "$@"; do echo "#$pr ${outcome[$pr]}"; done
  if ((code == 0)); then code=$failed; fi
  exit "$code"
}

# post COMMIT STATE DESCRIPTION — sets the commit's required status.
post() {
  gh api --silent --method POST "repos/$repo/statuses/$1" -f "state=$2" -f "context=Merge check" -f "description=$3"
}
# mark PR STATE DESCRIPTION — GitHub refuses descriptions over 140 characters. A longer
# one is cut between two of its parts, or else between two words: half of "red-first
# passed" would read like a failure.
mark() {
  local text=$3
  if ((${#text} > 140)); then
    text=${text:0:137}
    if [[ $text == *"; "* ]]; then text="${text%; *}; ..."; else text="${text% *} ..."; fi
  fi
  posted[$1]=$2
  attempt 3 post "${heads[$1]}" "$2" "$text" || { say "could not post \"$2\" on #$1"; return 1; }
}
settle() { outcome[$1]=$2; todo=${todo/ $1 / }; say "#$1 $2"; }
# leave_out PR STATE REASON — somebody may also have merged it meanwhile.
leave_out() {
  local text="not merged: $3"
  if [[ $3 == "merged "* ]]; then text=$3; else failed=1; fi
  # A success that led to the merge stays.
  if [[ -n ${posted[$1]:-} && "$text ${posted[$1]}" != "merged "*" success" ]]; then mark "$1" "$2" "$3" || true; fi
  settle "$1" "$text"
}

fetch_main() { fetch refs/heads/main main && now=$(git rev-parse refs/just-merge/main); }
# Takes main as it is now, and stops if this script isn't the one there: a branch
# that changes the rules, or lacks a change to them, must not decide what is merged.
start_from_main() {
  local script
  attempt 3 fetch_main || die 1 "can't fetch main"
  main=$now
  for script in merge.sh checks.sh slot.sh; do
    git show "$main:scripts/$script" | cmp -s - "${slot%/*}/$script" ||
      die 1 "scripts/$script here isn't main's. In the main checkout: git fetch origin && git worktree add --detach worktrees/main origin/main, or, if that worktree exists, git -C worktrees/main switch --detach origin/main; call it again there"
  done
  copy_from "$main" changed-paths.sh red-first.sh check-pr-title.sh nightly-result.sh critical-file.sh critical-paths.txt || die 1 "can't read main's scripts"
}
# A run that was killed right before a merge leaves a success behind, with which
# GitHub would merge without this script. Nothing else runs now, so none is valid.
take_back() {
  local left sha
  left=$(gh pr list --repo "$repo" --limit 300 --json headRefOid,statusCheckRollup --jq '
    .[] | select(any(.statusCheckRollup[]?; .context == "Merge check" and .state == "SUCCESS")).headRefOid') || return 1
  for sha in $left; do
    attempt 3 post "$sha" error "left by an earlier run; only just merge may merge it" || return 1
  done
}
look() {
  local answer
  state=""  # stays empty without an answer
  answer=$(gh pr view "$1" --repo "$repo" --json state,headRefOid,baseRefName,isDraft,labels,mergeCommit,title,body --jq \
    '.state, .headRefOid, .baseRefName, .isDraft, "," + ([.labels[].name] | join(",")) + ",",
     (.mergeCommit.oid // ""), .title, .body') || return 1
  {
    read -r state; read -r head; read -r base; read -r draft; read -r labels; read -r merged; read -r title
    # The checklist is for the pull request, not for the history.
    body=$(awk '{ sub(/\r$/, "") } /^## Checks[[:space:]]*$/ { exit } { print }')
  } <<< "$answer"
}
# take PR — the head it has now is the one to test, and the only one to merge.
take() {
  look "$1" || return 1
  heads[$1]=$head
  if [[ $state != OPEN ]]; then return 0; fi
  fetch "refs/pull/$1/head" "$1" && [[ "$(git rev-parse "refs/just-merge/$1")" == "$head" ]]
}
# comments PR — sets `unresolved` to "none", or to why the review comments stand in
# the way. Of what GitHub returns, only a file's name is used, without control characters.
comments() {
  unresolved=$(gh api graphql -f "owner=${repo%/*}" -f "name=${repo#*/}" -F "number=$1" -f 'query=
    query($owner: String!, $name: String!, $number: Int!) { repository(owner: $owner, name: $name) {
      pullRequest(number: $number) { reviewThreads(first: 100) { nodes { isResolved path } pageInfo { hasNextPage } } } } }' --jq '
    .data.repository.pullRequest.reviewThreads
    | (.nodes | map(select(.isResolved != true))) as $open
    | if $open != [] then "it has an unresolved review comment in " + ($open[0].path | gsub("\\p{C}"; "?"))
      elif .pageInfo.hasNextPage == false then "none"
      else "it has more than 100 review threads, too many to tell whether all are resolved" end') && [[ -n $unresolved ]]
}
# checks PR — sets `others` to how the other checks of its newest commit went:
# "green", "failed: NAMES" or "running: NAMES". gh lists the newest run of each
# check, whether a check run or a commit status. A canceled one without a newer
# run has failed: nothing says that it passed, and GitHub also cancels a job that
# ran out of time. The title's check counts as running until it has passed,
# because GitHub requires it: right after a push it isn't listed yet.
checks() {
  # "Local check" is what the required status was called before (#662).
  # CodeRabbit can stay "queued" for good, and decides nothing. Its open comments count below.
  if ! others=$(gh pr checks "$1" --repo "$repo" --json name,bucket --jq '
    map(select(.name != "Merge check" and .name != "Local check" and .name != "CodeRabbit"))
    | (map(select(.bucket == "fail" or .bucket == "cancel").name) | join(", ")) as $red
    | (map(select(.bucket != "pass" and .bucket != "skipping").name) | join(", ")) as $running
    | if $red != "" then "failed: " + $red
      elif $running != "" then "running: " + $running
      elif any(.[]; .name == "Pull request title" and .bucket == "pass") then "green"
      else "running: Pull request title" end' 2>"$tmp/checks.err"); then
    # Without any check at all, gh fails too.
    grep -q "no checks reported on" "$tmp/checks.err" || return 1
    others="running: Pull request title"
  fi
  [[ -n $others ]]
}
# right_lane PR LABELS — whether one with the label fast-lane changes no critical file
# (decision 0029). Otherwise `why` names the first, without control characters. It looks
# at the squashed commit, because git also puts a change into a file that main has moved.
# The one before it can have moved that file and its line in the list, so the list that
# the commit lands on counts as well as main's. The pull request's own never does.
right_lane() {
  local file list
  if [[ $2 != *,fast-lane,* ]]; then return 0; fi
  why="nobody can tell whether it changes a critical file"
  git show "${steps[$1]}^:scripts/critical-paths.txt" > "$tmp/critical-before.txt" || return 1
  for list in critical-paths.txt critical-before.txt; do
    file=$(bash "$tmp/critical-file.sh" "${steps[$1]}^" "${steps[$1]}" "$tmp/$list") || return 1
    if [[ -n $file ]]; then
      why="it has the label fast-lane, but $(tr -d '[:cntrl:]' <<< "$file") is critical: take the label off and give it the full review"
      return 1
    fi
  done
}
# ready PR — whether it could be merged, apart from the check and from other checks
# that still run. Otherwise `why` says why not. The title is judged here too,
# because its check may not have seen the last change yet.
ready() {
  if ! attempt 3 look "$1"; then why="GitHub doesn't answer"; return 1; fi
  if [[ $state == MERGED ]]; then why="merged already, as ${merged:0:7}"
  elif [[ $state != OPEN ]]; then why="it is closed"
  elif [[ $head != "${heads[$1]}" ]]; then why="it has new commits since the start; call again"
  elif [[ $base != main ]]; then why="its base is $base, not main"
  elif [[ $draft != false ]]; then why="it is a draft"
  elif ! bash "$tmp/check-pr-title.sh" "$title" 2>/dev/null; then why="its title isn't a Conventional Commit"
  elif ! attempt 3 checks "$1"; then why="GitHub doesn't say how its checks went"
  elif [[ $others == "failed: "* ]]; then why="these checks failed: ${others#failed: }"
  elif ! attempt 3 comments "$1"; then why="GitHub doesn't say whether it has an unresolved review comment"
  elif [[ $unresolved != none ]]; then why=$unresolved
  else return 0; fi
  return 1
}
# may_merge PR — the same right before merging, when everything must be done.
may_merge() {
  local i
  for ((i = 0; i < 60; i++)); do
    ready "$1" || return 1
    if [[ $labels == *,behavior,* && -z ${red[$1]:-} ]]; then
      why="it got the behavior label during the check; call again"
      return 1
    fi
    right_lane "$1" "$labels" || return 1
    if [[ $others == green ]]; then return 0; fi
    sleep 5
  done
  why="these checks still aren't done after 5 minutes: ${others#running: }; call again once they are"
  return 1
}

# squash PR ONTO — makes the commit that GitHub will make, without a checkout.
squash() {
  local tree files
  why="git can't squash it"
  if tree=$(git merge-tree --write-tree --name-only --no-messages "$2" "${heads[$1]}"); then
    steps[$1]=$(git commit-tree "$tree" -p "$2" -m "#$1")
    return
  fi
  files=$(sed 1d <<< "$tree" | paste -sd ' ' -)
  why="conflicts with main or an earlier one in ${files:-unknown files}"
  return 1
}
# with_checkout COMMIT CHECK ARGUMENT... — runs one of checks.sh's checks in a new
# worktree without build products.
with_checkout() {
  local tree status=0
  tree=$(mktemp -d "$tmp/tree.XXXXXX")
  git worktree add --quiet --detach "$tree" "$1" || die 1 "can't create a worktree"
  "$2" "$tree" "${@:3}" || status=$?
  git worktree remove --force "$tree" >/dev/null 2>&1 || true
  return "$status"
}

landed() {
  look "$1" && [[ $state == MERGED && -n $merged ]] && fetch_main && git merge-base --is-ancestor "$merged" "$now"
}
# refused OUTPUT — whether GitHub clearly said no. After a lost connection, a time
# limit or GitHub's own "Something went wrong", it may have merged all the same.
refused() {
  [[ $1 != *"already in progress"* && ($1 == *" is not mergeable: "* || $1 == *"GraphQL: "*"(mergePullRequest)"*) ]]
}
# merge PR DESCRIPTION — returns 1 if it was left out, and 2 if main moved.
merge() {
  local try said=""
  for ((try = 0; ; try++)); do
    if ! may_merge "$1"; then
      # Merged in spite of the refusal, or nobody can see it: look again below.
      if ((try > 0)) && [[ -z $state || $state == MERGED ]]; then
        asked=$1
        break
      fi
      leave_out "$1" error "$why"
      return 1
    fi
    attempt 3 fetch_main || die 1 "can't fetch main"
    if [[ $now != "$main" ]]; then return 2; fi
    if ((try == 5)); then
      leave_out "$1" error "GitHub refused: $(grep -v '^hint' <<< "$said" | head -n 1)"
      return 1
    fi
    if ((try == 0)); then mark "$1" success "$2" || die 1 "GitHub doesn't take the result"; fi
    asked=$1
    if said=$(gh pr merge "$1" --repo "$repo" --squash --match-head-commit "${heads[$1]}" \
      --subject "$title (#$1)" --body "$body" 2>&1); then break; fi
    if ! refused "$said"; then break; fi
    asked=""
    # Right after a status or another merge, GitHub may not be ready yet.
    sleep 5
  done
  attempt 24 landed "$1" || die 1 "GitHub doesn't say whether #$1 was merged"
  settle "$1" "merged as ${merged:0:7}"
  asked=""
  if [[ "$(git rev-parse "${steps[$1]}^{tree}")" != "$(git rev-parse "$merged^{tree}")" ]]; then
    git diff --stat "${steps[$1]}" "$merged"
    die 1 "STOP: main with #$1 isn't what was tested: $recheck and tell the maintainer"
  fi
  main=$merged
}

# others_than PR LIST — the other pull requests, as " #1 #2".
others_than() {
  local pr
  for pr in $2; do if [[ $pr != "$1" ]]; then printf ' #%s' "$pr"; fi; done
}

# One round: test what is left on top of main, all or the first, and merge it.
# Returns early when that changed what has to be tested; the next round does it.
round() {
  local pr batch="" top status dropped="" with passed from used
  start_from_main
  for pr in $todo; do
    if ! ready "$pr"; then
      leave_out "$pr" error "$why"
    elif [[ $strict == true ]] && ! git merge-base --is-ancestor "$main" "${heads[$pr]}"; then
      leave_out "$pr" error "it is behind main, and GitHub still requires branches to be up to date: merge main into it, push, call again"
    else
      needs[$pr]=$labels
      # Replaces an earlier result, so that a killed run leaves no success behind.
      if [[ -z ${posted[$pr]:-} ]]; then mark "$pr" pending "just merge runs on the maintainer's Mac" || die 1 "can't post on GitHub"; fi
    fi
  done

  top=$main
  for pr in $todo; do
    if [[ $together == no && -n $batch ]]; then break; fi
    if squash "$pr" "$top" && right_lane "$pr" "${needs[$pr]}"; then batch="$batch $pr"; top=${steps[$pr]}; else leave_out "$pr" error "$why"; fi
  done
  if [[ -z $batch ]]; then return 0; fi
  say "testing$(others_than "" "$batch") on main ${main:0:7}"
  for pr in $batch; do
    if [[ ${posted[$pr]} != pending ]]; then mark "$pr" pending "just merge tests it again" || die 1 "can't post on GitHub"; fi
  done

  # Each branch by itself. The result stays true when main moves on, because the
  # branch and the commit it started from stay the same.
  for pr in $batch; do
    if [[ ${needs[$pr]} != *,behavior,* || -n ${red[$pr]:-} ]]; then continue; fi
    status=0
    say "red-first for #$pr"
    with_checkout "${heads[$pr]}" red_first "$main" || status=$?
    case $status in
      0) red[$pr]=passed ;;
      1) leave_out "$pr" failure "$result"; dropped=yes ;;
      *) die "$status" "$result" ;;
    esac
  done
  if [[ -n $dropped ]]; then return 0; fi

  # Before the check: if one is updated meanwhile, the note doesn't fit the new one.
  used=$(tools) || true
  status=0
  with_checkout "$top" check_commit "$top" "$main" || status=$?
  if ((status > 1)); then die "$status" "$result"; fi
  if ((status == 1)); then
    if [[ $batch != " "*" "* ]]; then leave_out "${batch# }" failure "$result on main ${main:0:7}"; return 0; fi
    together=no
    say "$result; testing them one at a time"
    for pr in $batch; do
      mark "$pr" error "$result together with$(others_than "$pr" "$batch"); not tested by itself yet" || true
    done
    return 0
  fi
  passed=$result
  say "$result"

  # All of them before the first merge: only the last step was tested.
  for pr in $batch; do
    if ! may_merge "$pr"; then leave_out "$pr" error "$why"; dropped=yes; fi
  done
  if [[ -n $dropped ]]; then return 0; fi
  from=${main:0:7}
  for pr in $batch; do
    with=$(others_than "$pr" "$batch")
    status=0
    merge "$pr" "tested ${with:+with$with }on main $from: $passed${red[$pr]:+; red-first passed}" || status=$?
    if ((status == 2)); then
      if [[ $restarted == yes ]]; then die 1 "main moved twice; tell the maintainer instead of trying on"; fi
      restarted=yes
      say "main moved; starting again"
    fi
    if ((status != 0)); then return 0; fi
    untested="$untested #$pr"
  done
  untested=""
  # Every merge() has compared main with what was tested, so release.sh needn't test
  # it again. Moved into place, so that a killed run leaves no half of a note.
  if [[ -n $complete ]]; then
    { printf '%s\n' "$complete" "$(git rev-parse "$main^{tree}")" "$used" > "$tmp/passed" && mv -f "$tmp/passed" "$note"; } ||
      say "can't write $note, so the next release runs just check"
  fi
}

merge_all() {
  local pr
  tmp=$(mktemp -d "$work/run.XXXXXX")
  trap 'finish '"$*" EXIT
  trap 'interrupted 143' TERM HUP
  trap 'interrupted 130' INT
  repo=$(gh repo view "$(git remote get-url origin)" --json nameWithOwner --jq .nameWithOwner) || die 1 "GitHub doesn't answer"
  start_from_main
  # It never refuses because of this: what fixes main has to be merged too.
  nightly=$(bash "$tmp/nightly-result.sh" "$repo" 9>&-) || nightly="WARNING: can't tell how the last nightly CI run ended"
  say "$nightly"
  attempt 3 take_back || die 1 "can't take back what an earlier run left on GitHub"
  # While the ruleset wants branches up to date, only one can be merged per check,
  # and testing several would leave a main that was never tested.
  strict=$(gh api "repos/$repo/rules/branches/main" --jq 'any(.[]; .type == "required_status_checks" and .parameters.strict_required_status_checks_policy)') ||
    die 1 "can't read the rules for main"
  if [[ $strict == true ]]; then together=no; fi
  for pr in $todo; do
    attempt 6 take "$pr" || die 1 "Can't read #$pr and its commit from GitHub"
  done
  while [[ $todo != " " ]]; do round; done
}

rm -f "$work"/log.*
merge_all "$@"
