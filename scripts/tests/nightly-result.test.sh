#!/usr/bin/env bash
# Tests for scripts/nightly-result.sh with a fake GitHub: `gh` answers from
# files, through the script's own jq filters, and keeps the issues in one.
# Usage: scripts/tests/nightly-result.test.sh
set -euo pipefail
# shellcheck source=scripts/tests/git-environment.sh
. "$(dirname "$0")/git-environment.sh"

script="$(cd "$(dirname "$0")/.." && pwd)/nightly-result.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export WORK="$work"
failures=0

mkdir "$work/bin"
# $WORK/runs holds one run per line: ID STATUS CONCLUSION AGE_IN_SECONDS, the
# newest first. "again CONCLUSION AGE" at the end says how the attempt before ended.
# GitHub's list is behind for a while: a run with "late" at the end is only found by
# its number, and with "stale" instead of "again" the list still has that attempt.
cat > "$work/bin/gh" <<'SH'
#!/usr/bin/env bash
echo "$*" >> "$WORK/calls"
if [[ -e "$WORK/fails" && "$*" == *"$(cat "$WORK/fails")"* ]]; then echo "HTTP 502" >&2; exit 1; fi
command="$1 $2" number=${3:-} filter="" title="" text=""
while (($# > 0)); do
  case $1 in
    --jq) filter=$2 ;;
    --title) title=$2 ;;
    --body | --comment) text=$2 ;;
  esac
  shift
done
runs() {
  jq -R 'def ago: now - tonumber | floor | todate;
    split(" ") | {id: (.[0] | tonumber), status: .[1], conclusion: (if .[2] == "-" then null else .[2] end),
    updated_at: (.[3] | ago), run_attempt: (if .[5] then 2 else 1 end), note: .[4],
    before: (if .[5] then {status: "completed", conclusion: .[5], updated_at: (.[6] | ago), run_attempt: 1} else null end),
    head_sha: "abcdef0123456789", html_url: "https://github.com/owner/repo/actions/runs/\(.[0])"}' "$WORK/runs" | jq -s .
}
change() { jq "${@:2}" "$1" "$WORK/issues" > "$WORK/new" && mv "$WORK/new" "$WORK/issues"; }
case "$command" in
  "api repos/owner/repo/actions/workflows/ci.yml/runs?branch=main&per_page=30")
    runs | jq '{workflow_runs: map(select(.note != "late") | if .note == "stale" then . + .before else . end)}' | jq -r "$filter" ;;
  "api repos/owner/repo/actions/runs/"*/attempts/1)
    number=${command%/attempts/1}
    runs | jq --arg id "${number##*/}" '.[] | select(.id == ($id | tonumber)) | . + .before' | jq -r "$filter" ;;
  "api repos/owner/repo/actions/runs/"*)
    runs | jq --arg id "${command##*/}" '.[] | select(.id == ($id | tonumber))' | jq -r "$filter" ;;
  "api repos/owner/repo/issues?state=open&creator=github-actions%5Bbot%5D&per_page=100")
    jq 'map(select(.state == "open"))' "$WORK/issues" | jq -r "$filter" ;;
  "issue create")
    change '. + [{number: (length + 1), state: "open", title: $title, texts: [$text]}]' --arg title "$title" --arg text "$text" ;;
  "issue comment")
    change 'map(if .number == $n then .texts += [$text] else . end)' --argjson n "$number" --arg text "$text" ;;
  "issue close")
    change 'map(if .number == $n then .texts += [$text] | .state = "closed" else . end)' --argjson n "$number" --arg text "$text" ;;
  *) echo "unexpected: gh $command" >&2; exit 1 ;;
esac
SH
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH"

