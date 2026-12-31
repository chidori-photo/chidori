#!/usr/bin/env bash
# Try swift-mutation-testing on the lines a branch changed in Sources/ChidoriDomain, and
# list the mutants there that no unit test notices (docs/CI.md).
#
# Usage: scripts/changed-mutants.sh [BASE]    (default origin/main)
#
# It needs swift-mutation-testing 1.8.0 and refuses any other version. In a temporary
# worktree of HEAD it takes one build slot (scripts/slot.sh), plans Sources/ChidoriDomain,
# leaves out the mutants beside the changed lines, and runs only those against
# ChidoriDomainTests. The plan keeps the file hashes, so the tool still refuses code that
# differs from the plan. The slot holds the plan, the run and their time limit together.
#
# The run has four mutants at once, 120 seconds for one mutant's tests and 900 for a
# build, and 45 minutes for the work; the wait for a slot is up to 15 minutes more. Test
# processes start through scripts/with-temporary-home.sh with at most four tests at once.
# The tool keeps no warm sandbox, and its temporary files live in the folder that this
# script removes at the end; the worktree stays as it was.
#
# It ends with 0 when every mutant on the changed lines was killed (or crashed) or left
# out because it doesn't compile, with no timeout. It ends with 1 when one survived, none
# was reached, timed out, or the tool, its plan or its unmutated tests failed. A branch
# with no mutants on changed lines says so and ends with 0. It ends with 2 for a usage
# mistake or an installed tool of another version, 75 without a build slot, and 124
# after the time limit.
set -euo pipefail

scripts="$(cd "$(dirname "$0")" && pwd)"
self="$scripts/$(basename "$0")"
py="$scripts/changed-mutants.py"
slot="$scripts/slot.sh"
tool=swift-mutation-testing
want=1.8.0
limit=2700

