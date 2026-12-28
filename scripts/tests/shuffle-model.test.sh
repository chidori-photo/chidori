#!/usr/bin/env bash
# Compares the model of the shuffles with the golden orders in the Swift tests, and checks that it
# notices a wrong one. Usage: scripts/tests/shuffle-model.test.sh
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
tests=Tests/ChidoriDomainTests/Shuffle
/usr/bin/python3 "$root/scripts/shuffle-model.py" --check

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/scripts" "$work/$tests"
cp "$root/scripts/shuffle-model.py" "$work/scripts/"
failures=0

# expect_noticed NAME FILE SCRIPT ORDER… — changes a copy of a Swift file with a perl script, and
# expects that the check names exactly these orders.
expect_noticed() {
  local name=$1 file=$2 script=$3 output status=0 wanted
  shift 3
  cp "$root/$tests/"*.swift "$work/$tests/"
  /usr/bin/perl -0pi -e "$script" "$work/$tests/$file"
  if cmp -s "$root/$tests/$file" "$work/$tests/$file"; then
    echo "FAILED: $name: the Swift file didn't change"
    failures=$((failures + 1))
    return
  fi
  output=$(/usr/bin/python3 "$work/scripts/shuffle-model.py" --check 2>&1) || status=$?
  wanted=$(printf "$file, %s\n" "$@")
  if [[ $status -eq 1 && "$(sed 's/: the model has .*//' <<<"$output")" == "$wanted" ]]; then
    echo "ok: $name"
  else
    echo "FAILED: $name: status $status, $output"
    failures=$((failures + 1))
  fi
}

expect_noticed "one photo too many at the end" ShuffleTests.swift \
  's/(\(\.uniform, \[[^\]]*)\]/$1, 15]/' "uniform"
expect_noticed "something else at the end" ShuffleTests.swift \
  's/(\(\.uniform, \[[^\]]*)\]/$1, last]/' "uniform"
expect_noticed "one photo too few at the end" ShuffleTests.swift \
  's/(\(\.uniform, \[[^\]]*), \d+\]/$1]/' "uniform"
expect_noticed "the orders of two strategies swapped" ShuffleTests.swift \
  's/(\(\.uniform, )(\[.*?\])(.*?\(\.stratified\(by: \.folder\), )(\[.*?\])/$1$4$3$2/s' "uniform" "stratified"
expect_noticed "two folders swapped" OrderingSessionTests.swift \
  's/folderID: 1\),(\s+order)/folderID: 9),$1/; s/folderID: 2\),(\s+order)/folderID: 1),$1/; s/folderID: 9\)/folderID: 2)/' \
  "folder 1" "folder 1, arrivals" "folder 2" "folder 2, arrivals"
expect_noticed "the new photos of two folders swapped" OrderingSessionTests.swift \
  's/(arrivals: )(\[[\d, ]+\])(.*?arrivals: )(\[[\d, ]+\])/$1$4$3$2/s' "folder 1, arrivals" "folder 2, arrivals"
expect_noticed "the numbers below 1" UnbiasedRandomTests.swift \
  's/\(1, \[0, 0, 0, 0, 0, 0\]\)/(1, [0, 0, 0, 0, 0, 0, 0])/' "below 1"
expect_noticed "an order that is only in a comment" ShuffleTests.swift \
  's/\(\.uniform, \[/\/\/ (.uniform, [/' "uniform"
expect_noticed "a case that is gone" ShuffleTests.swift 's/\(\.uniform, \[/(.other, [/' "uniform"
expect_noticed "a case that is there twice" ShuffleTests.swift \
  's/(\(\.uniform, \[[^\]]*\]\),)/$1 $1/' "uniform"

if ((failures > 0)); then
  echo "$failures checks failed."
  exit 1
fi