# fresh RUN... — a GitHub with these runs, and one issue that isn't ours.
fresh() {
  printf '%s\n' "$@" > "$work/runs"
  echo '[{"number": 1, "state": "open", "title": "Something else", "texts": []}]' > "$work/issues"
  rm -f "$work/fails"
}
# run [RUN_ID] — sets $got and writes $work/output.
run() {
  : > "$work/calls"
  got=0
  bash "$script" owner/repo "$@" > "$work/output" 2>&1 || got=$?
}
# expect NAME STATUS ISSUES [TEXT]... — ISSUES is the state of each issue but the
# first, with the number of its texts. A TEXT must be in the output.
expect() {
  local name=$1 status=$2 want=$3 text issues problems=""
  shift 3
  issues=$(jq -r '.[1:] | map("\(.state) \(.texts | length)") | join(", ")' "$work/issues")
  if [[ $got != "$status" ]]; then problems="exit $got, not $status. "; fi
  if [[ $issues != "$want" ]]; then problems="${problems}issues: $issues. "; fi
  if [[ "$(jq -c '.[0]' "$work/issues")" != *'"state":"open"'*'"texts":[]'* ]]; then problems="${problems}another issue was changed. "; fi
  for text in "$@"; do
    if ! grep -Fq -- "$text" "$work/output"; then problems="${problems}the output lacks: $text. "; fi
  done
  if [[ -z $problems ]]; then echo "ok: $name"; else
    printf 'FAILED: %s: %s\n--- output\n%s\n---\n' "$name" "$problems" "$(cat "$work/output")"
    failures=$((failures + 1))
  fi
}
lacks() {
  if grep -Fq -- "$2" "$work/output"; then echo "FAILED: $1"; failures=$((failures + 1)); else echo "ok: $1"; fi
}

# --- The workflow reports ---------------------------------------------------

fresh "10 completed success 60"
run 10
expect "a run that passes, without an issue, changes nothing" 0 ""
for conclusion in failure cancelled timed_out startup_failure; do
  fresh "11 completed $conclusion 60" "10 completed success 90000"
  run 11
  expect "a run that ends with $conclusion opens an issue" 0 "open 1"
done
if jq -e '.[1].texts[0] | contains("https://github.com/owner/repo/actions/runs/11") and contains("startup_failure") and contains("abcdef0")' "$work/issues" >/dev/null; then
  echo "ok: the issue names the run, how it ended and the commit"
else
  echo "FAILED: the issue says: $(jq -r '.[1].texts[0]' "$work/issues")"
  failures=$((failures + 1))
fi
printf '%s\n' "12 completed failure 60" "11 completed failure 90000" > "$work/runs"
run 12
expect "the next one that fails adds to it" 0 "open 2"
printf '%s\n' "13 completed success 60" "12 completed failure 90000" > "$work/runs"
run 13
expect "the next one that passes closes it" 0 "closed 3"
printf '%s\n' "14 completed failure 60" "13 completed success 90000" > "$work/runs"
run 14
expect "a later failure opens a new one" 0 "closed 3, open 1"

fresh "11 completed failure 60 late" "10 completed success 90000"
run 11
expect "a run that GitHub doesn't list yet" 0 "open 1"
fresh "12 completed success 60" "11 completed failure 90"
run 11
expect "a newer run that passed counts, not the one that is reported late" 0 ""
for note in again stale; do
  fresh "11 in_progress - 60 $note failure 120" "10 completed success 90000"
  run 11
  expect "a run that was started again is left to its next end ($note)" 0 "" "running again"
done
fresh "12 completed cancelled 600" "11 completed success 60" "10 completed failure 90000"
run 10
run 11
expect "a run that passes counts, not a newer one that was canceled before" 0 ""
fresh "12 completed cancelled 60" "11 completed success 600"
run 12
expect "a run that is canceled after an older one passed counts" 0 "open 1"
two_issues() {
  change='. + [{number: 2, state: "open", title: $title, texts: []}, {number: 3, state: "open", title: $title, texts: []}]'
  jq --arg title "The nightly CI run on main failed" "$change" "$work/issues" > "$work/two"
  mv "$work/two" "$work/issues"
}
fresh "11 completed failure 60"
two_issues
run 11
expect "with two open issues, a failure is added to one" 0 "open 1, open 0"
echo "12 completed success 60" > "$work/runs"
run 12
expect "with two open issues, a run that passes closes both" 0 "closed 2, closed 1"
fresh "11 completed failure 60"
for part in actions/workflows "issues?" "issue create"; do
  echo "$part" > "$work/fails"
  run 11
  expect "the report fails when GitHub refuses: $part" 1 ""