# name_failure LOG — says what made the tool end without a result, and shows its output.
name_failure() {
  local log=$1 tests line
  if grep -Fq "The test suite fails before any mutation is applied" "$log"; then
    tests=$(LC_ALL=C awk '
      /The test suite fails before any mutation is applied/ { found = 1; next }
      found && /^  - / { sub(/^  - /, ""); printf "%s%s", separator, $0; separator = ", "; next }
      found { exit }
    ' "$log")
    echo "The unmutated tests fail${tests:+: $tests}, so no mutant was tried." >&2
  elif grep -Fq "The unmutated project does not build" "$log"; then
    echo "The project doesn't build without a mutant, so no mutant was tried." >&2
  elif grep -Fq "Build failed." "$log"; then
    echo "A build with a mutant failed, so the run has no result." >&2
  elif grep -Fq "The unmutated test suite did not finish" "$log"; then
    echo "The unmutated tests did not finish within the test time limit, so no mutant was tried." >&2
  elif grep -Fq "The unmutated test suite could not be run" "$log"; then
    echo "The unmutated tests could not be run, so no mutant was tried." >&2
  elif grep -Fq "no mutants found" "$log"; then
    echo "No mutants were found, so nothing ran." >&2
  else
    line=$(LC_ALL=C grep -m 1 -E '^(Error:|error: )' "$log" || true)
    echo "swift-mutation-testing failed${line:+: $line}." >&2
  fi
  echo "Its output, last lines:" >&2
  tail -n 30 "$log" >&2
}

# Inside the slot that the outer part took: plan, cut the plan down, and run it.
if [[ ${1:-} == --in-slot && $# == 4 ]]; then
  tmp=$2
  base=$3
  commit=$4
  tree="$tmp/tree"

  plan_status=0
  (cd "$tree" && "$tool" plan . --sources-path Sources/ChidoriDomain \
    --target ChidoriDomainTests --operator-tier experimental \
    --output "$tmp/plan.json" --quiet) > "$tmp/plan.log" 2>&1 || plan_status=$?
  if ((plan_status != 0)); then
    if grep -Fq "no mutants found" "$tmp/plan.log"; then
      echo "No mutants to try in Sources/ChidoriDomain; nothing to run."
      exit 0
    fi
    echo "error: swift-mutation-testing plan failed with status $plan_status:" >&2
    tail -n 40 "$tmp/plan.log" >&2
    exit 1
  fi
  if [[ ! -s $tmp/plan.json ]]; then
    echo "error: swift-mutation-testing plan wrote no plan." >&2
    exit 1
  fi

  kept_status=0
  kept=$(/usr/bin/python3 "$py" plan "$tmp/lines" "$tmp/plan.json" "$tmp/changed-plan.json") ||
    kept_status=$?
  if ((kept_status != 0)); then
    echo "error: could not cut the plan down to the changed lines." >&2
    exit 1
  fi
  if [[ $kept == 0 ]]; then
    echo "No mutants on the changed lines of Sources/ChidoriDomain; nothing to try."
    exit 0
  fi
  echo "Trying $kept mutants on changed lines of Sources/ChidoriDomain in commit ${commit:0:8}..."

  # The tool starts test processes through this program, as scripts/run-tests.sh does:
  # a temporary home, and at most four tests at once, but not the argument that xctest takes.
  launcher="$tmp/launcher"
  escaped_script=$(printf '%q' "$scripts/with-temporary-home.sh")
  cat > "$launcher" <<LAUNCHER
#!/bin/bash
width=()
if [[ "\$*" == *swiftpm-testing-helper* ]]; then width=(--experimental-maximum-parallelization-width 4); fi
exec bash $escaped_script "\$@" \${width[@]+"\${width[@]}"}
LAUNCHER
  chmod +x "$launcher"

  tool_status=0
  (cd "$tree" && "$tool" run . --plan "$tmp/changed-plan.json" \
    --test-launcher "$launcher" --no-cache --no-warm-sandbox --concurrency 4 \
    --operator-tier experimental --target ChidoriDomainTests --timeout 120 \
    --build-timeout 900 --output "$tmp/result.json" --quiet) > "$tmp/tool.log" 2>&1 ||
    tool_status=$?
  if ((tool_status != 0)); then
    name_failure "$tmp/tool.log"
    exit 1
  fi
  if [[ ! -s $tmp/result.json ]]; then
    echo "swift-mutation-testing ended without writing a result, so there is no result." >&2
    tail -n 30 "$tmp/tool.log" >&2
    exit 1
  fi

  result_status=0
  /usr/bin/python3 "$py" report "$tmp/lines" "$tmp/result.json" "$base" "$commit" ||
    result_status=$?
  if ((result_status == 2)); then
    echo "swift-mutation-testing wrote no result that can be read." >&2
    tail -n 30 "$tmp/tool.log" >&2
    exit 1
  fi
  if ((result_status != 0)); then
    echo "Only the changed lines of Sources/ChidoriDomain were tried, with ChidoriDomainTests." >&2
    exit 1
  fi
  exit 0
fi

if (($# > 1)); then
  echo "usage: $0 [BASE]" >&2
  exit 2
fi
base=${1:-origin/main}

if ! git rev-parse --verify --quiet "$base^{commit}" >/dev/null; then
  echo "error: $base isn't a commit." >&2
  exit 2
fi
# HEAD can move while this runs.
commit=$(git rev-parse HEAD)
if ! git diff --name-only "$base...$commit" >/dev/null 2>&1; then
  echo "error: git could not compare $base with HEAD." >&2
  exit 2
fi

changed=()
while IFS= read -r -d '' file; do
  if [[ $file == *.swift ]]; then changed+=("$file"); fi
done < <(git -c core.quotePath=false diff -z --name-only --no-renames --diff-filter=ACMR \
  "$base...$commit" -- Sources/ChidoriDomain)

if ((${#changed[@]} == 0)); then
  echo "No Swift files in Sources/ChidoriDomain changed between $base and HEAD; nothing to try."
  exit 0
fi

if ! command -v "$tool" >/dev/null 2>&1; then
  echo "error: $tool is not installed; this recipe needs version $want." >&2
  exit 2
fi
installed=$("$tool" --version 2>/dev/null || true)
if [[ $installed != "$tool $want" && $installed != "$tool $want "* ]]; then
  echo "error: this recipe needs $tool $want, not ${installed:-an unknown version}." >&2
  exit 2
fi

if [[ -n "$(git status --porcelain)" ]]; then
  echo "Note: uncommitted changes are not part of this."
fi

deadline=$(($(date +%s) + limit))
tmp=$(mktemp -d)
tree="$tmp/tree"
child=""
stopped=no
cleanup() {
  if [[ -d $tree ]]; then
    git worktree remove --force "$tree" >/dev/null 2>&1 || true
  fi
  rm -rf "$tmp"
}
trap cleanup EXIT
trap 'stopped=yes; if [[ -n $child ]]; then kill "$child" 2>/dev/null || true; fi' TERM INT HUP

if ! git worktree add --quiet --detach "$tree" "$commit"; then
  echo "error: could not make a temporary worktree of $commit." >&2
  exit 2
fi

# The new-side lines that the branch added or changed in each file, one "file<TAB>line" a row.
: > "$tmp/lines"
for file in "${changed[@]}"; do
  git diff --unified=0 --no-color --no-ext-diff --no-textconv "$base...$commit" -- "$file" |
    LC_ALL=C awk -v file="$file" '
      /^@@ / {
        if (match($0, /\+[0-9]+(,[0-9]+)?/)) {
          range = substr($0, RSTART + 1, RLENGTH - 1)
          parts = split(range, bounds, ",")
          start = bounds[1] + 0
          count = (parts > 1 ? bounds[2] + 0 : 1)
          for (i = 0; i < count; i++) print file "\t" (start + i)
        }
      }' >> "$tmp/lines"
done
if [[ ! -s $tmp/lines ]]; then
  echo "The changed Swift files in Sources/ChidoriDomain have no changed lines; nothing to try."
  exit 0
fi
if [[ $stopped == yes ]]; then
  echo "Stopped before the end; no result." >&2
  exit 143
fi

left=$((deadline - $(date +%s)))
if ((left <= 0)); then
  echo "No time was left before the time limit; nothing ran." >&2
  exit 124
fi
mkdir -p "$tmp/tooltmp"

# Through a pipe, so that messages about waiting for a slot show at once. With a terminal, slot.sh takes no slot.
mkfifo "$tmp/output"
# Kept open here, or `cat` would wait forever for a command that is stopped before it writes.
exec 3<> "$tmp/output"
cat "$tmp/output" 3>&- &
reader=$!
(
  cd "$tree" || exit 1
  exec env -u CHIDORI_SLOT -u CHIDORI_TEST_LOG -u CHIDORI_WAITED TMPDIR="$tmp/tooltmp" \
    bash "$slot" "$left" bash "$self" --in-slot "$tmp" "$base" "$commit"
) > "$tmp/output" 2>&1 3>&- &
child=$!
# A signal just before this had nothing to stop.
if [[ $stopped == yes ]]; then kill "$child" 2>/dev/null || true; fi
status=0
wait "$child" || status=$?
if [[ $stopped == yes ]]; then
  wait "$child" || true
  status=143
fi
exec 3>&-
# What the command wrote is there by now. Something that it left behind could keep the pipe open.
for ((i = 0; i < 50; i++)); do
  if ! kill -0 "$reader" 2>/dev/null; then break; fi
  sleep 0.1
done
kill "$reader" 2>/dev/null || true
wait "$reader" 2>/dev/null || true

case $status in
  0 | 1)
    exit "$status"
    ;;
  75)
    echo "No build slot was free for 15 minutes, so nothing ran." >&2
    exit 75
    ;;
  124)
    echo "Stopped after the time limit of $((limit / 60)) minutes; no result." >&2
    exit 124
    ;;
  130 | 143)
    echo "Stopped before the end; no result." >&2
    exit "$status"
    ;;
  *)
    echo "swift-mutation-testing failed with status $status; no result." >&2
    exit 1
    ;;
esac