done

# --- just merge asks --------------------------------------------------------

fresh "10 completed success 10900"
run
expect "it says that the last run passed, and when" 0 "" "The last CI run on main passed 3 hours ago"
lacks "that is no warning" WARNING
fresh "11 completed cancelled 10900" "10 completed success 90000"
run 11
run
expect "it warns of a canceled run and names the issue" 0 "open 1" \
  "WARNING: the last CI run on main ended with cancelled 3 hours ago" "actions/runs/11" "issue #2"
lacks "the report works" nightly-result.yml
fresh "11 completed failure 10900"
run
expect "it only reads" 0 "" "WARNING" "ended with failure"
expect "a failure that nobody reported" 0 "" "There is no open issue" "actions/workflows/nightly-result.yml"
fresh "11 completed failure 120"
run
expect "right after the run ended" 0 "" "WARNING: the last CI run on main ended with failure 2 minutes ago" "Fixing main comes first"
lacks "the report may still come" "There is no open issue"
fresh "11 completed failure 10900"
run 11
echo "12 completed success 10900" > "$work/runs"
run
expect "an issue that nobody closed" 0 "open 1" "WARNING" "passed 3 hours ago" "Issue #2 is still open" "actions/workflows/nightly-result.yml"
fresh "12 completed cancelled 14000" "11 completed success 10900"
run
expect "a canceled run doesn't hide one that passed after it" 0 "" "The last CI run on main passed 3 hours ago"
lacks "that is no warning either" WARNING

fresh "11 completed failure 10900" "10 completed success 90000"
run 11
echo "11 in_progress - 60 again failure 10900" > "$work/runs"
run
expect "while a failed run is repeated, it says so and how the last attempt ended" 0 "open 1" \
  "WARNING: the last CI run on main ended with failure 3 hours ago and is running again" "actions/runs/11" "issue #2"
lacks "the report did its work" nightly-result.yml
fresh "11 queued - 60 again failure 10900" "10 completed success 90000"
run
expect "the report leaves out a run that is repeated" 0 "" "WARNING" "ended with failure 3 hours ago and is running again"
lacks "so nothing is wrong without an issue" nightly-result.yml
fresh "11 completed failure 90000"
run 11
echo "12 in_progress - 60 again success 10900" > "$work/runs"
run
expect "while a run that passed is repeated" 0 "open 1" "The last CI run on main passed 3 hours ago and is running again"
lacks "the issue is left to its next end" nightly-result.yml
fresh "12 in_progress - 60 again cancelled 14000" "11 completed success 10900"
run
expect "a run that passed after the last attempt of a repeated one counts" 0 "" "The last CI run on main passed 3 hours ago"
fresh "12 in_progress - 60" "11 completed failure 10900"
run
expect "a run that runs for the first time doesn't count yet" 0 "" "WARNING" "ended with failure 3 hours ago: "
fresh "11 in_progress - 60 again failure 10900" "10 completed success 90000"
echo "attempts/1" > "$work/fails"
run
expect "GitHub doesn't say how the last attempt ended" 1 ""

fresh "10 completed success 260000"
run
expect "a night without a run" 0 "" "WARNING" "passed 3 days ago" "No newer run"
fresh "10 in_progress - 60"
run
expect "no run at all" 0 "" "WARNING: no CI run on main has ended"
echo "actions/workflows" > "$work/fails"
run
expect "GitHub doesn't answer" 1 ""

for arguments in "" "repo" "owner/repo x" "owner/repo 1 2"; do
  got=0
  # shellcheck disable=SC2086
  bash "$script" $arguments > "$work/output" 2>&1 || got=$?
  if [[ $got == 2 ]]; then echo "ok: refuses the arguments \"$arguments\""; else
    echo "FAILED: the arguments \"$arguments\" end with $got"
    failures=$((failures + 1))
  fi
done

if ((failures > 0)); then
  echo "$failures nightly-result test(s) failed" >&2
  exit 1
fi
